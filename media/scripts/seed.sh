#!/usr/bin/env bash
# Seeds what three applications need before their first start and cannot
# take from an environment variable:
#   qBittorrent. The WebUI account and API key from .env, the save path, the
#                 binding to gluetun's wg0, and the Pi as its trusted proxy
#   Jellyfin    - the Pi as a known proxy, so sessions show the real client
#   SABnzbd     - with the usenet profile on: its port, 8085, since the image
#                 gives it none and its default is qBittorrent's in the
#                 namespace they share, its keys from .env, its login and its
#                 folders. downloads.sh converges the rest through its API.
#
# A file that already exists belongs to its application and is left alone.
# qBittorrent's account and key are still compared with .env, because the
# consumers read them from there, and so is a static forwarded port, which
# reaches qBittorrent no other way, and SABnzbd's port and API key likewise.
# --converge rewrites just those keys, and only while the container is
# stopped, since each rewrites its own file.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=seed
case "${1:-}" in
  --converge) mode=converge ;;
  --check) mode=check ;;
  '') ;;
  *) echo "usage: $0 [--check|--converge]" >&2; exit 2 ;;
esac

# Root even for --check: CONFIG_ROOT is 0750 and the files inside 0600, and a
# check that cannot open them would read them as absent.
require_root
load_env "${ROOT}/.env"

qbt_conf="${CONFIG_ROOT}/qbittorrent/qBittorrent/qBittorrent.conf"
jf_net="${CONFIG_ROOT}/jellyfin/network.xml"
sab_ini="${CONFIG_ROOT}/sabnzbd/sabnzbd.ini"
sab_on=no
profile_on usenet && sab_on=yes

if [[ "${mode}" == "converge" ]]; then
  for svc in qbittorrent sabnzbd; do
    if [[ "$(pm inspect -f '{{.State.Running}}' "media-${svc}" 2>/dev/null)" == "true" ]]; then
      echo "media-${svc} is running, and rewrites its configuration itself." >&2
      echo "Stop it first: sudo ../tools/stack.sh . down ${svc}" >&2
      exit 1
    fi
  done
fi

MODE="${mode}" QBT_CONF="${qbt_conf}" JF_NET="${jf_net}" SAB_INI="${sab_ini}" SAB_ON="${sab_on}" \
PUID="${PUID}" PGID="${PGID}" QBT_USER_REFUSED="${QBT_USER_REFUSED}" python3 - <<'SEED'
import base64, hashlib, hmac, os, re, secrets, stat, sys

mode = os.environ["MODE"]
qbt_conf = os.environ["QBT_CONF"]
jf_net = os.environ["JF_NET"]
uid, gid = int(os.environ["PUID"]), int(os.environ["PGID"])
user = os.environ["QBITTORRENT_USER"]
password = os.environ["QBITTORRENT_PASSWORD"]
api_key = os.environ["QBITTORRENT_API_KEY"]
pi = os.environ["PI_LAN_IP"]
port = os.environ.get("TORRENT_PORT") or "6881"

# The name goes into qBittorrent.conf unquoted, and Qt reads that as INI
# (qsettings.cpp, readIniLine, iniUnescapedStringList, stringToVariant): a
# semicolon starts a comment, a comma makes a list, which qBittorrent reads as
# no name and so opens no WebUI, and a leading @ marks a type. Qt's own save
# quotes a name with an equals sign and escapes a control character
# (iniEscapedString), after which --check finds the name differs every time.
# The pattern is QBT_USER_REFUSED in scripts/lib.sh, which validate.sh applies.
if re.search(os.environ["QBT_USER_REFUSED"], user):
    sys.exit("FAIL     qBittorrent.conf would not keep QBITTORRENT_USER as written: use no comma, semicolon, "
             "equals sign, quote, backslash or control character, no leading @, and no space at either end")

# qBittorrent 5.3.1, src/base/utils/password.cpp: PBKDF2-HMAC-SHA512, 100000
# iterations, a 16-byte salt and a 64-byte key, stored as base64(salt):base64(key).
ITERATIONS, KEY_LEN = 100000, 64

def pbkdf2(secret, salt):
    return hashlib.pbkdf2_hmac("sha512", secret.encode(), salt, ITERATIONS, KEY_LEN)

def hash_line():
    salt = secrets.token_bytes(16)
    return '"@ByteArray(%s:%s)"' % (base64.b64encode(salt).decode(),
                                    base64.b64encode(pbkdf2(password, salt)).decode())

def verifies(stored):
    m = re.fullmatch(r'"?@ByteArray\(([A-Za-z0-9+/=]+):([A-Za-z0-9+/=]+)\)"?', stored.strip())
    if not m:
        return False
    salt, key = base64.b64decode(m.group(1)), base64.b64decode(m.group(2))
    return hmac.compare_digest(pbkdf2(password, salt), key)

# Each file's directory is its application's, and so is anything planted in
# it. Nothing there is followed: a link in the directory's place or the
# file's fails, and one at the temporary name is removed, rather than take
# root's read, write or chown to wherever it leads on the host. A FIFO in the
# file's place would hold the read, so only a regular file is read.
def refuse(path, exc):
    sys.exit(f"FAIL     {path} was left alone: {exc.strerror}, and root follows no link its application could put there")

def opendir(path):
    return os.open(os.path.dirname(path), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)

def read(path):
    try:
        dfd = opendir(path)
        try:
            fd = os.open(os.path.basename(path), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dfd)
        finally:
            os.close(dfd)
    except FileNotFoundError:
        return None
    except OSError as exc:
        refuse(path, exc)
    with os.fdopen(fd) as fh:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > 64 << 20:
            sys.exit(f"FAIL     {path} was left alone: it is not a regular file of at most 64 MiB, and root reads nothing else"
                     " its application could put there")
        return fh.read(st.st_size)

def write(path, text, mode_bits):
    name = os.path.basename(path)
    tmp = name + ".seeding"
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        dfd = opendir(path)
        try:
            try:
                os.unlink(tmp, dir_fd=dfd)
            except FileNotFoundError:
                pass
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode_bits, dir_fd=dfd)
            with os.fdopen(fd, "w") as fh:
                os.fchmod(fd, mode_bits)
                os.fchown(fd, uid, gid)
                fh.write(text)
            os.replace(tmp, name, src_dir_fd=dfd, dst_dir_fd=dfd)
            os.fchown(dfd, uid, gid)
        finally:
            os.close(dfd)
    except OSError as exc:
        refuse(path, exc)

problems = []

# ---------------------------------------------------------------- qBittorrent
# qBittorrent 5.3.0 keeps its WebUI settings in a [WebUI] section of their own.
# Up to 5.2.4 they were [Preferences]' WebUI\ keys, and 5.3.0 moves those into
# [WebUI] over what is there as it starts on a file whose Meta\MigrationVersion
# is below 11, then reads [WebUI] alone (src/app/upgrade.cpp,
# migrateWebUISettings). UPnP is [Network]'s PortForwardingEnabled.
SEEDED_QBT = f"""[BitTorrent]
Session\\DefaultSavePath=/data/torrents
Session\\TempPathEnabled=false
Session\\DisableAutoTMMByDefault=false
Session\\Port={port}
Session\\Interface=wg0
Session\\InterfaceName=wg0
Session\\LSDEnabled=false
Session\\QueueingSystemEnabled=true

[LegalNotice]
Accepted=true

[Network]
PortForwardingEnabled=false

[WebUI]
Address=*
ServerDomains=*
Username={user}
Password_PBKDF2={{hash}}
APIKey={api_key}
LocalHostAuth=true
AuthSubnetWhitelistEnabled=false
CSRFProtection=true
ClickjackingProtection=true
ReverseProxySupportEnabled=true
TrustedReverseProxiesList={pi}
"""

qbt_text = read(qbt_conf)
if qbt_text is None:
    if mode == "check":
        problems.append(f"{qbt_conf} does not exist yet. setup.sh seeds it before the first start")
    else:
        write(qbt_conf, SEEDED_QBT.replace("{hash}", hash_line()), 0o600)
        print(f"seeded   {qbt_conf}")
else:
    lines = qbt_text.splitlines()
    section, found = None, {}
    for i, line in enumerate(lines):
        if line.startswith("[") and line.endswith("]"):
            section = line[1:-1]
        elif "=" in line:
            k, v = line.split("=", 1)
            found[(section, k)] = (i, v)
    try:
        moved = int(found.get(("Meta", "MigrationVersion"), (0, "0"))[1]) >= 11
    except ValueError:
        moved = False
    # Each WebUI key where qBittorrent reads it at its next start: [WebUI] once
    # the file has moved. Until then, [Preferences]' where there is one, which
    # the move carries over [WebUI]'s.
    def webui(name):
        old = ("Preferences", "WebUI\\" + name)
        return old if not moved and old in found else ("WebUI", name)
    want = {
        webui("Username"): (lambda v: v == user, user),
        webui("Password_PBKDF2"): (verifies, None),
        webui("APIKey"): (lambda v: v == api_key, api_key),
        webui("LocalHostAuth"): (lambda v: v == "true", "true"),
        webui("AuthSubnetWhitelistEnabled"): (lambda v: v == "false", "false"),
    }
    # A dynamic port is gluetun's hook's to set, and TORRENT_PORT is then empty.
    static = bool(os.environ.get("TORRENT_PORT")) and os.environ.get("VPN_PORT_FORWARDING") != "on"
    if static:
        want[("BitTorrent", "Session\\Port")] = (lambda v: v == port, port)
    wrong = [k for k, (ok, _) in want.items() if k not in found or not ok(found[k][1])]
    label = lambda k: k[1].rpartition("\\")[2]
    if wrong and mode != "converge":
        problems.append("qBittorrent's " + ", ".join(map(label, wrong)) +
                        " differ from .env: stop it and run 'sudo ./scripts/seed.sh --converge'")
    elif wrong:
        missing = {}
        for k in wrong:
            entry = f"{k[1]}={want[k][1] or hash_line()}"
            if k in found:
                lines[found[k][0]] = entry
            else:
                missing.setdefault(k[0], []).append(entry)
        for name, entries in missing.items():
            try:
                at = lines.index(f"[{name}]") + 1
            except ValueError:
                lines += ["", f"[{name}]"]
                at = len(lines)
            lines[at:at] = entries
        write(qbt_conf, "\n".join(lines) + "\n", 0o600)
        print("converged qBittorrent: " + ", ".join(map(label, wrong)))
    else:
        print("ok       qBittorrent's " + ("account, API key and port" if static else "account and API key") + " match .env")

# ------------------------------------------------------------------- Jellyfin
SEEDED_NET = f"""<?xml version="1.0" encoding="utf-8"?>
<NetworkConfiguration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">
  <KnownProxies>
    <string>{pi}</string>
  </KnownProxies>
</NetworkConfiguration>
"""

jf_text = read(jf_net)
if jf_text is None:
    if mode == "check":
        problems.append(f"{jf_net} does not exist yet. setup.sh seeds it before the first start")
    else:
        write(jf_net, SEEDED_NET, 0o640)
        print(f"seeded   {jf_net}")
elif f"<string>{pi}</string>" not in jf_text:
    print(f"note     Jellyfin's known proxies do not list {pi}: Dashboard -> Networking")

# -------------------------------------------------------------------- SABnzbd
# ConfigObj's INI, as SABnzbd 5.2.0 reads it (sabnzbd/config.py). The
# password in its own encoded form, which it decodes as it reads and which
# no character of the password can break: a comma would make a list, and a
# hash a comment. Only the Pi may name the client in X-Forwarded-For. Unset,
# SABnzbd believes it from every private address (xff_trusted_networks in
# sabnzbd/misc.py), so a neighbouring container could name a new client
# with each guess at the password and never meet the sign-in's cooldown
# (login_cooldown_remaining in sabnzbd/security.py). Its API will not set
# the list (protect, in sabnzbd/cfg.py), so --converge writes it.
def sab_password(secret):
    return "!!!encoded!!!" + "".join("%02x" % ord(c) for c in secret)

if os.environ["SAB_ON"] == "yes":
    sab_ini = os.environ["SAB_INI"]
    sab_key = os.environ.get("SABNZBD_API_KEY", "")
    sab_text = read(sab_ini)
    if not re.fullmatch(r"[0-9a-f]{32}", sab_key) or not re.fullmatch(r"[0-9a-f]{32}", os.environ.get("SABNZBD_NZB_KEY", "")):
        problems.append("SABNZBD_API_KEY and SABNZBD_NZB_KEY are not both 32 hex characters in .env: the env step makes them")
    elif sab_text is None:
        if mode == "check":
            problems.append(f"{sab_ini} does not exist yet. setup.sh seeds it before the first start")
        elif any(ord(c) > 126 or ord(c) < 33 for c in os.environ.get("ARR_PASSWORD", "") + os.environ.get("ARR_USER", "")):
            problems.append("ARR_USER and ARR_PASSWORD must be printable ASCII without spaces for SABnzbd's login")
        else:
            seeded = "\n".join([
                "__version__ = 19",
                "__encoding__ = utf-8",
                "[misc]",
                "port = 8085",
                f"api_key = {sab_key}",
                f"nzb_key = {os.environ['SABNZBD_NZB_KEY']}",
                f"username = {os.environ.get('ARR_USER', '')}",
                f"password = {sab_password(os.environ.get('ARR_PASSWORD', ''))}",
                "download_dir = /data/usenet/incomplete",
                "complete_dir = /data/usenet/complete",
                "check_new_rel = 0",
                "auto_browser = 0",
                f"host_whitelist = sabnzbd.{os.environ.get('DOMAIN', '')},",
                f"xff_trusted_hosts = {pi},",
                "[logging]",
                "",
            ])
            write(sab_ini, seeded, 0o600)
            print(f"seeded   {sab_ini}")
    else:
        lines = sab_text.splitlines()
        section, found = None, {}
        for i, line in enumerate(lines):
            stripped = line.strip()
            if stripped.startswith("[") and stripped.endswith("]"):
                section = stripped.strip("[]")
            elif section == "misc" and "=" in stripped and not stripped.startswith("#"):
                k, v = stripped.split("=", 1)
                found[k.strip()] = (i, v.strip().strip('"').strip("'"))
        want = {"port": "8085", "api_key": sab_key, "xff_trusted_hosts": f"{pi},"}
        trusted = [h.strip() for h in (found.get("xff_trusted_hosts", (None, None))[1] or "").split(",") if h.strip()]
        wrong = [k for k, v in want.items() if found.get(k, (None, None))[1] != v and k != "xff_trusted_hosts"]
        if trusted != [pi] and mode == "converge":
            wrong.append("xff_trusted_hosts")
        elif trusted != [pi]:
            print(f"note     SABnzbd believes X-Forwarded-For from {' and '.join(trusted) or 'every private address'},"
                  " not the Pi's alone: stop it and run 'sudo ./scripts/seed.sh --converge'")
        if wrong and mode != "converge":
            problems.append("SABnzbd's " + " and ".join(wrong) + (" differs" if len(wrong) == 1 else " differ") +
                            " from what the stack and .env give it: stop it and run 'sudo ./scripts/seed.sh --converge'")
        elif wrong:
            for k in wrong:
                if k in found:
                    lines[found[k][0]] = f"{k} = {want[k]}"
                else:
                    try:
                        at = [l.strip() for l in lines].index("[misc]") + 1
                    except ValueError:
                        lines += ["[misc]"]
                        at = len(lines)
                    lines.insert(at, f"{k} = {want[k]}")
            write(sab_ini, "\n".join(lines) + "\n", 0o600)
            print("converged SABnzbd: " + ", ".join(wrong))
        else:
            print("ok       SABnzbd's port and API key match the stack and .env" +
                  (", and it believes X-Forwarded-For from the Pi alone" if trusted == [pi] or mode == "converge" else ""))

for p in problems:
    print("FAIL     " + p, file=sys.stderr)
sys.exit(1 if problems else 0)
SEED
