#!/usr/bin/env bash
# The key this Pi reads the Renovate VM's state with, for the dashboard's
# Updates group (docs/04-services.md, "Renovate on the dashboard"): an ML-DSA-44
# key joined to Ed25519, OpenSSH 10.6's post-quantum signature, whose public
# half the Renovate VM's .env holds as GATEWAY_STATUS_KEY, and which that VM
# binds to its scripts/status.sh and nothing else. It lives in .env as
# RENOVATE_STATUS_KEY, the base64 of the private key's OpenSSH file on one line,
# which the backup carries, encrypted, with .env. Whoever holds it learns what
# the dashboard shows, the runs' times and what Renovate proposes, and never
# Renovate's token.
#
#   renovate-key.sh          make a key where .env holds none. Leave one alone
#   renovate-key.sh --show   print the public half, for the VM's .env
#   renovate-key.sh --renew  replace it. The VM refuses this Pi until its .env
#                            holds the new public half and its make reload has
#                            run
#
# The public half is read from the key itself, which an unencrypted OpenSSH
# key carries in clear, so --show needs no ssh-keygen, and make validate uses
# it to check the key. Run as the user who owns the checkout, as setup.sh is.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"

MODE="make"
case "${1:-}" in
  "") ;;
  --show) MODE=show ;;
  --renew) MODE=renew ;;
  *) echo "Usage: $0 [--show|--renew]" >&2; exit 1 ;;
esac

[[ -f .env ]] || { echo "No .env here: ./scripts/setup.sh --only env makes it." >&2; exit 1; }
# Read without load_env, so nothing else in .env reaches the tools below.
current() { sed -n "s/^$1=//p" .env | tail -n 1; }
COMMENT=gateway-renovate-status

# The public half of the key given on standard input, base64 as .env holds it,
# printed as an authorized_keys line takes it. Exit 1, saying why, for
# anything but an unencrypted OpenSSH key of ML-DSA-44 with Ed25519, whose
# public key is ML-DSA-44's 1312 bytes and Ed25519's 32.
public_half() {
  python3 -I -c '
import base64, binascii, re, struct, sys


def strings(buf, pos, count):
    out = []
    for _ in range(count):
        (n,) = struct.unpack(">I", buf[pos:pos + 4])
        item = buf[pos + 4:pos + 4 + n]
        if len(item) != n:
            raise ValueError("it ends early")
        out.append(item)
        pos += 4 + n
    return out, pos


try:
    pem = base64.b64decode(sys.stdin.read().strip(), validate=True).decode("ascii")
    m = re.fullmatch(r"-----BEGIN OPENSSH PRIVATE KEY-----\n([A-Za-z0-9+/=\n]+)-----END OPENSSH PRIVATE KEY-----\n?", pem)
    magic = b"openssh-key-v1\0"
    blob = base64.b64decode("".join(m.group(1).split()), validate=True) if m else b""
    if not blob.startswith(magic):
        raise ValueError("it is not an OpenSSH private key")
    (cipher, _kdf, _options), pos = strings(blob, len(magic), 3)
    if cipher != b"none":
        raise ValueError("it is encrypted, and a timer cannot type its passphrase")
    (count,) = struct.unpack(">I", blob[pos:pos + 4])
    if count != 1:
        raise ValueError("it holds %d keys, not one" % count)
    (public,), _ = strings(blob, pos + 4, 1)
    (kind, point), _ = strings(public, 0, 2)
    if kind != b"ssh-mldsa44-ed25519" or len(point) != 1344:
        raise ValueError("its key is %s, not ssh-mldsa44-ed25519" % kind.decode(errors="replace"))
except (ValueError, binascii.Error, UnicodeDecodeError, struct.error) as e:
    print("RENOVATE_STATUS_KEY cannot be read: %s" % e, file=sys.stderr)
    sys.exit(1)
print("%s %s %s" % (kind.decode(), base64.b64encode(public).decode(), sys.argv[1]))
' "${COMMENT}"
}

key="$(current RENOVATE_STATUS_KEY)"
if [[ "${MODE}" == show ]]; then
  [[ -n "${key}" ]] || { echo ".env holds no RENOVATE_STATUS_KEY: make renovate-key makes one." >&2; exit 1; }
  printf '%s' "${key}" | public_half
  exit
fi
if [[ "${MODE}" == make && -n "${key}" ]]; then
  echo ".env already holds RENOVATE_STATUS_KEY; --renew replaces it, --show prints its public half."
  exit 0
fi
command -v ssh-keygen >/dev/null || { echo "ssh-keygen is missing: sudo apt install openssh-client" >&2; exit 1; }

# Post-quantum, as OpenSSH 10.6 from Debian's backports makes it
# (../tools/host-packages.txt).
grep -qx ssh-mldsa44-ed25519 < <(ssh -Q key 2>/dev/null) ||
  { echo "This OpenSSH makes no ML-DSA-44 key: make packages installs 10.6 from Debian's backports." >&2; exit 1; }
type=mldsa44-ed25519
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
( umask 077
  ssh-keygen -q -t "${type}" -N '' -C "${COMMENT}" -f "${work}/key" </dev/null 2>"${work}/err" ) ||
  { echo "ssh-keygen could not make the key: $(tail -n 1 "${work}/err")" >&2; exit 1; }
key="$(base64 <"${work}/key" | tr -d '\n')"
public="$(printf '%s' "${key}" | public_half)"

# On stdin, by printf, a builtin: in an argument the key would be readable
# from /proc by every local user while python ran. Written to a file of its
# own beside .env, or beside what a symlinked .env leads to, at 600 from the
# start and given .env's owner, then renamed over it, so an interrupted run
# leaves .env as it was.
printf '%s\n' "${key}" | python3 -I -c '
import os, re, sys, tempfile
key = sys.stdin.read().strip()
path = os.path.realpath(".env")
was = os.stat(path)
text = open(path).read()
line = "RENOVATE_STATUS_KEY=%s" % key
text, n = re.subn(r"(?m)^RENOVATE_STATUS_KEY=.*$", lambda _: line, text)
if n == 0:
    text = text + ("" if text.endswith("\n") or not text else "\n") + line + "\n"
fd, staged = tempfile.mkstemp(prefix=".env.renovate-key.", dir=os.path.dirname(path))
try:
    with os.fdopen(fd, "w") as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    if os.geteuid() == 0:
        os.chown(staged, was.st_uid, was.st_gid)
    os.replace(staged, path)
except BaseException:
    os.unlink(staged)
    raise
'

cat <<DONE
.env now holds a new RENOVATE_STATUS_KEY. Its public half, for the Renovate
VM's .env as GATEWAY_STATUS_KEY:

  ${public}

Then make reload on that VM, whose host step gives it to renovate-status for
scripts/status.sh alone, and set VM_RENOVATE_HOST and RENOVATE_HOST_KEY here
if they are not (.env.example says what each holds). The dashboard's
Renovate tiles read it at the next run of gateway-updates-summary.timer, or
now with: sudo systemctl start gateway-updates-summary.service
DONE
