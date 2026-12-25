#!/usr/bin/env bash
# The certificate pair Dozzle and its agents authenticate each other with
# (docs/03-security.md, "Dozzle's agents"). Each end presents the pair and
# trusts its certificate alone (internal/agentcerts/certs.go at v11.6.6), so
# the pair is the credential: whoever holds it reads every container an agent
# serves, environment included. It lives in .env, which the backup carries
# encrypted, as DOZZLE_AGENT_CERT and DOZZLE_AGENT_KEY, each the base64 of its
# DER on one line. host-prep.sh writes it out for Dozzle, and each VM that runs
# an agent holds a copy in its own .env.
#
#   dozzle-pair.sh          make a pair where .env holds none. Leave one alone
#   dozzle-pair.sh --renew  replace the pair. Every agent then refuses this
#                           hub until its VM's .env holds the new one and its
#                           make reload has run
#
# The pair is what Dozzle's own generate-certs makes, an Ed25519 key and a
# certificate for it, self-signed, a CA valid for TLS server and client alike,
# for five years, but for its start: Dozzle's is an hour back, and openssl
# req, before OpenSSL 3.4, starts it now, so a host whose clock is behind
# refuses it until NTP sets the clock (make validate names the start). Run as
# the user who owns the checkout, as setup.sh is.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

RENEW=0
case "${1:-}" in
  "") ;;
  --renew) RENEW=1 ;;
  *) echo "Usage: $0 [--renew]" >&2; exit 1 ;;
esac

[[ -f .env ]] || { echo "No .env here: ./scripts/setup.sh --only env makes it, with a pair." >&2; exit 1; }
command -v openssl >/dev/null || { echo "openssl is missing: sudo apt install openssl" >&2; exit 1; }

# Read without load_env, so nothing else in .env reaches openssl's environment.
current() { sed -n "s/^$1=//p" .env | tail -n 1; }
cert="$(current DOZZLE_AGENT_CERT)"
key="$(current DOZZLE_AGENT_KEY)"
if [[ ${RENEW} -eq 0 && -n "${cert}" && -n "${key}" ]]; then
  echo ".env already holds a pair; --renew replaces it."
  exit 0
fi
if [[ ${RENEW} -eq 0 && ( -n "${cert}" || -n "${key}" ) ]]; then
  echo ".env holds one half of a pair: restore the other, or empty both and run this again." >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
( umask 077
  openssl req -x509 -newkey ed25519 -nodes -days 1826 -subj "/O=Dozzle" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,digitalSignature,keyCertSign" \
    -addext "extendedKeyUsage=serverAuth,clientAuth" \
    -keyout "${work}/key.pem" -out "${work}/cert.pem" 2>"${work}/err" ) ||
  { echo "openssl could not make the pair: $(tail -n 1 "${work}/err")" >&2; exit 1; }
cert="$(openssl x509 -in "${work}/cert.pem" -outform DER | base64 | tr -d '\n')"
key="$(openssl pkey -in "${work}/key.pem" -outform DER | base64 | tr -d '\n')"
[[ -n "${cert}" && -n "${key}" ]] || { echo "openssl wrote no pair." >&2; exit 1; }
fingerprint="$(openssl x509 -in "${work}/cert.pem" -noout -fingerprint -sha256 | cut -d= -f2)"

# On stdin, by printf, a builtin: in an argument the key would be readable
# from /proc by every local user while python ran. Written to a file of its
# own beside .env, or beside what a symlinked .env leads to, at 600 from the
# start and given .env's owner, then renamed over it, so an interrupted run
# leaves .env as it was.
printf '%s\n' "${cert}" "${key}" | python3 -I -c '
import os, re, sys, tempfile
cert, key = sys.stdin.read().split("\n")[:2]
path = os.path.realpath(".env")
was = os.stat(path)
text = open(path).read()
for name, value in (("DOZZLE_AGENT_CERT", cert), ("DOZZLE_AGENT_KEY", key)):
    line = "%s=%s" % (name, value)
    text, n = re.subn(r"(?m)^%s=.*$" % name, lambda _: line, text)
    if n == 0:
        text = text + ("" if text.endswith("\n") or not text else "\n") + line + "\n"
fd, staged = tempfile.mkstemp(prefix=".env.dozzle-pair.", dir=os.path.dirname(path))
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
.env now holds a new pair, its certificate's SHA-256
  ${fingerprint}
Copy the two lines, DOZZLE_AGENT_CERT and DOZZLE_AGENT_KEY, into the .env of
each VM that runs an agent, the media VM's for its logs profile. Then run
make reload here and on each of them: host-prep.sh writes the pair out for
Dozzle, and the reload recreates each Dozzle on the new one. Every make smoke
here asks each agent in DOZZLE_REMOTE_AGENTS whether it accepts this pair.
DONE
