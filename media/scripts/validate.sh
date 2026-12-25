#!/usr/bin/env bash
# Pre-flight checks. Run before every change, not just the first. setup.sh
# runs it before it touches the host.
#
# Every check here enforces something AGENTS.md records, and each one can
# fail: a check that could not run says so and never counts as a pass. Do not
# disable a check to make a change pass. Change the check, and say why in
# AGENTS.md.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
fail=0

# make setup and make reload pass --install, and a check that passes is
# then not printed.
INSTALL=0
[[ "${1:-}" == --install ]] && INSTALL=1

pass() { ((INSTALL)) || printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }
# A Python check's lines, each OK, FAIL or NOTE and the message. Anything
# else, a traceback say, fails by name, and a check that printed nothing
# was not run.
report() {
  local name="$1" out="$2" line
  [[ -n "${out}" ]] || { bad "${name} printed nothing, so it was NOT checked"; return; }
  while IFS= read -r line; do
    case "${line}" in
      "OK "*) pass "${line#OK }" ;;
      "FAIL "*) bad "${line#FAIL }" ;;
      "NOTE "*) note "${line#NOTE }" ;;
      "") ;;
      *) bad "${name}: ${line}" ;;
    esac
  done <<<"${out}"
}

# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
[[ -f .env ]] || { bad ".env is missing: cp .env.example .env, then fill it in"; exit 1; }
load_env "${ROOT}/.env"
command -v python3 >/dev/null || { bad "python3 is required for the checks below"; exit 1; }

# --- .env's mode --------------------------------------------------------------
# Every secret here is in .env. The env step makes it 600, but a restore
# decrypted with a redirect, or a copy, leaves it at the umask: readable by
# every local account until the env step runs again.
envmode="$(stat -L -c %a .env 2>/dev/null)"
if [[ -z "${envmode}" ]]; then
  bad "could not read the mode of .env"
elif (( 8#${envmode} & 8#077 )); then
  bad ".env is mode ${envmode}, so other local accounts can read every secret in it: chmod 600 .env"
else
  pass ".env is readable by its owner alone (mode ${envmode})"
fi

# --- .env as the stacks and the scripts both read it --------------------------
# The stacks read .env as Compose did (tools/quadlet.py), more than KEY=value,
# and load_env reads nothing else. A quoted value, whitespace around it or
# around '=', a ' #' comment, a carriage return or an 'export' is one value in
# every container and another, or none, in every script: the gateway's
# validate.sh makes the same check for the same reason. '$' is refused
# outright: the stacks interpolate it and load_env does not.
envsyntax="$(python3 - .env <<'ENVPY'
import re, sys
out = []
for n, raw in enumerate(open(sys.argv[1], newline=""), 1):
    line = raw.rstrip("\n")
    if line.endswith("\r"):
        out.append("line %d ends in a carriage return (CRLF): the stacks drop it, the scripts keep it" % n)
        line = line[:-1]
    if re.match(r"\s*(#|$)", line):
        continue
    m = re.match(r"(\s*)(export\s+)?([A-Za-z_][A-Za-z0-9_]*)(\s*)=(.*)$", line)
    if not m:
        out.append("line %d is not KEY=value, so the scripts skip it" % n)
        continue
    lead, export, key, gap, value = m.groups()
    skipped = [why for wrong, why in ((lead, "is indented"), (export, "starts with 'export'"),
                                      (gap, "has a space before '='")) if wrong]
    if skipped:
        out.append("%s (line %d) %s: the stacks read it, the scripts skip the line" % (key, n, " and ".join(skipped)))
    elif value[:1] in ('"', "'"):
        out.append("%s (line %d) is quoted: the stacks strip the quotes, the scripts keep them" % (key, n))
    elif value != value.strip():
        out.append("%s (line %d) has whitespace around its value: the stacks trim it, the scripts keep it" % (key, n))
    elif " #" in value:
        out.append("%s (line %d) has ' #' in it: the stacks read the rest as a comment, the scripts as the value" % (key, n))
    elif "$" in value:
        out.append("%s (line %d) contains '$': the stacks interpolate it, the scripts do not" % (key, n))
print("\n".join(out) if out else "CLEAN")
ENVPY
)"
if [[ "${envsyntax}" == CLEAN ]]; then
  pass ".env is plain KEY=value throughout, so the stacks and the scripts read the same values"
else
  bad ".env has lines the stacks and the scripts read differently: write each as KEY=value, unquoted:"
  printf '%s\n' "${envsyntax}" | sed 's/^/      /'
fi

# --- the values themselves ------------------------------------------------------
fw_values="$(firewall_values)" ||
  fw_values="firewall_values in scripts/lib.sh did not run: LAN_IF, PI_LAN_IP, ADMIN_SUBNET, DNS_SERVERS and VPN_ENDPOINT_PORT were NOT checked"
values="$(FIREWALL_VALUES="${fw_values}" KNOWN_PROFILES="${KNOWN_PROFILES}" QBT_USER_REFUSED="${QBT_USER_REFUSED}" \
          REPO="${ROOT}" STACK_TOOLS="${STACK_TOOLS}" python3 -B - .env <<'VALUES'
import base64, binascii, ipaddress, os, re, shutil, sys

env = {}
for raw in open(sys.argv[1]):
    m = re.match(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)$", raw.rstrip("\n"))
    if m:
        env[m.group(1)] = m.group(2)
# The five values the firewall is rendered from are judged by lib.sh's
# firewall_values, which firewall.sh runs too. Below they are only related to
# the rest.
out = ["FAIL " + line for line in os.environ["FIREWALL_VALUES"].splitlines()]
def fail(msg): out.append("FAIL " + msg)
def note(msg): out.append("NOTE " + msg)
def ok(msg): out.append("OK " + msg)

required = """TZ DOMAIN LAN_IF VM_MEDIA_HOST PI_LAN_IP ADMIN_SUBNET DNS_SERVERS
DATA_ROOT CONFIG_ROOT PUID PGID UMASK COMPOSE_FILE
VPN_SERVICE_PROVIDER WIREGUARD_PRIVATE_KEY WIREGUARD_ADDRESSES VPN_ENDPOINT_PORT
VPN_PORT_FORWARDING QBITTORRENT_USER QBITTORRENT_PASSWORD QBITTORRENT_API_KEY
SONARR_API_KEY RADARR_API_KEY PROWLARR_API_KEY LIDARR_API_KEY BOOKSHELF_API_KEY ARR_USER ARR_PASSWORD
JELLYSTAT_DB_PASSWORD JELLYSTAT_JWT_SECRET DISPATCHARR_DB_PASSWORD DISPATCHARR_REDIS_PASSWORD TDARR_API_KEY TDARR_ADMIN_PASSWORD
HOMARR_SECRET_ENCRYPTION_KEY DECLUTTARR_TEST_RUN JANITORR_DRY_RUN BACKUP_DEST BACKUP_KEEP""".split()
missing = [k for k in required if not env.get(k)]
if missing:
    fail("missing or empty in .env: " + ", ".join(missing) +
         (" - ./scripts/setup.sh --from env generates the secrets" if any(k.endswith(("_KEY", "PASSWORD", "SECRET")) for k in missing) else ""))

for k, v in env.items():
    if "example.com" in v or v == "from-your-vpn-provider":
        fail(f"{k} still holds the example's placeholder")

def ip(name):
    try:
        return ipaddress.ip_address(env.get(name, ""))
    except ValueError:
        fail(f"{name}={env.get(name, '')!r} is not an IPv4 address")
        return None

def parsed(make, value):
    try:
        return make(value)
    except ValueError:
        return None

stack_range = ipaddress.ip_network("172.30.0.0/16")
vm = ip("VM_MEDIA_HOST")
pi = parsed(ipaddress.IPv4Address, env.get("PI_LAN_IP", ""))
admin = parsed(lambda v: ipaddress.IPv4Network(v, strict=True), env.get("ADMIN_SUBNET", ""))
resolvers = [r for r in (parsed(ipaddress.IPv4Address, s.strip()) for s in env.get("DNS_SERVERS", "").split(",")) if r]
if vm and pi and vm == pi:
    fail("VM_MEDIA_HOST and PI_LAN_IP are the same address")
if vm and vm in stack_range:
    fail(f"VM_MEDIA_HOST {vm} is inside 172.30.0.0/16, the stack's container networks")
if vm and not vm.is_private:
    fail(f"VM_MEDIA_HOST {vm} is not a private address")
elif vm and (vm.is_unspecified or vm.is_loopback or vm.is_link_local or vm.is_reserved):
    fail(f"VM_MEDIA_HOST {vm} is not a LAN host's address: it is unspecified, loopback, link-local or reserved")
# The gateway refuses the same overlap from its side: the Pi masquerades to
# PI_LAN_IP, and chain-admin must not admit the host it protects.
if admin and vm and vm in admin:
    fail(f"ADMIN_SUBNET {admin} contains VM_MEDIA_HOST: the gateway's validate.sh rejects that too")

for k in ("PUID", "PGID"):
    if not re.fullmatch(r"[1-9][0-9]{2,5}", env.get(k, "")):
        fail(f"{k} must be a numeric ID of 100 or more, not root's")
if env.get("UMASK") not in ("002", "022", "027", "007"):
    fail(f"UMASK={env.get('UMASK')!r}: use 002, so the stack's group can write what any member writes")
for k in ("DATA_ROOT", "CONFIG_ROOT", "BACKUP_DEST"):
    v = env.get(k, "")
    if v and (not v.startswith("/") or v.rstrip("/") in ("", "/srv", "/mnt", "/home", "/var")):
        fail(f"{k}={v!r} must be an absolute directory of its own")
def within(path, root):
    path, root = os.path.normpath(path), os.path.normpath(root)
    return path == root or path.startswith(root + "/")
data, config, dest = (env.get(k, "") for k in ("DATA_ROOT", "CONFIG_ROOT", "BACKUP_DEST"))
if data and config and (within(config, data) or within(data, config)):
    fail("DATA_ROOT and CONFIG_ROOT are one tree or nested. The library would be inside the backup, or the reverse")
if dest and config and within(dest, config):
    fail(f"BACKUP_DEST={dest!r} is inside CONFIG_ROOT, which backup.sh archives whole, each archive would hold every earlier one")
if dest and data and within(dest, data):
    fail(f"BACKUP_DEST={dest!r} is inside DATA_ROOT, which every *arr mounts whole, each would read every app's keys")
# backup.sh's prune, the drill's choice and the sweep of a killed run's files
# each list it with find, which does not follow a link it starts from.
if dest and os.path.islink(dest.rstrip("/")):
    fail(f"BACKUP_DEST={dest!r} is a link: the prune, the drill and the sweep would find nothing in it. "
         "Name the directory it points to")
if not re.fullmatch(r"[1-9][0-9]*", env.get("BACKUP_KEEP", "")):
    fail("BACKUP_KEEP must be a positive number of archives")
# A post-quantum age recipient, checked to its checksum, as a mistyped one
# would fail only at night, when backup.sh writes the archive with .env's
# variable names alone (../tools/age_recipient.py).
sys.path.insert(0, os.environ["STACK_TOOLS"])
from age_recipient import reason as age_reason
recipient = env.get("BACKUP_AGE_RECIPIENT", "")
if recipient and age_reason(recipient):
    fail("BACKUP_AGE_RECIPIENT " + age_reason(recipient))
# The off-box copy, as the apps VM's validate.sh holds its own.
remote = env.get("BACKUP_OFFBOX_REMOTE", "")
if remote:
    name, colon, _ = remote.partition(":")
    if not recipient:
        fail("BACKUP_OFFBOX_REMOTE is set without BACKUP_AGE_RECIPIENT: schedule.sh installs no push, so nothing"
             " leaves the VM, and backup-push.sh sends nothing off it in the clear")
    if not colon:
        fail("BACKUP_OFFBOX_REMOTE has no 'remote:' before its path. A bare path is a directory on this VM, the"
             " one place an off-box copy must not be")
    elif not re.fullmatch(r"[A-Za-z0-9_.](?:[A-Za-z0-9_. -]*[A-Za-z0-9_.-])?", name):
        fail("BACKUP_OFFBOX_REMOTE is not a remote named in root's rclone.conf: an inline connection string or a"
             " ',key=value' override puts the credential in rclone's command line and the journal: sudo rclone config")
    elif recipient and not shutil.which("rclone"):
        note("BACKUP_OFFBOX_REMOTE is set, and rclone is not installed here: backup-push.sh cannot push: sudo apt"
             " install rclone")
else:
    note("BACKUP_OFFBOX_REMOTE is empty: every archive is on the Proxmox host's HDD, where it undoes a mistake made"
         " in an app and not the loss of the host (docs/01-proxmox.md, section 4)")

# --- the VPN --------------------------------------------------------------------
# gluetun v3.41.3 lowercases the name before it reads it (settings/provider.go).
provider = env.get("VPN_SERVICE_PROVIDER", "").lower()
port = env.get("VPN_ENDPOINT_PORT", "")
wep = env.get("WIREGUARD_ENDPOINT_PORT", "")
if wep and wep != port:
    fail(f"WIREGUARD_ENDPOINT_PORT {wep} differs from VPN_ENDPOINT_PORT {port}: gluetun would dial one port and the firewall admit another")
if wep and provider in ("fastestvpn", "nordvpn", "protonvpn", "surfshark"):
    fail(f"gluetun v3.41 refuses WIREGUARD_ENDPOINT_PORT for {provider}, so leave it empty")
# The providers gluetun v3.41.3 takes WireGuard from (settings/provider.go),
# each dialling its own port while WIREGUARD_ENDPOINT_PORT is empty
# (provider/*/connection.go). custom names its port itself.
wg_ports = {"airvpn": "1637", "custom": "", "fastestvpn": "51820", "ivpn": "58237", "mullvad": "51820",
            "nordvpn": "51820", "protonvpn": "51820", "surfshark": "51820", "windscribe": "1194"}
if provider and provider not in wg_ports:
    names = sorted(wg_ports)
    fail(f"gluetun v3.41 has no WireGuard for {provider}, only for " + ", ".join(names[:-1]) + " and " + names[-1])
elif provider and not wep and wg_ports[provider] and port != wg_ports[provider]:
    fail(f"VPN_ENDPOINT_PORT {port} is not {wg_ports[provider]}, the port gluetun dials for {provider} while"
         " WIREGUARD_ENDPOINT_PORT is empty: the firewall would drop the tunnel")
# gluetun reads each address as a prefix, taking /32 where none is given, and
# refuses an IPv6 one where its namespace has no IPv6 route, as media_vpn has
# none (settings/wireguard.go).
for a in filter(None, (x.strip() for x in env.get("WIREGUARD_ADDRESSES", "").split(","))):
    try:
        iface = ipaddress.ip_interface(a) if re.fullmatch(r"[^/]+(/[0-9]{1,3})?", a) else None
    except ValueError:
        iface = None
    if iface is None:
        fail(f"WIREGUARD_ADDRESSES entry {a!r} is not an address")
    elif iface.version == 6:
        fail(f"WIREGUARD_ADDRESSES entry {a} is IPv6, which gluetun refuses: media_vpn has none. Keep the IPv4 address alone")
# The stack's switches are on or off, and gluetun refuses this one for any
# provider but Mullvad (settings/serverselection.go at v3.41.3).
owned = env.get("OWNED_ONLY", "")
if owned and owned not in ("on", "off"):
    fail("OWNED_ONLY must be on or off")
elif owned == "on" and provider != "mullvad":
    fail(f"OWNED_ONLY=on is Mullvad's alone, and gluetun refuses it for {provider or 'an empty provider'}: set it off")
if provider == "custom":
    for k in ("WIREGUARD_ENDPOINT_IP", "WIREGUARD_ENDPOINT_PORT", "WIREGUARD_PUBLIC_KEY"):
        if not env.get(k):
            fail(f"VPN_SERVICE_PROVIDER=custom needs {k}")
if env.get("VPN_PORT_FORWARDING") not in ("on", "off"):
    fail("VPN_PORT_FORWARDING must be on or off")
if env.get("VPN_PORT_FORWARDING") == "on" and env.get("FIREWALL_VPN_INPUT_PORTS"):
    fail("VPN_PORT_FORWARDING=on and FIREWALL_VPN_INPUT_PORTS are two answers to one question. Choose one")
if env.get("FIREWALL_VPN_INPUT_PORTS") and env.get("TORRENT_PORT") != env.get("FIREWALL_VPN_INPUT_PORTS"):
    fail("a static forwarded port must also be qBittorrent's: set TORRENT_PORT to FIREWALL_VPN_INPUT_PORTS")
for s in filter(None, (x.strip() for x in env.get("FIREWALL_OUTBOUND_SUBNETS", "").split(","))):
    try:
        net = ipaddress.ip_network(s, strict=True)
    except ValueError:
        fail(f"FIREWALL_OUTBOUND_SUBNETS entry {s!r} is not a network")
        continue
    if net.prefixlen != 32:
        fail(f"FIREWALL_OUTBOUND_SUBNETS entry {s} is not a /32: a download client gets one host, never a range")
    if pi and pi in net or any(r in net for r in resolvers):
        fail(f"FIREWALL_OUTBOUND_SUBNETS entry {s} is a resolver: the namespace would have a DNS path outside the tunnel")

# --- secrets --------------------------------------------------------------------
for k in ("SONARR_API_KEY", "RADARR_API_KEY", "PROWLARR_API_KEY", "LIDARR_API_KEY", "BOOKSHELF_API_KEY"):
    if env.get(k) and not re.fullmatch(r"[0-9a-f]{32}", env[k]):
        fail(f"{k} is not 32 lowercase hex characters, the form the *arrs generate")
keys = [env.get(k) for k in ("SONARR_API_KEY", "RADARR_API_KEY", "PROWLARR_API_KEY", "LIDARR_API_KEY", "BOOKSHELF_API_KEY") if env.get(k)]
if len(keys) != len(set(keys)):
    fail("two *arr API keys are the same. Each app must be revocable on its own")
for k in ("SABNZBD_API_KEY", "SABNZBD_NZB_KEY"):
    if env.get(k) and not re.fullmatch(r"[0-9a-f]{32}", env[k]):
        fail(f"{k} is not 32 lowercase hex characters, the form SABnzbd makes its keys in")
if env.get("SABNZBD_API_KEY") and env.get("SABNZBD_API_KEY") == env.get("SABNZBD_NZB_KEY"):
    fail("SABNZBD_API_KEY and SABNZBD_NZB_KEY are the same: the NZB key only adds downloads, and would open everything")
if env.get("SLSKD_API_KEY") and not re.fullmatch(r"[A-Za-z0-9]{16,255}", env["SLSKD_API_KEY"]):
    fail("SLSKD_API_KEY is not 16 to 255 letters or digits: slskd refuses a shorter key, and the rendered configuration"
         " carries no other character safely")
if env.get("AURRAL_SLSKD_API_KEY") and not re.fullmatch(r"[A-Za-z0-9]{16,255}", env["AURRAL_SLSKD_API_KEY"]):
    fail("AURRAL_SLSKD_API_KEY is not 16 to 255 letters or digits: slskd refuses a shorter key, and the rendered"
         " configuration carries no other character safely")
if env.get("AURRAL_SLSKD_API_KEY") and env.get("AURRAL_SLSKD_API_KEY") == env.get("SLSKD_API_KEY"):
    fail("AURRAL_SLSKD_API_KEY and SLSKD_API_KEY are the same: each of Aurral and soularr must be revocable on its own")
# Aurral refuses to start with an administrator key shorter than 32
# characters (backend/services/auth.ts), and the key travels in an HTTP
# header and in Compose's environment, which no other character crosses
# safely.
if env.get("AURRAL_API_KEY") and not re.fullmatch(r"[A-Za-z0-9]{32,255}", env["AURRAL_API_KEY"]):
    fail("AURRAL_API_KEY is not 32 to 255 letters or digits: Aurral refuses to start with a shorter key. Empty it, and"
         " make reload generates one")
if env.get("AURRAL_ADMIN_USER") and not re.fullmatch(r"[A-Za-z0-9._-]{1,64}", env["AURRAL_ADMIN_USER"]):
    fail("AURRAL_ADMIN_USER is not 1 to 64 letters, digits, '.', '_' or '-'")
# Audiobookshelf names each account Authentik makes sso-<username>
# (access.yaml) without asking whether the name is free, and finds an account
# by its name in any case (server/models/User.js at v3.0.1). A root account
# named sso-anything would share its name with the account of whoever is
# enrolled with the rest of it, and its password form could find that
# account, which has no password, in the root's place.
if env.get("AUDIOBOOKSHELF_ADMIN_USER") and not re.fullmatch(r"[A-Za-z0-9._-]{1,64}", env["AUDIOBOOKSHELF_ADMIN_USER"]):
    fail("AUDIOBOOKSHELF_ADMIN_USER is not 1 to 64 letters, digits, '.', '_' or '-'")
if env.get("AUDIOBOOKSHELF_ADMIN_USER", "").lower().startswith("sso-"):
    fail("AUDIOBOOKSHELF_ADMIN_USER begins sso-, as the accounts Authentik makes in Audiobookshelf do: whoever is"
         " enrolled with the rest of its name would get an account of the same name, which the password form could"
         " find in the root's place")
if env.get("SLSKD_SOULSEEK_USERNAME") and not re.fullmatch(r"[A-Za-z0-9_.-]{1,30}", env["SLSKD_SOULSEEK_USERNAME"]):
    fail("SLSKD_SOULSEEK_USERNAME is not 1 to 30 letters, digits, dots, hyphens or underscores")
for k, maker in (("WIREGUARD_PRIVATE_KEY", "wg genkey"), ("WIREGUARD_PRESHARED_KEY", "wg genpsk")):
    if not env.get(k) or env[k] == "from-your-vpn-provider":
        continue
    try:
        key_ok = len(base64.b64decode(env[k], validate=True)) == 32
    except (binascii.Error, ValueError):
        key_ok = False
    if not key_ok:
        fail(f"{k} is not 32 bytes in base64, the form {maker} writes and a provider gives")
if env.get("TDARR_API_KEY") and not re.fullmatch(r"tapi_[0-9a-f]{32}", env["TDARR_API_KEY"]):
    fail("TDARR_API_KEY must be tapi_ and 32 hex characters, the form setup.sh generates")
if env.get("TDARR_ADMIN_PASSWORD") and env["TDARR_ADMIN_PASSWORD"] == env.get("TDARR_API_KEY"):
    fail("TDARR_ADMIN_PASSWORD is TDARR_API_KEY: whoever holds the key would sign in as Tdarr's admin."
         " Empty it, and ./scripts/setup.sh --only env generates another")
if env.get("QBITTORRENT_API_KEY") and not re.fullmatch(r"qbt_[A-Za-z0-9]{28}", env["QBITTORRENT_API_KEY"]):
    fail("QBITTORRENT_API_KEY must be qbt_ and 28 letters or digits: qBittorrent 5.3.1 refuses any other shape")
if env.get("AUTOBRR_API_KEY") and not re.fullmatch(r"[0-9a-f]{32}", env["AUTOBRR_API_KEY"]):
    fail("AUTOBRR_API_KEY is not 32 lowercase hex characters, the form autobrr makes its keys in: empty it, and"
         " make reload makes one")
if env.get("BAZARR_API_KEY") and not re.fullmatch(r"[0-9a-f]{32}", env["BAZARR_API_KEY"]):
    fail("BAZARR_API_KEY is not 32 lowercase hex characters, the form Bazarr makes its key in (Settings, General, Security)")
if env.get("HOMARR_SECRET_ENCRYPTION_KEY") and not re.fullmatch(r"[0-9a-f]{64}", env["HOMARR_SECRET_ENCRYPTION_KEY"]):
    fail("HOMARR_SECRET_ENCRYPTION_KEY is not 64 lowercase hex characters, the form setup.sh generates."
         " Homarr refuses a key that is not 64 hex characters")
if env.get("QUI_SESSION_SECRET") and not re.fullmatch(r"[0-9a-f]{64}", env["QUI_SESSION_SECRET"]):
    fail("QUI_SESSION_SECRET is not 64 lowercase hex characters, the form setup.sh generates."
         " qui takes its credential key from it, and warns of one shorter than 32 characters")
if env.get("HOMARR_API_KEY") and not re.fullmatch(r"[0-9a-f]{8}\.[0-9a-f]{48}", env["HOMARR_API_KEY"]):
    fail("HOMARR_API_KEY is not 8 and 48 hex characters joined by a dot, the form Homarr makes its keys in:"
         " empty it, and make dashboard makes a new one")
# These travel inside double-quoted YAML and TOML strings in the rendered
# configurations, where a quote or a backslash would end or escape them.
for k in ("QBITTORRENT_PASSWORD", "QBITTORRENT_USER", "JANITORR_JELLYFIN_PASSWORD", "JANITORR_JELLYFIN_USER",
          "ARR_USER", "ARR_PASSWORD", "SLSKD_SOULSEEK_PASSWORD"):
    if env.get(k) and re.search(r'["\\\s]', env[k]):
        fail(f"{k} contains a quote, a backslash or whitespace, which the rendered configurations cannot carry")
if re.search(os.environ["QBT_USER_REFUSED"], env.get("QBITTORRENT_USER", "")):
    fail("QBITTORRENT_USER is a name qBittorrent.conf would not keep as written, which the seed step refuses: use no comma, "
         "semicolon, equals sign, quote, backslash or control character, no leading @, and no space at either end")
for k in ("QBITTORRENT_PASSWORD", "JELLYSTAT_DB_PASSWORD", "DISPATCHARR_DB_PASSWORD", "DISPATCHARR_REDIS_PASSWORD", "ARR_PASSWORD",
          "SLSKD_SOULSEEK_PASSWORD", "AUTOBRR_PASSWORD", "JELLYSTAT_PASSWORD", "DISPATCHARR_PASSWORD",
          "AURRAL_ADMIN_PASSWORD", "AUDIOBOOKSHELF_ADMIN_PASSWORD"):
    if env.get(k) and len(env[k]) < 16:
        fail(f"{k} is shorter than 16 characters")
if env.get("JELLYSTAT_JWT_SECRET") and len(env["JELLYSTAT_JWT_SECRET"]) < 32:
    fail("JELLYSTAT_JWT_SECRET is shorter than 32 characters")
if env.get("JELLYFIN_INTRO_SKIPPER", "true") not in ("true", "false"):
    fail("JELLYFIN_INTRO_SKIPPER must be true or false")
seed_ratio = env.get("QBITTORRENT_SEED_RATIO", "0")
if seed_ratio and not re.fullmatch(r"[0-9]+(\.[0-9]+)?", seed_ratio):
    fail("QBITTORRENT_SEED_RATIO must be a share ratio such as 0 or 1.5, or empty for no limit")
elif not seed_ratio:
    note("QBITTORRENT_SEED_RATIO is empty: qBittorrent seeds every torrent without limit")
for k in ("DECLUTTARR_TEST_RUN", "JANITORR_DRY_RUN"):
    if env.get(k) not in ("true", "false"):
        fail(f"{k} must be true or false")

# --- profiles -------------------------------------------------------------------
known = set(os.environ["KNOWN_PROFILES"].split())
profiles = [p.strip() for p in env.get("COMPOSE_PROFILES", "").split(",") if p.strip()]
for p in profiles:
    if p == "invites":
        fail("COMPOSE_PROFILES names 'invites', and Wizarr is gone: the gateway's make invite makes the link now")
    elif p == "ldap":
        fail("COMPOSE_PROFILES names 'ldap', and the LDAP outpost is gone: Jellyfin signs in through single sign-on, devices by Quick Connect")
    elif p not in known:
        fail(f"COMPOSE_PROFILES names {p!r}, which no service carries: a typo starts nothing and says nothing")
if "soulseek" in profiles and "music" not in profiles:
    fail("the soulseek profile needs music: soularr fetches only the albums Lidarr wants, and has Lidarr import them")
# Janitorr's account is the jellyfin step's, from these. The keys it reads
# are the jellyfin and firstrun steps', after this check in setup's run,
# which says so (FIRSTRUN_AHEAD): the stack step holds Janitorr back until
# each exists.
if "janitorr" in profiles:
    lacking = [k for k in ("JANITORR_JELLYFIN_USER", "JANITORR_JELLYFIN_PASSWORD") if not env.get(k)]
    if lacking:
        fail("the janitorr profile needs " + " and ".join(lacking) + ": the jellyfin step makes Janitorr's account"
             " from them, and ./scripts/setup.sh --only env generates them")
    need = ["JELLYFIN_API_KEY"] + (["SEERR_API_KEY"] if "requests" in profiles else [])
    need += ["JELLYSTAT_API_KEY"] if "stats" in profiles else []
    waiting = [k for k in need if not env.get(k)]
    if waiting and os.environ.get("FIRSTRUN_AHEAD") == "1":
        note("Janitorr waits for " + ", ".join(waiting) + ": the jellyfin and firstrun steps make each, and firstrun"
             " starts it")
    elif waiting:
        fail("the janitorr profile needs " + ", ".join(waiting) + ": make reload's jellyfin and firstrun steps make"
             " each")
    if env.get("JANITORR_DRY_RUN") == "false":
        note("Janitorr is live: it deletes media on the schedule in config/templates/janitorr")
if env.get("AUTHENTIK_LDAP_TOKEN"):
    note("AUTHENTIK_LDAP_TOKEN is set, and nothing reads it: delete it, and the LDAP outpost in Authentik")

# --- single sign-on -----------------------------------------------------------------
# The secret is the switch: the client ID is fixed by the gateway's blueprint
# and ships filled in, while the secret exists only once the gateway made it.
# Each secret is derived from SSO_SEED by the env step where empty, as the
# gateway derives its own copy from MEDIA_SSO_SEED (../tools/sso-secret.py).
# One set by hand is kept, and noted when it is not the seed's.
import importlib.util
spec = importlib.util.spec_from_file_location("sso_secret", os.path.join(os.environ["REPO"], "..", "tools", "sso-secret.py"))
sso_secret = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sso_secret)
seed = env.get("SSO_SEED", "")
if sso_secret.unset(seed):
    seed = ""
elif not re.fullmatch(r"[A-Za-z0-9._~-]{32,}", seed):
    fail("SSO_SEED must be the gateway's MEDIA_SSO_SEED as it holds it: 32 or more of A-Z a-z 0-9 . _ ~ -")
    seed = ""
for client in sso_secret.CLIENTS["media"]:
    key = client.upper() + "_SSO_CLIENT_SECRET"
    if seed and env.get(key) and env[key] != sso_secret.derive(seed, client):
        note(f"{key} was set by hand and is not the one SSO_SEED derives: it must match the gateway's"
             f" {client.upper()}_OIDC_CLIENT_SECRET. Empty both, and each side's make reload derives the pair")
    elif seed and not env.get(key):
        note(f"{key} is empty: make reload derives it from SSO_SEED")
sso = bool(env.get("JELLYFIN_SSO_CLIENT_SECRET")) or bool(seed)
if sso and not env.get("JELLYFIN_SSO_CLIENT_ID"):
    fail("JELLYFIN_SSO_CLIENT_SECRET is set without JELLYFIN_SSO_CLIENT_ID, which is 'jellyfin' unless the gateway's access.yaml says otherwise")
elif sso and not env.get("JELLYFIN_API_KEY"):
    note("JELLYFIN_API_KEY is empty: setup's jellyfin step makes it as Jellyfin's administrator, before the sso"
         " step configures the plugin with it")
admin = env.get("JELLYFIN_ADMIN_USER", "")
if admin.lower().startswith("sso-"):
    fail("JELLYFIN_ADMIN_USER begins sso-, a name the SSO plugin takes over for the Authentik account of that name")
if admin and re.search(r'[\s"\\]', admin):
    fail("JELLYFIN_ADMIN_USER contains whitespace, a quote or a backslash")
if env.get("JELLYFIN_ADMIN_PASSWORD") and len(env["JELLYFIN_ADMIN_PASSWORD"]) < 16:
    fail("JELLYFIN_ADMIN_PASSWORD is shorter than 16 characters, for the account that signs in around Authentik")
if env.get("JELLYFIN_METADATA_COUNTRY") and not re.fullmatch(r"[A-Z]{2}", env["JELLYFIN_METADATA_COUNTRY"]):
    fail("JELLYFIN_METADATA_COUNTRY must be an ISO 3166 code of two capitals, such as AU")
if env.get("JELLYFIN_METADATA_LANGUAGE") and not re.fullmatch(r"[a-z]{2,3}(-[A-Z]{2})?", env["JELLYFIN_METADATA_LANGUAGE"]):
    fail("JELLYFIN_METADATA_LANGUAGE must be an ISO 639 code, such as en or pt-BR")
for k in ("JELLYFIN_SSO_CLIENT_ID", "JELLYFIN_SSO_CLIENT_SECRET", "HOMARR_SSO_CLIENT_ID", "HOMARR_SSO_CLIENT_SECRET",
          "QUI_SSO_CLIENT_ID", "QUI_SSO_CLIENT_SECRET", "AURRAL_SSO_CLIENT_ID", "AURRAL_SSO_CLIENT_SECRET",
          "AUDIOBOOKSHELF_SSO_CLIENT_ID", "AUDIOBOOKSHELF_SSO_CLIENT_SECRET"):
    if env.get(k) and re.search(r'["\\\s]', env[k]):
        fail(f"{k} contains a quote, a backslash or whitespace, which no Authentik client credential has")
for k in ("JELLYFIN_SSO_USER_GROUP", "JELLYFIN_SSO_ADMIN_GROUP") if sso else ():
    if not re.fullmatch(r"[A-Za-z0-9._-]+", env.get(k, "")):
        fail(f"{k} must be an Authentik group name of letters, digits, '.', '_' or '-'")
if sso and env.get("JELLYFIN_SSO_USER_GROUP") == env.get("JELLYFIN_SSO_ADMIN_GROUP"):
    fail("JELLYFIN_SSO_USER_GROUP and JELLYFIN_SSO_ADMIN_GROUP are one group, which makes every household member an administrator")
# Homarr's client exists only once the gateway has made it, so it is required
# while the profile is on, as Janitorr's tokens are.
if "homarr" in profiles:
    lacking = [k for k in ("HOMARR_SSO_CLIENT_ID", "HOMARR_SSO_CLIENT_SECRET") if not env.get(k)]
    if lacking:
        fail("the homarr profile needs " + ", ".join(lacking) + ": the client the gateway's access.yaml declares,"
             " whose secret is its HOMARR_OIDC_CLIENT_SECRET")
    if not env.get("HOMARR_API_KEY"):
        note("HOMARR_API_KEY is empty: make dashboard makes it, before Homarr first serves anyone")
# Aurral's account and key are what scripts/aurral.sh onboards and configures
# it with before it serves anyone: without them, the first visitor would
# claim Aurral. Its sign-in through Authentik switches on with its secret.
if "aurral" in profiles:
    lacking = [k for k in ("AURRAL_API_KEY", "AURRAL_ADMIN_USER", "AURRAL_ADMIN_PASSWORD") if not env.get(k)]
    if "soulseek" in profiles and not env.get("AURRAL_SLSKD_API_KEY"):
        lacking.append("AURRAL_SLSKD_API_KEY")
    if lacking:
        fail("the aurral profile needs " + ", ".join(lacking) + ": make reload generates each")
    if not env.get("AURRAL_SSO_CLIENT_SECRET"):
        note("AURRAL_SSO_CLIENT_SECRET is empty: Aurral signs in no one through Authentik, and AURRAL_ADMIN_USER's"
             " account is its only one")
if env.get("AURRAL_SSO_CLIENT_SECRET") and env.get("AURRAL_SSO_CLIENT_ID") != "aurral":
    fail("AURRAL_SSO_CLIENT_ID is not 'aurral', the client the gateway's access.yaml declares and whose issuer"
         " stacks/library.yaml names")
# Audiobookshelf's root account is what scripts/audiobookshelf.sh makes before
# it serves anyone, and signs in as: without it, the first visitor would
# claim Audiobookshelf. Its sign-in through Authentik switches on with its
# secret.
if "audiobooks" in profiles:
    lacking = [k for k in ("AUDIOBOOKSHELF_ADMIN_USER", "AUDIOBOOKSHELF_ADMIN_PASSWORD") if not env.get(k)]
    if lacking:
        fail("the audiobooks profile needs " + ", ".join(lacking) + ": make reload generates each")
    if not env.get("AUDIOBOOKSHELF_SSO_CLIENT_SECRET"):
        note("AUDIOBOOKSHELF_SSO_CLIENT_SECRET is empty: Audiobookshelf signs in no one through Authentik, and"
             " AUDIOBOOKSHELF_ADMIN_USER's account is its only one")
if env.get("AUDIOBOOKSHELF_SSO_CLIENT_SECRET") and env.get("AUDIOBOOKSHELF_SSO_CLIENT_ID") != "audiobookshelf":
    fail("AUDIOBOOKSHELF_SSO_CLIENT_ID is not 'audiobookshelf', the client the gateway's access.yaml declares and"
         " whose issuer scripts/audiobookshelf.sh names")
# qui's sign-in through Authentik switches on with its secret, and needs the
# client ID beside it, which ships filled in.
if env.get("QUI_SSO_CLIENT_SECRET") and not env.get("QUI_SSO_CLIENT_ID"):
    fail("QUI_SSO_CLIENT_SECRET is set without QUI_SSO_CLIENT_ID, which is 'qui' unless the gateway's access.yaml says"
         " otherwise")
# qui's account is made from these before it first serves anyone. create-user
# reads the password as one word from its standard input (cmd/qui/main.go at
# v1.40.0), and refuses one shorter than 8 characters. Its session secret is
# host-prep.sh's to write out, and nothing reads it with the profile off.
if "qui" in profiles:
    lacking = [k for k in ("QUI_SESSION_SECRET", "QUI_USER", "QUI_PASSWORD") if not env.get(k)]
    if lacking:
        fail("the qui profile needs " + ", ".join(lacking) + ": host-prep.sh writes qui's secret from the first,"
             " and qui-account.sh makes its account from the others; ./scripts/setup.sh --only env generates the"
             " secret and the password")
    if env.get("QUI_USER") and env["QUI_USER"] != env["QUI_USER"].strip():
        fail("QUI_USER begins or ends with a space, which qui trims from the account it makes")
    if env.get("QUI_PASSWORD") and (len(env["QUI_PASSWORD"]) < 8 or re.search(r"\s", env["QUI_PASSWORD"])):
        fail("QUI_PASSWORD is shorter than 8 characters or holds whitespace: qui's create-user reads one word"
             " of at least 8")
# autobrr's account is made from these before it first serves anyone, and
# its key as that account (autobrr-account.sh).
if "autobrr" in profiles:
    lacking = [k for k in ("AUTOBRR_USER", "AUTOBRR_PASSWORD") if not env.get(k)]
    if lacking:
        fail("the autobrr profile needs " + " and ".join(lacking) + ": autobrr-account.sh makes its account and"
             " key from them, and ./scripts/setup.sh --only env generates the password")
# Jellystat's and Dispatcharr's first accounts are made from these by the
# firstrun step, whose setups would give them to whoever came first.
for profile, app, keys in (("stats", "Jellystat", ("JELLYSTAT_USER", "JELLYSTAT_PASSWORD")),
                           ("iptv", "Dispatcharr", ("DISPATCHARR_USER", "DISPATCHARR_PASSWORD"))):
    lacking = [k for k in keys if not env.get(k)]
    if profile in profiles and lacking:
        fail(f"the {profile} profile needs " + " and ".join(lacking) + f": the firstrun step makes {app}'s first"
             " account from them, and ./scripts/setup.sh --only env generates the password")
# Ollama answers Inbox Zero from the card. On the CPU the model and its
# context take 5 GiB of a VM that has 6 for every service, and each mail's
# answer minutes. scripts/ollama.sh pins the model, its digest and its
# context. One set here in its place is held to the same shape: the step
# refuses a tag whose manifest is not the digest given beside it, and the
# context sizes what the card holds (docs/decisions.md, Ollama on the card
# through Vulkan).
if "ollama" in profiles:
    if env.get("GPU", "") not in ("", "nvidia"):
        fail(f"the ollama profile needs the NVIDIA card, and GPU is {env['GPU']}: on the CPU the model takes 5 GiB of"
             " this VM's 6 and minutes for each answer. Take ollama out of COMPOSE_PROFILES")
    elif not env.get("GPU"):
        note("the ollama profile is on, and GPU is empty: the gpu step finds the card, and the ollama step fails"
             " unless it is NVIDIA's")
model, digest = env.get("OLLAMA_MODEL", ""), env.get("OLLAMA_MODEL_DIGEST", "")
if bool(model) != bool(digest):
    fail("OLLAMA_MODEL and OLLAMA_MODEL_DIGEST are set together or not at all: the step refuses a tag it cannot hold"
         " to a digest, and empty, both are scripts/ollama.sh's")
if model and not re.fullmatch(r"[a-z0-9][a-z0-9._-]*(/[a-z0-9][a-z0-9._-]*)?:[A-Za-z0-9][A-Za-z0-9._-]*", model):
    fail(f"OLLAMA_MODEL is {model!r}, not a model and its tag from ollama.com, such as qwen3:4b-instruct-2507-q4_K_M")
if digest and not re.fullmatch(r"[0-9a-f]{64}", digest):
    fail("OLLAMA_MODEL_DIGEST is not 64 hex digits, the manifest's sha256 that ollama list shortens to 12")
ctx = env.get("OLLAMA_NUM_CTX", "")
if ctx and (not ctx.isdigit() or not 4096 <= int(ctx) <= 32768):
    fail(f"OLLAMA_NUM_CTX is {ctx!r}, not a number of tokens from 4096, Ollama's own for a card of 8 GiB, to"
         " 32768, past which the model and its context outgrow the card")
if "declutter" in profiles and env.get("DECLUTTARR_TEST_RUN") == "true":
    note("Decluttarr runs in test mode: it logs what it would remove and removes nothing")
# The Dozzle agent's pair is the gateway's, copied: its scripts/dozzle-pair.sh
# makes it, and the agent answers no hub without it. Each end presents the
# pair and trusts its certificate alone, so it is held here to what both ends
# ask of it: a certificate and its key, each authenticating itself to the
# other over TLS, as agent and as hub, and valid by this host's clock, which
# is tested first, since a pair outside its dates fails the handshake for
# that alone.
if "logs" in profiles:
    lacking = [k for k in ("DOZZLE_AGENT_CERT", "DOZZLE_AGENT_KEY") if not env.get(k)]
    if lacking:
        fail("the logs profile needs " + " and ".join(lacking) + ": the gateway's pair, copied from its .env,"
             " where its scripts/dozzle-pair.sh made it")
if env.get("DOZZLE_AGENT_CERT") or env.get("DOZZLE_AGENT_KEY"):
    import base64, binascii, socket, ssl, tempfile, threading, time
    problem = None
    try:
        der = [base64.b64decode(env.get(k, ""), validate=True) for k in ("DOZZLE_AGENT_CERT", "DOZZLE_AGENT_KEY")]
    except (binascii.Error, ValueError):
        der, problem = None, "is not the base64 of two DER files, each on one line"
    if der and not all(der):
        der, problem = None, "is half a pair"
    if der:
        def pem(data, kind):
            body = base64.b64encode(data).decode()
            return "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (
                kind, "\n".join(body[i:i + 64] for i in range(0, len(body), 64)), kind)
        with tempfile.TemporaryDirectory() as tmp:
            cpath, kpath = os.path.join(tmp, "cert.pem"), os.path.join(tmp, "key.pem")
            with open(cpath, "w") as fh:
                fh.write(pem(der[0], "CERTIFICATE"))
            with os.fdopen(os.open(kpath, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as fh:
                fh.write(pem(der[1], "PRIVATE KEY"))
            try:
                dates = ssl._ssl._test_decode_cert(cpath)
                until, start = (ssl.cert_time_to_seconds(dates[k]) for k in ("notAfter", "notBefore"))
                server, client = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER), ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                client.check_hostname = False
                for ctx in (server, client):
                    ctx.load_cert_chain(cpath, kpath)
                    ctx.load_verify_locations(cpath)
                server.verify_mode = ssl.CERT_REQUIRED
            except (ssl.SSLError, ValueError, KeyError) as exc:
                problem = "is not a certificate and its key (%s)" % (getattr(exc, "reason", None) or exc)
            if not problem and until < time.time():
                problem = "expired on %s: the gateway's scripts/dozzle-pair.sh --renew makes a new one" % time.strftime(
                    "%Y-%m-%d", time.gmtime(until))
            elif not problem and start > time.time():
                problem = ("is valid only from %s UTC, and this host's clock reads %s UTC: until then each end refuses"
                           " it, and timedatectl shows whether this clock or the gateway's is wrong" % (
                               time.strftime("%Y-%m-%d %H:%M", time.gmtime(start)),
                               time.strftime("%Y-%m-%d %H:%M", time.gmtime())))
            if not problem:
                ends, got, why = socket.socketpair(), [], []
                for end in ends:
                    end.settimeout(10)
                def agent_end():
                    try:
                        with server.wrap_socket(ends[0], server_side=True) as s:
                            got.append(s.recv(1))
                    except (OSError, ssl.SSLError) as exc:
                        why.append("as the agent: %s" % (getattr(exc, "reason", None) or exc))
                t = threading.Thread(target=agent_end)
                t.start()
                try:
                    with client.wrap_socket(ends[1]) as c:
                        c.sendall(b"x")
                        c.recv(1)
                except ssl.SSLError as exc:
                    why.append("as the hub: %s" % (exc.reason or exc))
                except OSError:
                    pass
                t.join()
                if got != [b"x"]:
                    problem = "does not authenticate itself both ways, as Dozzle's hub and agent each require it to (%s)" % (
                        "; ".join(why) or "no answer")
                elif until < time.time() + 60 * 86400:
                    note("the Dozzle pair expires on %s: the gateway's scripts/dozzle-pair.sh --renew makes a new one,"
                         " to copy here before then" % time.strftime("%Y-%m-%d", time.gmtime(until)))
    if problem:
        fail("DOZZLE_AGENT_CERT and DOZZLE_AGENT_KEY: the pair " + problem)

files = env.get("COMPOSE_FILE", "").split(":")
if not files or files[0] != "compose.yaml":
    fail("COMPOSE_FILE must start with compose.yaml")
for f in files:
    if f and not os.path.isfile(f):
        fail(f"COMPOSE_FILE names {f}, which does not exist")
if "compose.gpu-intel.yaml" in files and "compose.gpu-nvidia.yaml" in files:
    fail("COMPOSE_FILE names both GPU files. A VM passes one kind through")
# The gpu step sets GPU from the card it finds, and adds its file once the card
# is proven, so a file missing is its to add. A file for another maker, or for
# none, is a contradiction it would not resolve.
gpu = env.get("GPU", "")
gpu_file = {"nvidia": "compose.gpu-nvidia.yaml", "intel": "compose.gpu-intel.yaml", "amd": "compose.gpu-intel.yaml"}
if gpu not in ("", "none", *gpu_file):
    fail(f"GPU is {gpu!r}: nvidia, intel, amd, none, or empty for the card the gpu step finds")
else:
    for f in ("compose.gpu-intel.yaml", "compose.gpu-nvidia.yaml"):
        if f in files and gpu and gpu_file.get(gpu) != f:
            fail(f"COMPOSE_FILE names {f}, and GPU is {gpu}: make gpu sets COMPOSE_FILE from GPU")

# --- transcoding on an NVIDIA card ------------------------------------------------
# jellyfin-transcode.sh proves each name on the card before Jellyfin is told of
# it. These are the names it knows. A 10-bit or range-extension name widens a
# codec Jellyfin already decodes there, and H.264 is what it always encodes.
if "compose.gpu-nvidia.yaml" in files:
    names = {"JELLYFIN_HW_DECODE": ("h264", "hevc", "hevc-10bit", "hevc-rext", "hevc-rext-12bit", "mpeg2video",
                                    "mpeg4", "vc1", "vp8", "vp9", "vp9-10bit", "av1"),
             "JELLYFIN_HW_ENCODE": ("h264", "hevc", "av1")}
    lists = {}
    for k, allowed in names.items():
        if k not in env:
            fail(f"{k} is missing, and compose.gpu-nvidia.yaml needs it: .env.example has a GTX 1070 Ti's list")
            continue
        lists[k] = [c for c in env[k].split(",") if c]
        for c in lists[k]:
            if c not in allowed:
                fail(f"{k} names {c!r}; the names are " + " ".join(allowed))
    dec = lists.get("JELLYFIN_HW_DECODE", [])
    if "JELLYFIN_HW_ENCODE" in lists and "h264" not in lists["JELLYFIN_HW_ENCODE"]:
        fail("JELLYFIN_HW_ENCODE must name h264: once Jellyfin encodes on the card, H.264 is what it always encodes")
    for wide, base in (("hevc-10bit", "hevc"), ("hevc-rext", "hevc"), ("hevc-rext-12bit", "hevc"), ("vp9-10bit", "vp9")):
        if wide in dec and base not in dec:
            fail(f"JELLYFIN_HW_DECODE names {wide} without {base}, the codec it widens")

print("\n".join(out) if out else "CLEAN")
VALUES
)"
if [[ "${values}" == CLEAN ]]; then
  pass "addresses, VPN settings, secrets and profiles are consistent"
else
  while IFS= read -r line; do
    case "${line}" in
      "FAIL "*) bad "${line#FAIL }" ;;
      "NOTE "*) note "${line#NOTE }" ;;
      *) note "${line}" ;;
    esac
  done <<<"${values}"
fi

# --- rendering --------------------------------------------------------------
# Every tree renders with the real values, and once more with every profile on,
# so a template error on a path that is off today cannot wait until the day it
# is switched on. A value only a profile that is off needs is rightly empty,
# so in the second render each empty variable the templates name is a
# stand-in. The first has failed any that a profile that is on needs. In
# setup's run, Janitorr waits for keys that later steps make, and the first
# leaves its configuration out, as the stack step does.
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
profiles="${COMPOSE_PROFILES:-}"
if [[ "${FIRSTRUN_AHEAD:-}" == 1 && -n "$(janitorr_waits)" ]]; then profiles="${profiles//janitorr/}"; fi
if render_out="$(COMPOSE_PROFILES="${profiles}" render_trees "${ROOT}" "${work}/real" nftables decluttarr unpackerr janitorr slskd soularr 2>&1)"; then
  pass "every template renders with this .env"
else
  bad "a template does not render with this .env:"
  printf '%s\n' "${render_out}" | grep ERROR | sed 's/^/      /'
fi
all_profiles="$(tr ' ' ',' <<<"${KNOWN_PROFILES}")"
render_all_profiles() {
  local v
  export COMPOSE_PROFILES="${all_profiles}"
  for v in $(grep -rhoE '\$\{[A-Za-z_][A-Za-z0-9_]*\}' config/templates | tr -d '${}' | sort -u); do
    [[ -n "${!v:-}" ]] || export "${v}=stand-in"
  done
  render_trees "${ROOT}" "${work}/all" decluttarr unpackerr janitorr slskd soularr
}
if render_all="$(render_all_profiles 2>&1)"; then
  pass "every template renders with every profile on"
else
  bad "a template fails with every profile on:"
  printf '%s\n' "${render_all}" | grep ERROR | sed 's/^/      /'
fi
# Both trees are parsed: the one with every profile on holds every '#% if',
# and only the one with this .env holds the '#% else' its profiles choose.
# Decluttarr parses them with PyYAML, and Janitorr with SnakeYAML, PyYAML's
# port to Java, which Spring sets to refuse a key given twice. PyYAML keeps
# the last, so the loader below refuses it too. yq, where PyYAML is
# missing, does not.
if python3 -I -c 'import yaml' 2>/dev/null; then
  yaml_with=pyyaml
elif command -v yq >/dev/null; then
  yaml_with=yq
  note "PyYAML is not installed here: yq parsed the rendered decluttarr and janitorr configurations, and did NOT look for a key given twice, which Janitorr refuses: sudo apt install python3-yaml"
else
  yaml_with=none
  note "neither PyYAML nor yq is installed here: the rendered decluttarr and janitorr configurations were NOT parsed as YAML: sudo apt install python3-yaml"
fi
for tree in real all; do
  label="with this .env"
  [[ "${tree}" == all ]] && label="with every profile on"
  for f in "${work}/${tree}"/decluttarr/config.yaml "${work}/${tree}"/janitorr/application.yml; do
    [[ -f "${f}" ]] || continue
    name="${f#"${work}/${tree}"/}"
    case "${yaml_with}" in
      pyyaml)
        yaml_out="$(python3 -I - "${f}" "${name}" 2>&1 <<'YAML'
import sys
from collections.abc import Hashable
import yaml

class UniqueKeys(yaml.SafeLoader):
    def construct_mapping(self, node, deep=False):
        if isinstance(node, yaml.MappingNode):
            seen = set()
            for key_node, _ in node.value:
                if key_node.tag == "tag:yaml.org,2002:merge":
                    continue
                key = self.construct_object(key_node, deep=deep)
                if not isinstance(key, Hashable):
                    continue
                if key in seen:
                    raise yaml.constructor.ConstructorError("while constructing a mapping", node.start_mark,
                                                            f"found duplicate key {key}", key_node.start_mark)
                seen.add(key)
        return super().construct_mapping(node, deep=deep)

# Read as a stream, PyYAML quotes no line of the render, which holds the keys.
try:
    with open(sys.argv[1], encoding="utf-8") as stream:
        yaml.load(stream, Loader=UniqueKeys)
except (UnicodeDecodeError, yaml.YAMLError) as e:
    sys.exit(str(e).replace(sys.argv[1], sys.argv[2]))
YAML
)" || { bad "${name} is not valid YAML once rendered ${label}:"; printf '%s\n' "${yaml_out}" | sed 's/^/      /'; } ;;
      yq) yq '.' "${f}" >/dev/null 2>&1 || bad "${name} is not valid YAML once rendered ${label}" ;;
    esac
  done
  [[ "${tree}" == real && ! -f "${work}/real/unpackerr/unpackerr.conf" ]] && continue
  # From 1.0.0 Unpackerr serves a web interface and API unless listen_addr is
  # empty, and keeps its history beside its configuration unless keep_history
  # is 0 (pkg/unpackerr/start.go and historyfile.go at 1.1.1).
  toml_out="$(python3 - "${work}/${tree}/unpackerr/unpackerr.conf" 2>&1 <<'TOML'
import sys
try:
    import tomllib
except ImportError:
    sys.exit(0)
try:
    conf = tomllib.load(open(sys.argv[1], "rb"))
except tomllib.TOMLDecodeError as e:
    sys.exit("is not valid TOML: %s" % e)
if (conf.get("webserver") or {}).get("listen_addr") != "":
    sys.exit("has no empty [webserver] listen_addr: Unpackerr would serve its API on 0.0.0.0:5656, its configuration"
             " and the *arrs' keys behind it, and log a new password at every start")
if conf.get("keep_history") != 0:
    sys.exit("keeps history, keep_history not 0: Unpackerr would write it beside the read-only /config at every"
             " extract")
TOML
)" || bad "unpackerr.conf ${toml_out} once rendered ${label}"
done

# slskd and soularr, once rendered, and soularr's service: what keeps the
# two closed (config/templates/slskd, config/templates/soularr).
for tree in real all; do
  label="with this .env"
  [[ "${tree}" == all ]] && label="with every profile on"
  [[ -f "${work}/${tree}/slskd/slskd.yml" ]] || continue
  if [[ "${yaml_with}" != pyyaml ]]; then
    note "PyYAML is not installed here: slskd's rendered configuration was NOT read: sudo apt install python3-yaml"
    break
  fi
  soulseek_out="$(python3 -I - "${work}/${tree}" stacks <<'SOULSEEK' 2>&1
import configparser, glob, ipaddress, sys
import yaml

out = []
conf = yaml.safe_load(open(sys.argv[1] + "/slskd/slskd.yml", encoding="utf-8")) or {}
stack = {}
for f in sorted(glob.glob(sys.argv[2] + "/*.yaml")):
    stack.update((yaml.safe_load(open(f, encoding="utf-8")) or {}).get("services") or {})
soularr = stack.get("soularr") or {}
def fixed(service):
    return ((((stack.get(service) or {}).get("networks") or {}).get("apps")) or {}).get("ipv4_address")
# Each key's holder, the roles it may have, and why. soularr searches and
# downloads. Aurral does too, and reads slskd's download folder, which slskd
# names to an administrator alone. Either way, the two settings checked next
# keep slskd's settings and disk out of a key's reach.
ROLES = {
    "soularr": (("readonly", "readwrite"), "readwrite at most: an administrator's could restart slskd or log it out"
                " of Soulseek"),
    "aurral": (("administrator",), "administrator: slskd names its download folder to that role alone, and"
               " without it Aurral cannot find the files of an album it fetched"),
}
for key, what in (("remote_configuration", "its web interface could rewrite its settings, the scripts it runs among them"),
                  ("remote_file_management", "its web interface could delete files on disk")):
    if conf.get(key) is not False:
        out.append(f"slskd.yml's {key} is not false: {what}")
if (conf.get("flags") or {}).get("no_version_check") is not True:
    out.append("slskd.yml's flags.no_version_check is not true: it would ask GitHub for releases, which arrive here as a pin")
web = conf.get("web") or {}
auth = web.get("authentication") or {}
if auth.get("disabled") is not False or not auth.get("username") or not auth.get("password"):
    out.append("slskd.yml's web interface does not require its login, ARR_USER's")
for name, key in (auth.get("api_keys") or {}).items():
    key = key or {}
    if name not in ROLES:
        out.append(f"slskd.yml gives an API key to {name}, which is neither soularr nor Aurral: each key is named"
                   " for the service that holds it, and those two alone need one")
        continue
    if key.get("role") not in ROLES[name][0]:
        out.append(f"slskd.yml's API key {name} has the role {key.get('role')!r}, and {name} takes {ROLES[name][1]}")
    try:
        nets = [ipaddress.ip_network(c.strip()) for c in str(key.get("cidr") or "").split(",") if c.strip()]
    except ValueError:
        nets = []
    if not fixed(name) or [str(n) for n in nets] != [f"{fixed(name)}/32"]:
        out.append(f"slskd.yml's API key {name} is taken from {key.get('cidr')!r}, not {name}'s fixed address alone"
                   f" ({fixed(name)}/32): any container that reached slskd could use it")
integrations = conf.get("integrations") or {}
if integrations.get("scripts"):
    out.append("slskd.yml runs scripts on its events: a command run as the stack's account on whatever a peer sends")
if (conf.get("relay") or {}).get("enabled"):
    out.append("slskd.yml turns its relay on, which hands another slskd control of this one")
retention = conf.get("retention") or {}
kept = ((retention.get("transfers") or {}).get("download")) or {}
for state in ("succeeded", "errored", "cancelled"):
    if not isinstance(kept.get(state), int) or isinstance(kept.get(state), bool) or kept.get(state) <= 0:
        out.append(f"slskd.yml keeps a {state} download in its transfer list for ever: soularr clears none from"
                   f" v1.2.4, so retention.transfers.download.{state} must be a number of minutes")
if retention.get("files"):
    out.append("slskd.yml sets retention.files, which deletes downloads from disk whether or not Lidarr has"
               " imported them")
ini = configparser.RawConfigParser()
try:
    ini.read_string(open(sys.argv[1] + "/soularr/config.ini", encoding="utf-8").read())
except (OSError, configparser.Error) as e:
    out.append(f"soularr's config.ini does not parse: {e}")
else:
    if ini.get("Lidarr", "host_url", fallback="") != "http://lidarr:8686" or ini.get("Slskd", "host_url", fallback="") != "http://slskd:5030":
        out.append("soularr's config.ini does not ask Lidarr and slskd by their names on media_apps")
    if ini.get("Logging", "log_to_file", fallback="True").strip().lower() not in ("false", "no", "0", "off"):
        out.append("soularr's config.ini logs to a file of its own, beside its state, as well as to the journal")
    # What Lidarr 3.1.6's own profiles import, by extension: soularr would
    # otherwise fetch an album the profile Lidarr gives it then refuses.
    # ALAC, lossless, and AAC, lossy, share m4a.
    TAKES = {"Standard": {"mp3", "ogg", "m4a", "wma"}, "Lossless": {"flac", "m4a", "ape", "wv"}}
    decl = yaml.safe_load(open("config/static/downloads/downloads.yaml", encoding="utf-8")) or {}
    profile = (((decl.get("arrs") or {}).get("lidarr")) or {}).get("quality_profile")
    types = [x.strip().split(" ")[0].lower()
             for x in ini.get("Search Settings", "allowed_filetypes", fallback="flac,mp3").split(",") if x.strip()]
    # Only the files of the type it chose, so a shared folder's programs and
    # scripts never arrive (soularr.py, download_filter, at v1.2.4).
    if ini.get("Download Settings", "download_filtering", fallback="False").strip().lower() not in ("true", "yes", "1", "on") \
            or ini.get("Download Settings", "use_extension_whitelist", fallback="False").strip().lower() in ("true", "yes", "1", "on"):
        out.append("soularr's config.ini does not limit an album's files to the audio type it chose: download_filtering"
                   " True and use_extension_whitelist False, or a peer's programs come with the album")
    if profile in TAKES and set(types) - TAKES[profile]:
        out.append(f"soularr fetches {', '.join(sorted(set(types) - TAKES[profile]))}, and Lidarr's {profile} profile, which"
                   " downloads.yaml gives its music, imports none of it")
env = soularr.get("environment") or {}
if str(env.get("WEBUI_ENABLED", "true")).lower() != "false":
    out.append("soularr's WEBUI_ENABLED is not false: its web interface hands config.ini, both keys in it, to anyone,"
               " and replaces it with whatever is posted, without a login")
if soularr.get("ports"):
    out.append("soularr publishes a port, and serves nothing anyone should reach")
if set((soularr.get("networks") or {})) != {"apps"}:
    out.append("soularr joins a network other than media_apps, and needs no way out of the VM")
print("\n".join(out))
sys.exit(1 if out else 0)
SOULSEEK
)" && pass "slskd and soularr keep their settings, files and keys closed, rendered ${label}" \
    || { bad "slskd or soularr, rendered ${label}:"; printf '%s\n' "${soulseek_out}" | sed 's/^/      /'; }
done

# Aurral's service: what keeps its API, its folders and its plugin closed
# (stacks/library.yaml, docs/decisions.md, Aurral).
if [[ "${yaml_with}" == pyyaml ]]; then
  aurral_svc_out="$(python3 -I - stacks <<'AURRAL' 2>&1
import glob, re, sys
import yaml

stack = {}
for f in sorted(glob.glob(sys.argv[1] + "/*.yaml")):
    stack.update((yaml.safe_load(open(f, encoding="utf-8")) or {}).get("services") or {})
svc = stack.get("aurral") or {}
env = svc.get("environment") or {}
out = []
if not svc:
    out.append("stacks/ declare no aurral service")
WANT = {
    "AURRAL_APP_ORIGIN": ("https://music.${DOMAIN}", "its API would answer a page on another origin, music.aurral.org's"
                          " without it, with a household member's session"),
    "FILE_BROWSE_ROOTS": ("/data", "its folder browser would open /config, which holds every integration's key"),
    "AURRAL_YTDLP_ASSET": ("", "Aurral would replace the image's yt-dlp with a download from GitHub"),
    "OIDC_ADMIN_GROUPS": ("gateway-admins", "someone outside gateway-admins would administer Aurral and read its"
                          " sources' keys"),
}
for name, (value, why) in WANT.items():
    if svc and str(env.get(name)) != value:
        out.append(f"Aurral's {name} is {env.get(name)!r}, not {value!r}: {why}")
if svc and not re.fullmatch(r"\$\{PI_LAN_IP(?::\?[^}]*)?\}", str(env.get("TRUST_PROXY"))):
    now = repr(env["TRUST_PROXY"]) if "TRUST_PROXY" in env else "unset"
    out.append(f"Aurral's TRUST_PROXY is {now}, not ${{PI_LAN_IP}}: unset it trusts every private address, so a"
               " container beside it could forge the client its sign-in limit counts")
proxy_auth = sorted(k for k in env if str(k).startswith("AUTH_PROXY_"))
if proxy_auth:
    out.append(f"Aurral sets {', '.join(proxy_auth)}: proxy sign-in would take a user from a header the gateway never"
               " sends, so whoever forged it would be signed in")
groups = {g.strip() for g in str(env.get("OIDC_ALLOWED_GROUPS") or "").split(",") if g.strip()}
if svc and groups != {"jellyfin-users", "jellyfin-admins", "gateway-admins"}:
    out.append("Aurral's OIDC_ALLOWED_GROUPS is not jellyfin-users, jellyfin-admins and gateway-admins, the groups the"
               " gateway's client aurral admits")
if svc and svc.get("read_only") is not True:
    out.append("Aurral's root is not read-only")
if svc and "ALL" not in (svc.get("cap_drop") or []):
    out.append("Aurral keeps capabilities, and needs none")
# Its folders: the library, Lidarr's root and each client's folder for it,
# and nothing else of DATA_ROOT. Lidarr's root and the plugin read-only.
DATA = {"/data/media/aurral": False, "/data/media/music": True, "/data/torrents/aurral": False,
        "/data/usenet/complete/aurral": False, "/data/soulseek/downloads": False}
held = {}
for v in svc.get("volumes") or []:
    m = re.fullmatch(r"(.*):(/[^:]*)(?::([a-zA-Z,]+))?", str(v))
    if not m:
        out.append(f"Aurral's volume {v!r} does not parse as source:target[:mode]")
        continue
    held[m.group(2).rstrip("/")] = "ro" in (m.group(3) or "").split(",")
    if m.group(2) == "/data" or m.group(2).startswith("/data/") and m.group(2).rstrip("/") not in DATA:
        out.append(f"Aurral mounts {m.group(2)}, beyond its library, Lidarr's root and its download folders")
for target, ro in DATA.items():
    if svc and target not in held:
        out.append(f"Aurral does not mount {target}")
    elif svc and ro and not held[target]:
        out.append(f"Aurral mounts {target} writable, which Lidarr files and Aurral only plays")
if svc and held.get("/config/plugins/lidarr") is not True:
    out.append("Aurral's Lidarr plugin is not mounted read-only at /config/plugins/lidarr, from"
               " config/static/aurral/plugins/lidarr: Aurral could rewrite the code it runs")
if svc and set(svc.get("networks") or {}) != {"direct", "apps"}:
    out.append("Aurral joins networks other than media_direct and media_apps")
print("\n".join(out))
sys.exit(1 if out else 0)
AURRAL
)" && pass "Aurral's origin, trusted proxy, folder browser, folders, plugin and administrators are the stack's, and proxy sign-in is off" \
    || { bad "Aurral's service in stacks/library.yaml:"; printf '%s\n' "${aurral_svc_out}" | sed 's/^/      /'; }
fi

# Audiobookshelf's service: what keeps its root read-only, its books unwritten
# and its sign-in its own (stacks/library.yaml, docs/decisions.md,
# Audiobookshelf).
if [[ "${yaml_with}" == pyyaml ]]; then
  abs_svc_out="$(python3 -I - stacks <<'ABS' 2>&1
import glob, re, sys
import yaml

stack = {}
for f in sorted(glob.glob(sys.argv[1] + "/*.yaml")):
    stack.update((yaml.safe_load(open(f, encoding="utf-8")) or {}).get("services") or {})
svc = stack.get("audiobookshelf") or {}
env = svc.get("environment") or {}
out = []
if not svc:
    out.append("stacks/ declare no audiobookshelf service")
# Each of these would loosen what server/Server.js and server/auth/ at v3.0.1
# hold by default.
LOOSER = {
    "ALLOW_CORS": "its API would answer pages on any origin, with a household member's session",
    "ALLOW_IFRAME": "any site could frame its pages",
    "EXP_PROXY_SUPPORT": "it would follow redirects to any address, its filter of private ones off",
    "DISABLE_SSRF_REQUEST_FILTER": "a podcast or cover address could reach the LAN and the VM's other services",
    "SSRF_REQUEST_FILTER_WHITELIST": "the addresses it names would pass its filter of private ones",
    "JWT_SECRET_KEY": "its tokens would be signed with a key in .env and the units, not one only its database holds",
    "USE_X_ACCEL": "it would hand each file to an nginx in front of it, which the gateway is not",
}
for name, why in LOOSER.items():
    if svc and name in env:
        out.append(f"Audiobookshelf sets {name}: {why}")
if svc and str(env.get("ROUTER_BASE_PATH", "")) != "":
    out.append("Audiobookshelf sets ROUTER_BASE_PATH, so each start would rewrite the web client its image builds for"
               " the root of its host, which its read-only root refuses")
if svc and str(env.get("PORT")) != "13378":
    out.append(f"Audiobookshelf's PORT is {env.get('PORT')!r}, not '13378', where its port, the gateway and its"
               " health check reach it")
if svc and not re.fullmatch(r"\$\{PUID(?::\?[^}]*)?\}:\$\{PGID(?::\?[^}]*)?\}", str(svc.get("user"))):
    out.append(f"Audiobookshelf runs as {svc.get('user') or 'root'}, not ${{PUID}}:${{PGID}}: upstream's image has no"
               " user of its own")
if svc and svc.get("read_only") is not True:
    out.append("Audiobookshelf's root is not read-only")
if svc and "ALL" not in (svc.get("cap_drop") or []):
    out.append("Audiobookshelf keeps capabilities, and needs none")
# Its folders: its database, its metadata, and Bookshelf's root read-only,
# and nothing else of DATA_ROOT.
held = {}
for v in svc.get("volumes") or []:
    m = re.fullmatch(r"(.*):(/[^:]*)(?::([a-zA-Z,]+))?", str(v))
    if not m:
        out.append(f"Audiobookshelf's volume {v!r} does not parse as source:target[:mode]")
        continue
    held[m.group(2).rstrip("/")] = ("ro" in (m.group(3) or "").split(","), m.group(1))
    if (m.group(2) == "/data" or m.group(2).startswith("/data/")) and m.group(2).rstrip("/") != "/data/media/books":
        out.append(f"Audiobookshelf mounts {m.group(2)}, beyond Bookshelf's root")
for target in ("/config", "/metadata"):
    if svc and not re.fullmatch(r"\$\{CONFIG_ROOT(?::\?[^}]*)?\}/audiobookshelf" + target, (held.get(target) or (0, ""))[1]):
        out.append(f"Audiobookshelf's {target} is not CONFIG_ROOT/audiobookshelf{target}, which backup.sh keeps")
if svc and (held.get("/data/media/books") or (False,))[0] is not True:
    out.append("Audiobookshelf does not mount /data/media/books read-only: it would write covers and details beside"
               " each book Bookshelf files, as Bookshelf's own")
if svc and set(svc.get("networks") or {}) != {"direct"}:
    out.append("Audiobookshelf joins networks other than media_direct: nothing here calls it, and it calls nothing"
               " here")
print("\n".join(out))
sys.exit(1 if out else 0)
ABS
)" && pass "Audiobookshelf's user, root, folders, port and network are the stack's, and nothing loosens its sign-in or its requests" \
    || { bad "Audiobookshelf's service in stacks/library.yaml:"; printf '%s\n' "${abs_svc_out}" | sed 's/^/      /'; }
fi

# A template may only use what render.sh substitutes, and a container-side
# template only what config-render is given.
drift="$(python3 - <<'DRIFT'
import re, glob
vars_ = set(re.search(r"VARS='([^']*)'", open("scripts/render.sh").read()).group(1).split())
stack = open("stacks/automation.yaml").read()
block = stack[stack.index("\n  config-render:\n"):stack.index("\n  unpackerr:\n")]
given = set(re.findall(r"^\s{6}([A-Z_]+):", block, re.M))
out = []
for tmpl in sorted(glob.glob("config/templates/**/*.tmpl", recursive=True)):
    used = set(re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", open(tmpl).read()))
    for v in sorted(used - vars_):
        out.append(f"{tmpl} uses ${{{v}}}, which is not in VARS in scripts/render.sh")
    if "/nftables/" not in tmpl:
        for v in sorted(used - given):
            out.append(f"{tmpl} uses ${{{v}}}, which config-render's environment does not pass")
print("\n".join(out))
DRIFT
)" || drift="${drift:-the check stopped on the error above, so nothing in it was checked}"
[[ -z "${drift}" ]] && pass "every template variable is in render.sh's VARS and config-render's environment" \
  || { bad "template variables have drifted:"; printf '%s\n' "${drift}" | sed 's/^/      /'; }

# --- the firewall -----------------------------------------------------------
# nft -c needs a netlink socket even to parse. An unprivileged user namespace
# is enough on Debian 13. Otherwise root, or passwordless sudo.
nft_file="${work}/real/nftables/media.nft"
: > "${work}/nft.json"
if [[ ! -f "${nft_file}" ]]; then
  bad "the firewall did not render: its syntax was NOT checked"
elif ! command -v nft >/dev/null; then
  note "nft is not installed here: the firewall's syntax was NOT checked"
else
  if [[ $EUID -eq 0 ]]; then
    nft_out="$(nft -c -f "${nft_file}" 2>&1)"; nft_rc=$?
  elif unshare -rn true 2>/dev/null; then
    nft_out="$(unshare -rn nft -c -f "${nft_file}" 2>&1)"; nft_rc=$?
  elif sudo -n true 2>/dev/null; then
    nft_out="$(sudo -n nft -c -f "${nft_file}" 2>&1)"; nft_rc=$?
  else
    nft_rc=200
  fi
  case "${nft_rc}" in
    0) pass "the firewall parses (nft -c)" ;;
    200) note "the firewall's syntax was NOT checked: nft -c needs root, a user namespace or sudo" ;;
    *) bad "the firewall does not parse:"; printf '%s\n' "${nft_out}" | sed 's/^/      /' ;;
  esac
  # The rules as nft reads them, for the checks below: 172.30.1.53/32,
  # 2887647541 and 0xac1e0135 are each 172.30.1.53 to it. Loaded in a scratch
  # namespace, as firewall.sh --check does, and listed twice: as JSON to be
  # read, and as nft prints each rule, by its handle, to name one in a
  # failure. The namespace's tables are listed too, which are all the file
  # made there.
  if [[ "${nft_rc}" -eq 0 ]]; then
    if [[ $EUID -eq 0 ]]; then
      scratch=(unshare --net)
    elif unshare -rn true 2>/dev/null; then
      scratch=(unshare -rn)
    else
      scratch=(sudo -n unshare --net)
    fi
    "${scratch[@]}" sh -c 'nft -f "$1" && nft -s -a list table inet media && echo "@@JSON@@" && nft -j list table inet media && echo "@@TABLES@@" && nft -j list tables' \
      sh "${nft_file}" > "${work}/nft.both" 2>/dev/null || : > "${work}/nft.both"
    awk '/^@@JSON@@$/ { exit } { print }' "${work}/nft.both" > "${work}/nft.txt"
    awk '/^@@TABLES@@$/ { exit } json { print } /^@@JSON@@$/ { json = 1 }' "${work}/nft.both" > "${work}/nft.json"
    awk 'tables { print } /^@@TABLES@@$/ { tables = 1 }' "${work}/nft.both" > "${work}/nft.tables"
  fi
fi

# --- the firewall's one table -----------------------------------------------
# firewall.sh loads the rendered file whole, and nftables.service loads it at
# every boot, so it must replace table inet media and do nothing else
# (AGENTS.md section 3, invariant 9). A second table acts where nothing here
# reads it: a prerouting chain in one could give a LAN host the Pi's address
# before this table sees it. A flush ruleset, which Debian's own
# nftables.conf opens with, or a delete of another table empties netavark's,
# and the DNAT and masquerade every container lives by with it. nft lists no
# trace of a flush or a delete, so the file's statements are read here as
# nft's scanner reads them: one ends at a newline or ';' outside braces, '#'
# opens a comment outside a double-quoted string, and a backslash before a
# newline joins two lines. The shape check below holds what nft made of the
# file to table inet media too.
if [[ -f "${nft_file}" ]]; then
  onetable="$(python3 - "${nft_file}" <<'ONETABLE'
import sys
text = open(sys.argv[1]).read()
said, now, depth, i = [], [], 0, 0
while i < len(text):
    c = text[i]
    if c == '"':
        j = text.find('"', i + 1)
        j = len(text) if j < 0 else j
        if not depth:
            now.append(text[i:j + 1])
        i = j + 1
        continue
    if c == "#":
        j = text.find("\n", i)
        i = len(text) if j < 0 else j
        continue
    if c == "\\" and text[i + 1:i + 2] == "\n":
        now.append(" ")
        i += 2
        continue
    if c == "{":
        now.append(" { ... } " if not depth else "")
        depth += 1
    elif c == "}":
        depth -= 1
    elif not depth and c in "\n;":
        said.append(" ".join("".join(now).split()))
        now = []
    elif not depth:
        now.append(c)
    i += 1
said = [s for s in said + [" ".join("".join(now).split())] if s]
head, block = ["table inet media", "delete table inet media"], "table inet media { ... }"
if said[:2] != head or len(said) < 3 or set(said[2:]) != {block}:
    print("FAIL the rendered firewall must replace table inet media and do nothing else: table inet media,"
          " delete table inet media, then the table, and it reads: " + " | ".join(said))
else:
    print("OK the firewall's file replaces table inet media and touches no other table")
ONETABLE
)" || onetable="FAIL the check stopped on the error above, so what the firewall's file does beyond table inet media was NOT checked"
  report "the firewall's file" "${onetable}"
fi

# --- the firewall's shape ---------------------------------------------------
# That it parses says nothing of what it lets through, and the invariants
# below read only the addresses it keys exceptions to. Read as nft lists it,
# each part the house relies on is held to its shape here, so a rule
# deleted, widened, or added ahead of the drop it would defeat fails before
# the VM, where Proxmox's firewall would be the one thing left in its way:
#   input       policy drop, and nothing accepted but replies, loopback,
#               the listed ICMP, DHCP's answer, SSH on LAN_IF from
#               @ssh_from, which holds the Pi and ADMIN_SUBNET alone, and
#               on LAN_IF ICMPv6 echo replies ahead of the first drop and a
#               multicast querier's question, without either of which
#               smoke.sh's IPv6 check could never fail
#   the LAN     the Pi's DNAT'd connections accepted, then all else from
#               LAN_IF dropped, and nothing else that takes a LAN packet
#               accepted ahead of that drop
#   published   below the Pi's accept, every other DNAT'd connection dropped,
#               unconditionally, with nothing but the LAN's rules and
#               replies ahead of it: a container's, which netavark accepts
#               from any bridge
#   way out     what each declared bridge and podman0 sends out of LAN_IF
#               ends in a drop: of every private address from media_direct
#               and podman0, of everything from the rest. Nothing is
#               accepted ahead of it but its network's exceptions: from
#               media_vpn the tunnel's UDP to a public address on
#               VPN_ENDPOINT_PORT. From media_direct DNS to DNS_SERVERS, the
#               internet and Jellyfin's Pi 443. From media_ingress Homarr's
#               and qui's Pi 443. From podman0 DNS and the internet. An
#               exception to the Pi's 443 names the fixed addresses it is
#               for, which the invariants below tie to their services
#   between     what a declared bridge sends to another dropped, with
#               nothing that could take it accepted ahead of the drop:
#               netavark isolates no network from another, as Docker did.
#               Nothing that passes within media_apps or media_db, where the
#               containers meet, dropped, as br_netfilter, where it is
#               loaded, sends that through this chain too
#   podman0     reaches no container: what it sends anywhere but LAN_IF is
#               dropped
#   undeclared  what any other bridge sends, or is sent, dropped, the drops
#               naming exactly LAN_IF and the declared bridges, and nothing
#               that hands one the LAN, or hands it anything but the Pi's,
#               accepted ahead of them
#   tables      no table made by the file but this one. No chain but these
#               two. No jump, goto, queue or verdict map, and no named set
#               of interfaces, none of which this reads
if [[ -s "${work}/nft.json" ]]; then
  shape="$(NETWORKS="$(printf '%s\n' "${MEDIA_NETWORKS[@]}")" \
           python3 - "${work}/nft.json" "${work}/nft.txt" "${work}/nft.tables" <<'SHAPE'
import ipaddress, json, os, re, sys

E, out = os.environ, []
def fail(msg): out.append("FAIL " + msg)
lan, pi = E["LAN_IF"], ipaddress.ip_address(E["PI_LAN_IP"])
admin = ipaddress.ip_network(E["ADMIN_SUBNET"], strict=False)
resolvers = {ipaddress.ip_address(s.strip()) for s in E["DNS_SERVERS"].split(",") if s.strip()}
tunnel_port = E["VPN_ENDPOINT_PORT"]
declared = {}
for line in E["NETWORKS"].splitlines():
    name, _, _, _, bridge = line.split("|")
    declared[name] = bridge
named = set(declared.values()) | {lan}
# What each network may send out of LAN_IF ahead of its drop, by its class
# (AGENTS.md section 2). A wide network's drop is of private addresses
# alone, so the internet passes. A tunnel network sends the WireGuard UDP to
# a public address, a dns network DNS to DNS_SERVERS and an auth network
# Authentik on the Pi's 443 from fixed addresses. podman0, the bridge of
# Podman's default network, is held to media_direct's class without
# Authentik.
CLASSES = {"media_vpn": {"tunnel"}, "media_direct": {"wide", "dns", "auth"}, "media_ingress": {"auth"},
           "media_apps": set(), "media_db": set()}
ways = {"podman0": {"wide", "dns"}}
for name, bridge in declared.items():
    if name in CLASSES:
        ways[bridge] = CLASSES[name]
    else:
        fail(f"MEDIA_NETWORKS declares {name}, which this check gives no class: say in validate.sh what {bridge}"
             " may send out of LAN_IF, or its traffic goes unread")

listing = json.load(open(sys.argv[1]))["nftables"]
shown = {}
for line in open(sys.argv[2]):
    m = re.fullmatch(r"\s*(.*?)\s*# handle (\d+)\s*", line)
    if m and not m.group(1).endswith("{"):
        shown[int(m.group(2))] = m.group(1)
def show(rule):
    return shown.get(rule.get("handle")) or f"the rule at handle {rule.get('handle')}"
# What the file made in a namespace that held nothing before it: a table
# beside this one is loaded with it and read by nothing here.
made = [f"table {t.get('family')} {t.get('name')}" for t in (i.get("table") for i in json.load(open(sys.argv[3]))["nftables"]) if t]
if made != ["table inet media"]:
    fail(f"the rendered firewall makes {', '.join(made) or 'no table'}, not table inet media alone: firewall.sh, and"
         " every boot, would load the rest, which nothing here reads")
chains = {c["name"]: c for c in (i.get("chain") for i in listing) if c}
sets = {s["name"]: s for s in (i.get("set") for i in listing) if s}
rules = {}
for item in listing:
    if item.get("rule"):
        rules.setdefault(item["rule"].get("chain"), []).append(item["rule"])

# A rule as its verdict, each thing it matches as (op, values), and whatever
# else it does but count and log (a limit, a mangle) which narrows or
# changes it in a way this does not read, so it never passes for a shape.
# A verdict map chooses its verdict packet by packet, so it is one too, and
# one this does not read.
VERDICTS = ("accept", "drop", "reject", "return", "jump", "goto", "queue", "continue", "vmap")
IFACES = ("meta iifname", "meta oifname", "meta iif", "meta oif")
def parse(rule):
    verdict, matches, extra = None, {}, []
    for e in rule.get("expr") or []:
        kind = next(iter(e), None) if isinstance(e, dict) else None
        if kind in VERDICTS:
            verdict = kind
        elif kind == "match":
            left, right = e["match"].get("left") or {}, e["match"].get("right")
            if isinstance(left.get("meta"), dict):
                key = f"meta {left['meta'].get('key')}"
            elif isinstance(left.get("payload"), dict):
                key = f"{left['payload'].get('protocol')} {left['payload'].get('field')}"
            elif isinstance(left.get("ct"), dict):
                key = f"ct {left['ct'].get('key')}"
            else:
                key = json.dumps(left, sort_keys=True)
            items = right["set"] if isinstance(right, dict) and "set" in right else right if isinstance(right, list) else [right]
            values = frozenset(v if isinstance(v, str) else json.dumps(v, sort_keys=True) for v in items)
            # ct state in { established, related } is one of them, as == is.
            op = "==" if e["match"].get("op") == "in" else e["match"].get("op")
            if key in matches:
                extra.append(key)
            matches[key] = (op, values)
        elif kind not in ("counter", "log"):
            extra.append(str(kind))
    return verdict, matches, extra
def among(m, key, allowed):
    op, values = m.get(key, ("", frozenset()))
    return op == "==" and bool(values) and values <= allowed
def can(m, key, name):
    """Whether an iifname or oifname match can take NAME: absent, it takes every interface."""
    for k in (f"meta {key}", f"meta {key[:3]}"):
        if k in m:
            op, names = m[k]
            hit = any(n == name or (n.endswith("*") and name.startswith(n[:-1])) for n in names)
            if hit != (op == "=="):
                return False
    return True
def only(m, key, name):
    """Whether NAME is one of the interfaces the rule names, by name and by == alone."""
    op, names = m.get(f"meta {key}", ("", frozenset()))
    return op == "==" and name in names and f"meta {key[:3]}" not in m
def exactly(m, key, names):
    """Whether the rule's interfaces are NAMES and no other, by name and by == alone."""
    return m.get(f"meta {key}") == ("==", frozenset(names)) and f"meta {key[:3]}" not in m
def foreign(m, key, also=frozenset()):
    """Whether an iifname or oifname match can take a bridge that is not declared, not LAN_IF and not in ALSO."""
    for k in (f"meta {key}", f"meta {key[:3]}"):
        if k in m and m[k][0] == "==" and m[k][1] <= named | also:
            return False
    return True
def replies(m):
    return among(m, "ct state", {"established", "related"})
def admits(verdict):
    # A return from a base chain is its policy, which is accept in forward.
    return verdict in ("accept", "return")
def spans(name):
    s = sets.get(name)
    if s is None:
        return None
    got = []
    for v in s.get("elem") or []:
        if isinstance(v, dict) and isinstance(v.get("elem"), dict):
            v = v["elem"].get("val")
        if isinstance(v, dict) and isinstance(v.get("prefix"), dict):
            n = ipaddress.ip_network(f"{v['prefix']['addr']}/{v['prefix']['len']}", strict=False)
            got.append((n[0], n[-1]))
        elif isinstance(v, dict) and isinstance(v.get("range"), list):
            got.append(tuple(map(ipaddress.ip_address, v["range"])))
        else:
            got.append((ipaddress.ip_address(v), ipaddress.ip_address(v)))
    return got
def listed(got):
    return ", ".join(str(lo) if lo == hi else ", ".join(map(str, ipaddress.summarize_address_range(lo, hi)))
                     for lo, hi in got) or "nothing"

for name in sorted(set(chains) - {"input", "forward"}):
    fail(f"table inet media has a chain {name}, which nothing here reads, so what it lets through is unchecked")
for chain in ("input", "forward"):
    for r in rules.get(chain, []):
        verdict, m, _ = parse(r)
        if verdict in ("jump", "goto", "queue", "vmap"):
            how = "a verdict map" if verdict == "vmap" else verdict
            fail(f"the firewall's {chain} chain hands packets on with {how}, which this does not follow: {show(r)}")
        # Which interfaces a named set holds is not read here, so a rule
        # matching one could stand for any drop, or widen any accept.
        if any(n.startswith("@") for k in IFACES if k in m for n in m[k][1]):
            fail(f"the firewall's {chain} chain matches interfaces against a named set, which this does not read: {show(r)}")

# The sets the exceptions name, as .env renders them.
got = spans("pi")
if got != [(pi, pi)]:
    fail(f"the firewall's set pi holds {listed(got or [])}, not PI_LAN_IP alone: every address in it reaches the"
         " published ports as Traefik does, round the gateway's forward authentication")
got = spans("ssh_from")
# auto-merge joins the Pi to ADMIN_SUBNET where the two touch, a Pi at .240
# beside .224/28 listing as one range, so a range is held to them address
# by address, not by its two ends: what is left of it once both are taken
# out must be nothing.
alone = ipaddress.ip_network(f"{pi}/32")
def beyond(lo, hi):
    rest = list(ipaddress.summarize_address_range(lo, hi))
    for keep in (alone, admin):
        rest = [p for n in rest for p in (n.address_exclude(keep) if keep.subnet_of(n) else () if n.subnet_of(keep) else (n,))]
    return rest
if not got or any(beyond(lo, hi) for lo, hi in got):
    fail(f"the firewall's set ssh_from holds {listed(got or [])}: SSH is for the Pi and ADMIN_SUBNET alone")
got = spans("resolvers")
if got is None or any(lo != hi for lo, hi in got) or {lo for lo, _ in got} != resolvers:
    fail(f"the firewall's set resolvers holds {listed(got or [])}, not DNS_SERVERS: every address in it is reached"
         " on 53 by media_direct and podman0")
# What the way-out drops call home: the reserved ranges proxmox_firewall in
# scripts/lib.sh leaves out of the internet, and no fewer.
RESERVED = [ipaddress.ip_network(n) for n in ("0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16",
                                              "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4", "240.0.0.0/4")]
got = spans("private")
held = sorted(ipaddress.collapse_addresses(p for lo, hi in got or [] for p in ipaddress.summarize_address_range(lo, hi)))
if held != sorted(ipaddress.collapse_addresses(RESERVED)):
    fail(f"the firewall's set private holds {listed(got or [])}, not the reserved ranges Proxmox's firewall leaves out of"
         " the internet: what media_direct and podman0 may reach, and the tunnel may not, is home everywhere else")

# The input chain: what reaches the VM itself.
ICMP = {"echo-request", "destination-unreachable", "time-exceeded"}
ICMPV6 = {"destination-unreachable", "packet-too-big", "time-exceeded", "parameter-problem", "echo-request",
          "nd-router-advert", "nd-neighbor-solicit", "nd-neighbor-advert"}
DEPS = {"ip protocol", "ip6 nexthdr", "meta l4proto", "meta nfproto"}
def icmp(m, kind, types, protos, iface=None):
    keys = set(m) - ({"meta iifname"} if iface else set())
    deps = keys - {f"{kind} type"}
    return f"{kind} type" in keys and among(m, f"{kind} type", types) and deps <= DEPS \
        and all(among(m, k, protos) for k in deps) and (not iface or among(m, "meta iifname", {iface}))
V4, V6 = {"icmp", "ipv4"}, {"icmpv6", "ipv6-icmp", "ipv6"}
def echo_reply(m):
    return "meta iifname" in m and icmp(m, "icmpv6", {"echo-reply"}, V6, lan)
def querier(m):
    return "meta iifname" in m and icmp(m, "icmpv6", {"mld-listener-query"}, V6, lan)
def host_service(m):
    keys = set(m)
    if keys == {"ct state"}:
        return replies(m)
    if keys in ({"meta iif"}, {"meta iifname"}):
        return among(m, keys.pop(), {"lo"})
    if icmp(m, "icmp", ICMP, V4) or icmp(m, "icmpv6", ICMPV6, V6) or echo_reply(m) or querier(m):
        return True
    if keys == {"udp sport", "udp dport"}:
        return among(m, "udp sport", {"67"}) and among(m, "udp dport", {"68"})
    if keys == {"meta iifname", "ip saddr", "tcp dport"}:
        return among(m, "meta iifname", {lan}) and among(m, "ip saddr", {"@ssh_from"}) and among(m, "tcp dport", {"22"})
    return False
head = chains.get("input") or {}
if head.get("hook") != "input" or head.get("policy") != "drop":
    fail("the firewall's input chain is not hooked to input with policy drop: whatever listens on the VM itself"
         " would answer every device at home")
inputs = [(r, *parse(r)) for r in rules.get("input", [])]
more = [show(r) for r, verdict, m, extra in inputs if verdict == "accept" and (extra or not host_service(m))]
if more:
    fail(f"the firewall's input chain accepts more than replies, loopback, the listed ICMP, ICMPv6 echo replies and"
         f" multicast queries on {lan}, DHCP's answer and SSH on {lan} from @ssh_from: " + "; ".join(more))
# smoke.sh pings ff02::1 to prove that Proxmox passes no IPv6. Each answer
# matches no connection conntrack keeps, so it is invalid, and dropped by
# the first drop it meets: the check could then never fail.
echo_at = next((i for i, (_, v, m, x) in enumerate(inputs) if v == "accept" and not x and echo_reply(m)), None)
drop_at = next((i for i, (_, v, m, x) in enumerate(inputs) if v in ("drop", "reject")), None)
if echo_at is None or drop_at is not None and drop_at < echo_at:
    fail(f"the firewall's input chain does not accept ICMPv6 echo replies on {lan} ahead of its first drop, as"
         f" iifname {lan} icmpv6 type echo-reply accept: each answer to smoke.sh's ping of ff02::1 is one conntrack"
         " calls invalid, so its check that Proxmox passes no IPv6 could never fail")
if not any(v == "accept" and not x and querier(m) for _, v, m, x in inputs):
    fail(f"the firewall's input chain does not accept multicast queries on {lan}, as iifname {lan} icmpv6 type"
         " mld-listener-query accept: on a LAN with a querier, a bridge that snoops then passes this VM no host's"
         " question for its address, and smoke.sh's check that Proxmox passes no IPv6 could never fail")

# The forward chain, in order: each drop the house relies on, and every
# accept ahead of it that could take what it drops.
head = chains.get("forward") or {}
if head.get("hook") != "forward":
    fail("table inet media has no forward chain hooked to forward, so nothing it says about the stack's traffic applies")
order = [(r, *parse(r)) for r in rules.get("forward", [])]
def first(test):
    return next((i for i, (_, v, m, x) in enumerate(order) if v in ("drop", "reject") and not x and test(m)), None)
defeats = {}
def ahead(stop, test, what):
    # Without the drop there is nothing to be ahead of. Its absence has failed.
    if stop is None:
        return
    for i, (r, v, m, x) in enumerate(order[:stop]):
        if admits(v) and not replies(m) and test(i, m, x):
            defeats.setdefault(i, (r, []))[1].append(what)

pi_at = next((i for i, (_, v, m, x) in enumerate(order) if v == "accept" and not x
              and set(m) == {"meta iifname", "ct status", "ip saddr"} and among(m, "meta iifname", {lan})
              and among(m, "ct status", {"dnat"}) and among(m, "ip saddr", {"@pi"})), None)
lan_at = first(lambda m: set(m) == {"meta iifname"} and only(m, "iifname", lan))
if lan_at is None:
    fail(f"the firewall's forward chain has no unconditional drop of what comes in on {lan}: every device at home"
         " reaches every published port, round the gateway's forward authentication")
if pi_at is None or lan_at is not None and pi_at > lan_at:
    fail(f"the firewall's forward chain has no accept of the Pi's DNAT'd connections ahead of the LAN's drop, as"
         f" iifname {lan} ct status dnat ip saddr @pi accept and nothing more: Traefik on the Pi would reach none"
         " of the apps")
ahead(lan_at, lambda i, m, x: i != pi_at and can(m, "iifname", lan), f"what comes in on {lan} from all but the Pi")

# A container that opens a port published at VM_MEDIA_HOST is DNAT'd and
# forwarded like the Pi's connection, and netavark accepts it from any bridge.
# A ct state match narrows the drop as an interface would: established was
# accepted at the top, so a drop of new alone leaves the rest.
dnat_at = first(lambda m: set(m) == {"ct status"} and among(m, "ct status", {"dnat"}))
if dnat_at is None:
    fail("the firewall's forward chain has no unconditional drop of a DNAT'd connection, as ct status dnat counter"
         " drop: a container that opens a port published at VM_MEDIA_HOST reaches the app round the gateway's"
         " forward authentication")
elif pi_at is not None and dnat_at < pi_at:
    fail("the firewall's forward chain drops every DNAT'd connection ahead of the Pi's accept: Traefik on the Pi"
         " would reach none of the apps")
ahead(dnat_at, lambda i, m, x: i != pi_at and not exactly(m, "iifname", {lan}),
      "a container's connection to a published port, where only the LAN's rules may stand ahead of it")

unkeyed = []
for bridge in sorted(ways):
    cls = ways[bridge]
    wide = "wide" in cls
    def egress(m, bridge=bridge, wide=wide):
        if not only(m, "iifname", bridge) or "meta oif" in m or "meta oifname" in m and not only(m, "oifname", lan):
            return False
        rest = set(m) - {"meta iifname", "meta oifname"}
        return not rest or wide and rest == {"ip daddr"} and among(m, "ip daddr", {"@private"})
    stop = first(egress)
    if stop is None:
        fail(f"the firewall's forward chain has no drop of what {bridge} sends out of {lan}"
             + (" to a private address: a container there reaches every host at home" if wide else
                ": a container there reaches the internet and every host at home"))
    def exception(i, m, x, bridge=bridge, cls=cls, stop=stop):
        if not can(m, "iifname", bridge) or not can(m, "oifname", lan):
            return False
        if x:
            return True
        keys = set(m) - {"meta iifname", "meta oifname", "ip saddr", "meta l4proto"}
        public = m.get("ip daddr") == ("!=", frozenset({"@private"}))
        tunnel = "tunnel" in cls and public and keys == {"ip daddr", "udp dport"} and among(m, "udp dport", {tunnel_port})
        dns = "dns" in cls and among(m, "ip daddr", {"@resolvers"}) and keys <= {"ip daddr", "th dport", "udp dport", "tcp dport"} \
            and len(keys) > 1 and all(among(m, k, {"53"}) for k in keys - {"ip daddr"})
        auth = "auth" in cls and keys == {"ip daddr", "tcp dport"} and among(m, "ip daddr", {"@pi"}) \
            and among(m, "tcp dport", {"443"})
        # Unkeyed, every container on the network inherits the exception.
        if auth and not (m.get("ip saddr", ("",))[0] == "==" and m["ip saddr"][1]
                         and all(re.fullmatch(r"\d{1,3}(\.\d{1,3}){3}", v) for v in m["ip saddr"][1])):
            unkeyed.append((bridge, order[i][0]))
            return False
        return not (wide and public or tunnel or dns or auth)
    allowed = {"tunnel": f"the tunnel's UDP to a public address on {tunnel_port}", "dns": "DNS to DNS_SERVERS",
               "wide": "the internet", "auth": "the Pi's 443 from fixed addresses"}
    ahead(stop, exception, f"what {bridge} sends out of {lan}, where "
          + (" and ".join(allowed[c] for c in ("tunnel", "dns", "wide", "auth") if c in cls) or "nothing")
          + " may stand ahead of it")
for bridge, r in unkeyed:
    fail(f"the firewall's forward chain accepts the Pi's 443 from {bridge} with no fixed source address: every"
         f" container there inherits the exception: {show(r)}")

# Between two declared bridges: netavark isolates no network from another,
# as Docker's isolation chains did, so each bridge's drop of what it sends
# to the rest is the one thing between them. A drop of all one bridge sends,
# media-vpn's, stands for each pair it takes.
bridges = sorted(set(declared.values()))
def between(m, src, dst):
    return set(m) <= {"meta iifname", "meta oifname"} and can(m, "iifname", src) and can(m, "oifname", dst)
for src in bridges:
    for dst in bridges:
        if src == dst:
            continue
        stop = first(lambda m, src=src, dst=dst: between(m, src, dst))
        if stop is None:
            fail(f"the firewall's forward chain has no drop of what {src} sends to {dst}: a container on one network"
                 " reaches every container on the other by its address, which netavark does not stop")
            continue
        ahead(stop, lambda i, m, x, src=src, dst=dst: can(m, "iifname", src) and can(m, "oifname", dst),
              f"what {src} sends to {dst}")
# And nothing that passes within media_apps or media_db, where the
# containers meet: br_netfilter, where it is loaded, sends what crosses one
# bridge through this chain too.
for name in sorted({"media_apps", "media_db"} & set(declared)):
    bridge = declared[name]
    for r, v, m, x in order:
        if v in ("drop", "reject") and not x and set(m) <= {"meta iifname", "meta oifname"} \
                and can(m, "iifname", bridge) and can(m, "oifname", bridge):
            fail(f"the firewall's forward chain drops what passes within {bridge}, where the containers of {name}"
                 f" reach each other, wherever br_netfilter is loaded: {show(r)}")
            break

# podman0 reaches no container: an ad hoc podman run is for the internet.
p0_at = first(lambda m: set(m) == {"meta iifname"} and only(m, "iifname", "podman0"))
if p0_at is None:
    fail("the firewall's forward chain has no unconditional drop of what podman0 sends, after its way out to the"
         " internet: a container started by hand reaches the stack's containers, and netavark keeps nothing in its"
         " way")
ahead(p0_at, lambda i, m, x: can(m, "iifname", "podman0") and not exactly(m, "oifname", {lan}),
      f"what podman0 sends anywhere but {lan}")

for key, way in (("iifname", "sends"), ("oifname", "is sent")):
    drops = [i for i, (_, v, m, x) in enumerate(order) if v in ("drop", "reject") and not x
             and set(m) == {f"meta {key}"} and m[f"meta {key}"][0] == "!="]
    covering = [i for i in drops if order[i][2][f"meta {key}"][1] <= named]
    if not drops:
        fail(f"the firewall's forward chain has no drop of what an undeclared bridge {way}: a network made by"
             " hand would carry traffic none of these rules has seen")
        continue
    if not covering:
        spared = order[drops[0]][2][f"meta {key}"][1] - named
        fail(f"the firewall's drop of what an undeclared bridge {way} spares {', '.join(sorted(spared))}, which"
             " MEDIA_NETWORKS does not declare and is not LAN_IF")
        continue
    lost = named - order[covering[0]][2][f"meta {key}"][1]
    if lost:
        fail(f"the firewall's drop of what an undeclared bridge {way} takes {', '.join(sorted(lost))} too, whose"
             " traffic would then go nowhere")
    if key == "iifname":
        # podman0's way out, held above, is no undeclared bridge's.
        ahead(covering[0], lambda i, m, x: foreign(m, "iifname", {"podman0"}) and can(m, "oifname", lan),
              f"what an undeclared bridge sends to {lan}")
    else:
        # The Pi's DNAT'd connections go wherever netavark publishes the port.
        ahead(covering[0], lambda i, m, x: i != pi_at and foreign(m, "oifname"),
              "what is sent to an undeclared bridge or podman0, where only the Pi's may stand ahead of it")

for i in sorted(defeats):
    r, what = defeats[i]
    fail(f"the firewall's forward chain accepts, ahead of the drop of {'. Of '.join(what)}: {show(r)}")
if not out:
    out.append(f"OK the firewall holds its shape: the VM answers SSH from the Pi and ADMIN_SUBNET alone, and hears"
               f" IPv6 echo replies and multicast queries on {lan}. {lan} reaches a container from the Pi alone, and no"
               " container reaches a published port. media_vpn sends the tunnel alone. media_direct and podman0 reach"
               " DNS_SERVERS and the internet and no other host at home, podman0 no container. No network reaches another, and"
               " media_apps and media_db reach within. The Pi's 443 is reached from fixed addresses alone, an"
               " undeclared bridge reaches nothing, and the file makes no other table")
print("\n".join(out))
SHAPE
)" || shape="FAIL the check stopped on the error above, so the firewall's shape was NOT checked"
  report "the firewall's shape" "${shape}"
else
  note "the firewall's shape was NOT checked: nft did not list it from a scratch namespace: its input chain, the LAN's way in, the drop of a container's connection to a published port, each bridge's way out and the drop of undeclared bridges"
fi

# --- Proxmox's firewall around the VM ---------------------------------------
# What make proxmox-firewall prints, walked as Proxmox evaluates it: past the
# source filter, each rule of the direction in order, the first match
# deciding, else the policy. A rule's addresses decide the family it exists
# in. It holds the file to what docs/01-proxmox.md section 6 promises, and
# smoke.sh proves the host enforces it. AGENTS.md section 8 records the file
# read by Proxmox's own compiler and simulator. The internet the file lists
# is held to the complement of the set table inet media calls private, so
# the two firewalls agree on what is home.
if ! pvefw="$(proxmox_firewall 2>&1)"; then
  bad "Proxmox's firewall for this VM did not render: ${pvefw}"
else
  pvewalk="$(PVEFW="${pvefw}" python3 - config/templates/nftables/media.nft.tmpl <<'PVEWALK'
import ipaddress, os, re, sys
env, out = os.environ, []
def fail(msg): out.append("FAIL " + msg)
ip, net = ipaddress.ip_address, ipaddress.ip_network
vm, pi = ip(env["VM_MEDIA_HOST"]), ip(env["PI_LAN_IP"])
admin = net(env["ADMIN_SUBNET"])
resolvers = [ip(s.strip()) for s in env["DNS_SERVERS"].split(",") if s.strip()]
block = re.search(r"set private \{.*?elements = \{([^}]*)\}", open(sys.argv[1]).read(), re.S)
private = [net(e.strip()) for e in block.group(1).split(",")] if block else []
if not private:
    fail("the walk found no private set in table inet media, so what the Proxmox file calls the internet was NOT checked")

sections, current = {}, None
for raw in env["PVEFW"].splitlines():
    line = raw.strip()
    head = re.fullmatch(r"\[(OPTIONS|RULES|IPSET ([A-Za-z0-9_-]+))\]", line)
    if head:
        current = head.group(1)
        sections[current] = []
    elif line:
        sections.setdefault(current, []).append(line)
extra = set(sections) - {"OPTIONS", "IPSET ipfilter-net0", "RULES"}
if extra:
    fail(f"the Proxmox file has sections the walk does not model: {sorted(map(str, extra))}")

options = dict(l.split(": ", 1) for l in sections.get("OPTIONS", []) if ": " in l)
want = {"enable": ("1", "the firewall is off"), "dhcp": ("0", "DHCP passes, for an address that is fixed"),
        "ipfilter": ("1", "the VM may send as any address"), "macfilter": ("1", "the VM may send as any MAC"),
        "ndp": ("0", "IPv6 neighbour discovery passes"), "radv": ("0", "the VM may advertise itself as an IPv6 router"),
        "policy_in": ("DROP", "what no rule admits reaches the VM"),
        "policy_out": ("DROP", "what no rule admits leaves the VM")}
for key, (value, why) in want.items():
    if options.get(key) != value:
        fail(f"the Proxmox file sets {key}: {options.get(key)} rather than {value}: {why}")
if sections.get("IPSET ipfilter-net0") != [str(vm)]:
    fail(f"ipfilter-net0 is {sections.get('IPSET ipfilter-net0')}, not VM_MEDIA_HOST alone: the VM may send as another address")

def addresses(value):
    nets = [net(a) for a in value.split(",")]
    if len({n.version for n in nets}) != 1:
        raise ValueError("mixes IPv4 and IPv6")
    return nets
def ports(value):
    spans = [p.split(":") for p in value.split(",")]
    return [(int(s[0]), int(s[-1])) for s in spans]
rules = []
for line in sections.get("RULES", []):
    words = line.split(" #", 1)[0].split()
    try:
        if len(words) < 2 or words[0] not in ("IN", "OUT") or words[1] not in ("ACCEPT", "DROP", "REJECT"):
            raise ValueError("is not DIRECTION ACTION")
        rule = {"dir": words[0], "action": words[1]}
        flags = words[2:]
        if len(flags) % 2:
            raise ValueError("has a flag without a value")
        for flag, value in zip(flags[::2], flags[1::2]):
            if flag in ("-source", "-dest"):
                rule[flag] = addresses(value)
            elif flag == "-p":
                rule[flag] = value
            elif flag == "-dport" and rule.get("-p") in ("tcp", "udp"):
                rule[flag] = ports(value)
            elif flag == "-log" and value in ("emerg", "alert", "crit", "err", "warning", "notice", "info", "debug", "nolog"):
                rule[flag] = value
            else:
                raise ValueError(f"uses {flag}, which the walk does not model")
        rules.append(rule)
    except ValueError as e:
        fail(f"the walk cannot read the Proxmox rule {line!r}: it {e}")

def verdict(direction, src, dst, proto, dport=None, policies=None):
    if direction == "OUT" and src.version == 4 and src != vm:
        return "DROP"
    for r in rules:
        family = {n.version for key in ("-source", "-dest") for n in r.get(key, [])}
        if r["dir"] != direction or (family and src.version not in family):
            continue
        if any(not any(a in n for n in r[key]) for key, a in (("-source", src), ("-dest", dst)) if key in r):
            continue
        if "-p" in r and r["-p"] != proto:
            continue
        if "-dport" in r and not any(lo <= (dport or -1) <= hi for lo, hi in r["-dport"]):
            continue
        return r["action"]
    return (policies or options).get("policy_in" if direction == "IN" else "policy_out", "ACCEPT")

def allowed(dst, proto, port):
    return (dst in resolvers and port == 53 and proto in ("tcp", "udp")) or \
           (dst == pi and proto == "tcp" and port in (443, 3128))
# Each block's first, middle and last address and its two neighbours: where
# the file's internet and the complement of the private set differ at all,
# one of them changes at a boundary, so an address either side is walked.
# Each is made in its block's own family: ::1 is an integer below 2**32, and
# taken as IPv4 it would walk 0.0.0.1, never the address the rule names.
def edges(n):
    lo, hi = int(n.network_address), int(n.broadcast_address)
    make = ipaddress.IPv4Address if n.version == 4 else ipaddress.IPv6Address
    return {make(p) for p in (lo - 1, lo, (lo + hi) // 2, hi, hi + 1) if 0 <= p < 2 ** n.max_prefixlen}
probes = [("tcp", p) for p in (22, 53, 80, 443, 445, 3128, 8006, 8096)] + \
         [("udp", p) for p in (53, 67, 68, 123, 137, 1900, 5353)] + [("icmp", None)]
# And every port span a rule names, at both ends and either side of them, over
# TCP and UDP, and every protocol a rule names: a grant on a port or protocol
# of its own is walked where it begins and ends, not only where one is feared.
edge_ports = {p for r in rules for lo, hi in r.get("-dport", []) for p in (lo - 1, lo, hi, hi + 1) if 1 <= p <= 65535}
probes += [(proto, p) for p in sorted(edge_ports) for proto in ("tcp", "udp")]
probes = list(dict.fromkeys(probes + [(r["-p"], None) for r in rules if "-p" in r]))
# Proxmox reads an option it cannot parse as its default, and policy_out's is
# ACCEPT, so every flow is walked a second time with both policies read so.
groups = {"must": [], "wrong": []}
lost = {"policy_in": "ACCEPT", "policy_out": "ACCEPT"}
def expect(want_accept, direction, src, dst, proto, port, label):
    shown = f"{direction} {src} -> {dst} {proto}{'/' + str(port) if port else ''}"
    got = verdict(direction, src, dst, proto, port)
    if (got == "ACCEPT") != want_accept:
        groups["wrong"].append(f"{label}: {shown} is {got}")
    elif verdict(direction, src, dst, proto, port, lost) != got:
        groups["wrong"].append(f"{label}: {shown} is {got} only by the policy, which an unreadable option line would make ACCEPT")
    groups["must"].append(label)

for r in resolvers:
    for proto in ("udp", "tcp"):
        expect(True, "OUT", vm, r, proto, 53, "DNS to DNS_SERVERS")
expect(True, "OUT", vm, pi, "tcp", 443, "Authentik through the Pi's 443")
expect(True, "OUT", vm, pi, "tcp", 3128, "Squid on the Pi")
internet = [net("0.0.0.0/0")]
for r in private:
    internet = [p for n in internet
                for p in (n.address_exclude(r) if r.subnet_of(n) else () if n.subnet_of(r) else (n,))]
named = [n for r in rules if r["dir"] == "OUT" for n in r.get("-dest", []) if n.version == 4]
for a in sorted(set().union(*(edges(n) for n in (*internet, *private, *named)))):
    if any(a in n for n in private):
        for proto, port in probes:
            if not allowed(a, proto, port):
                expect(False, "OUT", vm, a, proto, port, "home, broadcast and multicast")
    else:
        expect(True, "OUT", vm, a, "tcp", 443, "the internet")
        expect(True, "OUT", vm, a, "udp", 51820, "the internet")
for a in (pi, *resolvers):
    for proto, port in probes:
        if not allowed(a, proto, port):
            expect(False, "OUT", vm, a, proto, port, "the Pi and the resolvers, past their grants")
# IPv6 at a few addresses of its own and at the edges of every IPv6 block a
# rule names, each to each and both ways, on every port probed: an accept
# keyed on one IPv6 host, link-local or otherwise, is met where it begins.
six = sorted({ip("fe80::1"), ip("fe80::2"), ip("ff02::1"), ip("fd00::1"), ip("2606:4700:4700::1111"),
              *(a for r in rules for key in ("-source", "-dest") for n in r.get(key, []) if n.version == 6
                for a in edges(n))})
for src in six:
    for a in six:
        for proto, port in [*probes, ("icmpv6", None)] if a != src else ():
            expect(False, "OUT", src, a, proto, port, "IPv6")
            expect(False, "IN", src, a, proto, port, "IPv6 in")
for src in (pi, vm + 1, ip("172.30.1.96")):
    expect(False, "OUT", src, ip("1.1.1.1"), "tcp", 443, "a source other than VM_MEDIA_HOST")
for proto, port in (("tcp", 22), ("tcp", 443), ("tcp", 8096), ("tcp", 7575), ("icmp", None)):
    expect(True, "IN", pi, vm, proto, port, "the Pi, to anything")
# And every IPv4 address an IN rule names, at its edges, as a sender and as
# where it sends: an accept keyed on one host at home, or on an address but
# the VM's own (a broadcast, a container's routed through the VM) is
# otherwise never met, the senders and the VM's address being a fixed few.
named_in = {key: {a for r in rules if r["dir"] == "IN" for n in r.get(key, []) if n.version == 4 for a in edges(n)}
            for key in ("-source", "-dest")}
targets = sorted({vm, *named_in["-dest"]})
for a in sorted({admin.network_address, admin.broadcast_address, *(s for s in named_in["-source"] if s in admin)}):
    expect(True, "IN", a, vm, "tcp", 22, "SSH from ADMIN_SUBNET")
    expect(True, "IN", a, vm, "icmp", None, "ping from ADMIN_SUBNET")
    for dst in targets:
        for proto, port in probes if a != pi else ():
            if (proto, port) not in (("tcp", 22), ("icmp", None)):
                expect(False, "IN", a, dst, proto, port, "ADMIN_SUBNET, past SSH and ping")
lan = net(f"{vm}/24", strict=False)
strangers = {lan.network_address + 1, lan.broadcast_address - 1, vm - 1, admin.network_address - 1,
             *resolvers, ip("8.8.8.8"), *named_in["-source"]} - {pi, vm, *admin}
for a in sorted(strangers):
    for dst in targets:
        for proto, port in probes:
            expect(False, "IN", a, dst, proto, port, "any other host")

if groups["wrong"]:
    fail(f"the Proxmox file decides {len(groups['wrong'])} of {len(groups['must'])} walked flows wrongly:")
    out.extend("FAIL   " + w for w in groups["wrong"][:12])
elif not out:
    out.append(f"OK Proxmox's firewall for this VM, walked over {len(groups['must'])} flows. In, the Pi and "
               f"ADMIN_SUBNET's SSH and ping. Out, DNS_SERVERS, the Pi's 443 and 3128, and the public IPv4 "
               f"internet. Nothing over IPv6, nothing sent as another address, and so whatever the policies read")
print("\n".join(out))
PVEWALK
)"
  if [[ -z "${pvewalk}" ]]; then
    bad "the walk of Proxmox's firewall for this VM printed nothing, so the file was NOT checked"
  fi
  while IFS= read -r line; do
    case "${line}" in
      "OK "*) pass "${line#OK }" ;;
      "FAIL "*) bad "${line#FAIL }" ;;
      ?*) bad "the walk of Proxmox's firewall: ${line}" ;;
    esac
  done <<<"${pvewalk}"
fi

# --- the stacks' model ------------------------------------------------------
# compose.yaml as tools/quadlet.py reads it, as Compose did, which is what
# the units are rendered from. Every check after this one reads the model
# with every profile on, and each GPU file in turn.
model() { python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" "$@"; }
if cfg_out="$(model -q 2>&1)"; then
  pass "the stacks resolve with this .env"
  # A ${VAR} with no ':?' that .env does not set is an empty string, said
  # once in a warning, as Compose said it: a misspelt name becomes a blank
  # value.
  unset_vars="$(sed -nE 's/.*The \\?"([A-Za-z_][A-Za-z0-9_]*)\\?" variable is not set.*/\1/p' <<<"${cfg_out}" | sort -u)"
  [[ -z "${unset_vars}" ]] ||
    bad "the stack uses variables .env does not set, which are filled with nothing: $(paste -sd' ' <<<"${unset_vars}")"
else
  bad "the stacks do not resolve:"; printf '%s\n' "${cfg_out}" | sed 's/^/      /'
fi
if COMPOSE_PROFILES="${all_profiles}" model -f compose.yaml -f compose.gpu-intel.yaml --format json > "${work}/all.json" 2>"${work}/all.err" &&
   COMPOSE_PROFILES="${all_profiles}" model -f compose.yaml -f compose.gpu-nvidia.yaml --format json > "${work}/nvidia.json" 2>>"${work}/all.err"; then
  pass "the stack resolves with every profile and either GPU file"
else
  bad "the stack does not resolve with every profile on:"; sed 's/^/      /' "${work}/all.err"
  : > "${work}/all.json"
  : > "${work}/nvidia.json"
fi
if COMPOSE_PROFILES="${all_profiles}" model --format json > "${work}/real.json" 2>"${work}/real.err"; then
  pass "the stack resolves with every profile from COMPOSE_FILE"
else
  bad "the stack does not resolve with every profile from COMPOSE_FILE:"; sed 's/^/      /' "${work}/real.err"
  : > "${work}/real.json"
fi
units="$(stack_check_units)"
case "${units}" in
  "OK "*) pass "${units#OK }" ;;
  "NOTE "*) note "${units#NOTE }" ;;
  *) bad "${units#FAIL }" ;;
esac

# --- invariants, on the fully resolved model --------------------------------
# On the model COMPOSE_FILE starts, override files and all, and on
# compose.yaml with the Intel file, which is held to them before COMPOSE_FILE
# names it. Each with every profile on.
invariants() {
  NETWORKS="$(printf '%s\n' "${MEDIA_NETWORKS[@]}")" VM_MEDIA_HOST="${VM_MEDIA_HOST:-}" \
    PI_LAN_IP="${PI_LAN_IP:-}" DNS_SERVERS="${DNS_SERVERS:-}" \
    DATA_ROOT="${DATA_ROOT:-}" CONFIG_ROOT="${CONFIG_ROOT:-}" TUNNELLED="${MEDIA_TUNNELLED[*]}" UMASK="${UMASK:-}" DOMAIN="${DOMAIN:-}" \
    MEDIA_DIRS="$(media_dirs)" python3 - "$1" config/templates/nftables/media.nft.tmpl \
    "${work}/nft.json" <<'INVARIANTS'
import ipaddress, json, os, re, sys

model = json.load(open(sys.argv[1]))
nft = open(sys.argv[2]).read()
listed = json.load(open(sys.argv[3]))["nftables"] if os.path.getsize(sys.argv[3]) else []
services = model["services"]
data_root = os.environ["DATA_ROOT"].rstrip("/")
vm = os.environ["VM_MEDIA_HOST"]
out = []
def fail(msg): out.append(msg)

declared = {}
for line in os.environ["NETWORKS"].splitlines():
    name, subnet, rng, internal, bridge = line.split("|")
    declared[name] = (ipaddress.ip_network(subnet), ipaddress.ip_network(rng), internal == "true", bridge)

# Networks: all external, all declared, and the firewall names every bridge.
for key, net in model.get("networks", {}).items():
    if not net.get("external"):
        fail(f"network {key} is not external: host-prep.sh creates every network, with its bridge name pinned")
    elif net.get("name") not in declared:
        fail(f"network {net.get('name')} is not in MEDIA_NETWORKS in scripts/lib.sh")
for name, (_, _, _, bridge) in declared.items():
    if f'"{bridge}"' not in nft:
        fail(f"the firewall template never names bridge {bridge} ({name}), so it would drop that network's traffic as undeclared")
named = set(re.findall(r'"(media-[a-z]+)"', nft))
# Whole addresses: 172.30.1.9 is not named by 172.30.1.96.
addrs = set(re.findall(r"(?<![\d.])\d{1,3}(?:\.\d{1,3}){3}(?![\d.])", nft))
extra = named - {b for *_, b in declared.values()}
if extra:
    fail("the firewall names bridges no network uses: " + ", ".join(sorted(extra)))

namespace = {n for n, s in services.items() if s.get("network_mode") == "service:gluetun"}
# Each *arr, by the prefix it reads its settings under: Bookshelf is Readarr's.
arrs = {"sonarr": "SONARR", "radarr": "RADARR", "lidarr": "LIDARR", "prowlarr": "PROWLARR", "bookshelf": "READARR"}
tunnelled = set(os.environ["TUNNELLED"].split())
for name in sorted(tunnelled - namespace):
    fail(f"service {name} talks to indexers, trackers or providers and is not in gluetun's namespace"
         ", so it would reach them outside the tunnel" if name in services
         else f"MEDIA_TUNNELLED in scripts/lib.sh names {name}, which no stack declares")
for name in sorted(namespace - tunnelled):
    fail(f"service {name} is in gluetun's namespace but not in MEDIA_TUNNELLED in scripts/lib.sh")
gluetun = services.get("gluetun", {})
# No network has a name service, so an alias names nothing: a service's name
# reaches the rest through the hosts lines held below.
for name, s in sorted(services.items()):
    for net, cfg in sorted((s.get("networks") or {}).items()):
        if (cfg or {}).get("aliases"):
            fail(f"service {name} gives itself aliases on {net}, which no name service here answers: the hosts"
                 " lines stacks/vpn.yaml explains name it instead")
# The second kill switch filters media-vpn alone, so another network that is
# not internal would give the namespace a way out it does not cover.
for net in gluetun.get("networks") or {}:
    gname = model["networks"][net].get("name")
    if gname != "media_vpn" and gname in declared and not declared[gname][2]:
        fail(f"gluetun joins {gname}, but only media_vpn and internal networks may carry its namespace, as the VM firewall's second kill switch filters media-vpn alone")

# Images built here rather than pulled: from which directory, with which
# build arguments, and where each file a Dockerfile adds may come from. Each
# is tagged media-<service>:<the release its Dockerfile's upstream stage
# builds from>, is never pulled, since a registry's image of that name is no
# one's here, and fetches each file it adds against a sha256. FlareSolverr's
# packages come through apt instead, which checks each against Debian's
# signed index, at least the Chromium its CHROMIUM_FLOOR names, which
# check-tags.sh reads.
BUILT = {
    "homarr": ("images/homarr", {"ORIGIN": "https://mediahub.{DOMAIN}"},
               r"https://raw\.githubusercontent\.com/homarr-labs/dashboard-icons/[0-9a-f]{40}/\S+",
               "one commit of dashboard-icons"),
    "tdarr": ("images/tdarr", {}, r"https://registry\.npmjs\.org/monaco-editor/-/monaco-editor-\d+\.\d+\.\d+\.tgz",
              "the npm registry's monaco-editor"),
    "bazarr": ("images/bazarr", {}, None, None),
    "flaresolverr": ("images/flaresolverr", {}, None, None),
    "aurral": ("images/aurral", {}, None, None),
    "audiobookshelf": ("images/audiobookshelf", {}, None, None),
}
for name in sorted(set(BUILT) - set(services)):
    fail(f"BUILT in validate.sh names {name}, which no stack declares")
try:
    floor = re.findall(r"(?m)^ARG CHROMIUM_FLOOR=(\S*)$", open("images/flaresolverr/Dockerfile", encoding="utf-8").read())
except OSError as exc:
    fail(f"FlareSolverr's Chromium floor is unchecked: {exc}")
else:
    if len(floor) != 1 or not re.fullmatch(r"\d+(\.\d+){3}-[0-9A-Za-z.+~]+~deb\d+u\d+", floor[0]):
        fail("images/flaresolverr/Dockerfile names no CHROMIUM_FLOOR, or not one Debian release of chromium such as"
             " 156.0.8078.129-1~deb12u1: its build and check-tags.sh read it")
# Every icon the boards' declaration names is one images/homarr serves from
# Homarr's own origin: an address elsewhere would send each visitor's
# browser there, and one the image lacks would draw nothing.
try:
    served = set(re.findall(r"(?m)^ADD\s.*\s/tmp(/icons/\S+)\s*$", open("images/homarr/Dockerfile", encoding="utf-8").read()))
    declaration = open("config/static/homarr/dashboard.yaml", encoding="utf-8").read()
except OSError as exc:
    fail(f"the boards' icons are unchecked: {exc}")
else:
    named = re.findall(r"\bicon:\s*\"?([^\s\",}]+)", declaration)
    for icon in sorted(set(named) - served):
        fail(f"config/static/homarr/dashboard.yaml names the icon {icon}, which images/homarr/Dockerfile does not fetch"
             ": an icon is one Homarr serves itself, at /icons/")
    if "jsdelivr" in re.sub(r"(?m)(^|\s)#.*$", r"\1", declaration).lower():
        fail("config/static/homarr/dashboard.yaml names jsDelivr outside its comments")

# What each service adds back after dropping ALL, each set found by a run of
# its start with every other capability gone (docs/decisions.md, its row).
# Every other service adds none.
LSIO = {"CHOWN", "DAC_OVERRIDE", "FOWNER", "KILL", "SETGID", "SETUID"}
HELD = {name: LSIO for name in ("bazarr", "bookshelf", "jellyfin", "lidarr", "prowlarr", "qbittorrent", "radarr",
                                "sabnzbd", "sonarr")}
HELD.update({
    "dispatcharr": {"CHOWN", "DAC_OVERRIDE", "KILL", "SETGID", "SETUID"},
    "gluetun": {"NET_ADMIN", "NET_BIND_SERVICE"},
    "homarr": {"CHOWN", "DAC_OVERRIDE", "SETGID", "SETUID"},
    "profilarr": {"CHOWN", "DAC_OVERRIDE", "SETGID", "SETUID"},
    "tdarr": {"CHOWN", "DAC_OVERRIDE", "KILL", "SETGID", "SETUID"},
})
for name, s in sorted(services.items()):
    where = f"service {name}"
    mode = s.get("network_mode")
    if not mode and (not s.get("networks") or "default" in s.get("networks", {})):
        fail(f"{where} declares no networks, so it joins the project's default network, as Compose put it: an undeclared bridge the firewall drops")
    if mode and mode not in ("service:gluetun", "none"):
        fail(f"{where} uses network_mode {mode}")
    if "no-new-privileges:true" not in (s.get("security_opt") or []):
        fail(f"{where} lacks no-new-privileges")
    # A PID limit, at most 2048, so a fork bomb or a thread leak in one
    # service stops there rather than at the VM's own (docs/decisions.md).
    limit = s.get("pids_limit")
    if not isinstance(limit, int) or isinstance(limit, bool) or not 0 < limit <= 2048:
        fail(f"{where} has no pids_limit from 1 to 2048, so a fork bomb or a thread leak in it could take every"
             " process the VM can start")
    if s.get("privileged"):
        fail(f"{where} is privileged")
    # Every service drops ALL and adds back exactly what HELD names, so
    # NET_RAW, which crafts packets on any network a container shares,
    # gluetun's namespace among them, is never held. A name is read in any
    # case, with or without CAP_.
    caps = {key: {c.upper().removeprefix("CAP_") for c in s.get(key) or []} for key in ("cap_drop", "cap_add")}
    if "ALL" not in caps["cap_drop"]:
        fail(f"{where} keeps its runtime's default capabilities: drop ALL, and add back what a run of its start"
             " shows it needs")
    for c in sorted(caps["cap_add"] - HELD.get(name, set())):
        fail(f"{where} adds {c}, which no run of its start has needed")
    for c in sorted(HELD.get(name, set()) - caps["cap_add"]):
        fail(f"{where} does not add {c}, which its start needs")
    # An exact release names its version whole: major.minor.patch, or
    # major.minor for Postgres, and for Jellyfin from 12, whose releases have
    # two parts. A shorter tag (alpine:3.25, gluetun:v3) is an alias that moves
    # with each release. linuxserver's version- tag names one release and
    # follows only its rebuilds, as its plain release tags do.
    # A pulled image is pinned by its tag and by the digest of the index that
    # tag named when it was chosen, name:tag@sha256:<64 hex>: the tag says
    # which release, the digest that every host runs the same bytes of it.
    image = s.get("image", "")
    ref, _, digest = image.partition("@")
    repo, _, tag = ref.rpartition(":")
    twelve = repo == "ghcr.io/linuxserver/jellyfin" and re.match(r"(?:version-)?(\d+)\.\d+(?![\d.])", tag)
    parts = 2 if repo == "docker.io/library/postgres" or (twelve and int(twelve.group(1)) >= 12) else 3
    if name in BUILT:
        context, args, source, sources = BUILT[name]
        try:
            dockerfile = open(os.path.join(context, "Dockerfile"), encoding="utf-8").read()
        except OSError:
            dockerfile = ""
        up = re.search(r"(?m)^FROM\s+(\S+)\s+AS\s+upstream\s*$", dockerfile)
        base = up.group(1) if up else ""
        base_ref, _, base_digest = base.partition("@")
        if not re.match(r"^(ghcr\.io|docker\.io)/[^:@]+:[^:@]+$", base_ref) or \
                not re.search(r"(?<![\d.])\d+(\.\d+){2,}(?![\d.])", base_ref.rpartition(":")[2]) or \
                not re.fullmatch(r"sha256:[0-9a-f]{64}", base_digest):
            fail(f"{context}/Dockerfile's upstream stage is {base or 'missing'}, not an exact tag on an explicit registry"
                 " pinned by its digest")
        elif image != f"media-{name}:{base_ref.rpartition(':')[2]}":
            fail(f"{where} image {image!r} is not media-{name}:{base_ref.rpartition(':')[2]}, the release"
                 f" {context}/Dockerfile builds from")
        if s.get("pull_policy") != "never":
            fail(f"{where} may be pulled: media-{name} is built here, and a registry's image of that name is no one's here")
        build = s.get("build") or {}
        if os.path.realpath(str(build.get("context") or "")) != os.path.realpath(context):
            fail(f"{where} is not built from {context}")
        for key, want in args.items():
            want = want.format(DOMAIN=os.environ.get("DOMAIN", ""))
            got = (build.get("args") or {}).get(key)
            if got != want:
                fail(f"{where} is built with {key}={got!r}, not {want!r}")
        for line in re.findall(r"(?m)^ADD\b.*$", dockerfile):
            if source is None:
                fail(f"{context}/Dockerfile adds a file, though it is built from upstream's image alone: {line.strip()[:90]}")
            elif not re.fullmatch(r"ADD\s+--checksum=sha256:[0-9a-f]{64}\s+" + source + r"\s+/tmp/\S+", line.strip()):
                fail(f"{context}/Dockerfile adds a file with no sha256 to check it against, or from elsewhere than"
                     f" {sources}: {line.strip()[:90]}")
    elif not re.match(r"^(ghcr\.io|docker\.io)/[^:@]+:[^:@]+$", ref) or \
            not re.search(r"(?<![\d.])\d+(\.\d+){%d,}(?![\d.])" % (parts - 1), tag) or \
            not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        fail(f"{where} image {image!r} is not an exact tag on an explicit registry, pinned by its digest")
    for p in s.get("ports") or []:
        if p.get("host_ip") != vm:
            fail(f"{where} publishes {p.get('published')} on {p.get('host_ip') or 'every address'}, not VM_MEDIA_HOST")
    env = s.get("environment") or {}
    for key, value in env.items():
        if key.endswith("__AUTH__REQUIRED") and value != "Enabled":
            fail(f"{where} sets {key}={value}: every request here comes from PI_LAN_IP, which is a local address to it")
        if key.endswith("__AUTH__METHOD") and value != "Forms":
            fail(f"{where} sets {key}={value}; External would trust the proxy's address, which every container on the Pi also appears as")
    arr = [k for k in env if k.endswith("__AUTH__APIKEY")]
    if name in arrs:
        lacking = [k for k in (f"{arrs[name]}__AUTH__{v}" for v in ("APIKEY", "METHOD", "REQUIRED")) if k not in env]
        if lacking:
            fail(f"{where} lacks " + ", ".join(lacking) + ", so its authentication would be whatever its UI last saved")
    elif arr and not ({k.replace("APIKEY", "METHOD") for k in arr} <= set(env) and {k.replace("APIKEY", "REQUIRED") for k in arr} <= set(env)):
        fail(f"{where} pins its API key but not its authentication method and requirement")
    if name in namespace:
        dep = (s.get("depends_on") or {}).get("gluetun") or {}
        if dep.get("condition") != "service_healthy" or not dep.get("restart"):
            fail(f"{where} shares gluetun's namespace without depends_on gluetun service_healthy, restart: true")
        if s.get("ports"):
            fail(f"{where} publishes ports itself. In the namespace they belong to gluetun")
    for net, cfg in (s.get("networks") or {}).items():
        addr = (cfg or {}).get("ipv4_address")
        # An undeclared network has failed above, and has no range to hold it to.
        if addr and model["networks"][net].get("name") in declared:
            subnet, rng, _, _ = declared[model["networks"][net]["name"]]
            a = ipaddress.ip_address(addr)
            if a not in subnet or a in rng:
                fail(f"{where} fixes {addr}, which is outside {subnet} or inside its dynamic range {rng}")
            # On an internal network a fixed address is the one its hosts line
            # gives, held below. Elsewhere it exists for an exception.
            if addr not in addrs and not declared[model["networks"][net]["name"]][2]:
                fail(f"{where} has the fixed address {addr}, which the firewall never mentions")

# The hosts lines. No network has a name service (scripts/lib.sh,
# MEDIA_NETWORKS), so a container on media_apps finds the rest by its
# extra_hosts alone. Each names every service there at the address it fixes
# on media_apps, each member of gluetun's namespace at gluetun's, and nothing
# else but Authentik's name at the Pi and a neighbour at its fixed address on
# another network the two share. A member's lines are gluetun's.
apps_net = next((k for k, n in (model.get("networks") or {}).items() if n.get("name") == "media_apps"), None)
def fixed_on(s, net):
    return ((s.get("networks") or {}).get(net) or {}).get("ipv4_address")
table, holder = {}, {}
on_apps = sorted(n for n, s in services.items() if apps_net and apps_net in (s.get("networks") or {}))
for name in on_apps:
    addr = fixed_on(services[name], apps_net)
    if not addr:
        fail(f"service {name} holds no fixed address on media_apps, so no hosts line can name it: give it one below"
             " the dynamic range, and every hosts list on media_apps the line")
        continue
    if addr in holder:
        fail(f"services {holder[addr]} and {name} fix the same address on media_apps, {addr}")
    holder[addr] = name
    table[name] = addr
if "gluetun" in table:
    for member in sorted(namespace):
        # A member named after another, as dispatcharr-db is after dispatcharr, serves only that one, on the
        # namespace's loopback, so nothing on media_apps is given its name.
        if any(member.startswith(f"{other}-") for other in namespace):
            continue
        table[member] = table["gluetun"]
pi_ip, domain = os.environ["PI_LAN_IP"], os.environ["DOMAIN"]
for name, s in sorted(services.items()):
    hosts = {}
    for h in s.get("extra_hosts") or []:
        host, _, ip = h.partition("=")
        if hosts.get(host, ip) != ip:
            fail(f"service {name} gives {host} two addresses in its extra_hosts")
        hosts[host] = ip
    if name in namespace:
        if hosts:
            fail(f"service {name} is in gluetun's namespace and sets extra_hosts, which Podman refuses there: the"
                 " namespace's lines are gluetun's")
        continue
    mine = name in on_apps
    if mine:
        missing = sorted(h for h in table if h not in hosts)
        if missing:
            fail(f"service {name} is on media_apps, and its extra_hosts leave out {', '.join(missing)}, which it then"
                 " cannot reach by name")
        for h in sorted(h for h in table if h in hosts and hosts[h] != table[h]):
            fail(f"service {name}'s extra_hosts give {h} {hosts[h]}, not {table[h]}, the address it answers at on"
                 " media_apps")
    for h, ip in sorted(hosts.items()):
        if mine and h in table:
            continue
        if h == f"auth.{domain}" and ip == pi_ip:
            continue
        neighbour = services.get(h) or {}
        if any(fixed_on(neighbour, n) == ip for n in (s.get("networks") or {})
               if n != apps_net and n in (neighbour.get("networks") or {})):
            continue
        fail(f"service {name}'s extra_hosts name {h} at {ip}, which is no service on media_apps it shares, not"
             " Authentik's name at the Pi, and no neighbour's fixed address on another network the two share")

# And the other way: an address the firewall keys an exception on, left behind
# by a service that is gone, would pass to the next service fixed at it. Taken
# from nft's own listing, where a prefix or a range is every address it holds.
# One that holds all of 172.30.0.0/16, as the private set's 172.16.0.0/12
# does, singles out no container. A raw payload match (@nh,96,32) lists as a
# bare integer and is not read.
def spans(node):
    if isinstance(node, list):
        for v in node:
            yield from spans(v)
    elif isinstance(node, dict) and isinstance(node.get("prefix"), dict):
        n = ipaddress.ip_network(f"{node['prefix']['addr']}/{node['prefix']['len']}", strict=False)
        yield str(n), n[0], n[-1]
    elif isinstance(node, dict) and isinstance(node.get("range"), list):
        lo, hi = map(ipaddress.ip_address, node["range"])
        yield f"{lo}-{hi}", lo, hi
    elif isinstance(node, dict):
        for k, v in node.items():
            if k not in ("comment", "log"):
                yield from spans(v)
    elif isinstance(node, str):
        try:
            a = ipaddress.ip_address(node)
        except ValueError:
            return
        yield node, a, a

containers = ipaddress.ip_network("172.30.0.0/16")
fixed = {ipaddress.ip_address(cfg["ipv4_address"]) for s in services.values()
         for cfg in (s.get("networks") or {}).values() if (cfg or {}).get("ipv4_address")}
stray = set()
for shown, lo, hi in spans(listed):
    if lo.version != 4:
        continue
    single = lo == hi
    lo, hi = max(lo, containers[0]), min(hi, containers[-1])
    if lo <= hi and (lo, hi) != (containers[0], containers[-1]):
        held = int(hi) - int(lo) + 1
        unfixed = held - sum(lo <= a <= hi for a in fixed)
        if unfixed:
            stray.add((shown, single, unfixed, held))
for shown, single, unfixed, held in sorted(stray):
    if single:
        fail(f"the firewall names {shown}, which no service fixes: a service later given that address would inherit its exception")
    else:
        fail(f"the firewall names {shown}, and no service fixes {unfixed} of the {held} addresses it holds: a service later given one would inherit its exception")

# gluetun: the tunnel's own guarantees.
genv = gluetun.get("environment") or {}
want = {"DNS_SERVER": "on", "DNS_UPSTREAM_RESOLVER_TYPE": "dot", "VPN_TYPE": "wireguard",
        "HTTP_CONTROL_SERVER_ADDRESS": "127.0.0.1:8000",
        "HTTP_CONTROL_SERVER_AUTH_CONFIG_FILEPATH": "/gluetun-auth/config.toml"}
for k, v in want.items():
    if genv.get(k) != v:
        fail(f"gluetun's {k} is {genv.get(k)!r}, not {v!r}")
if "DOT" in genv:
    fail("gluetun sets DOT, a retro alias for DNS_SERVER at v3.41: use DNS_SERVER")
mounts = {v.get("target") for v in gluetun.get("volumes") or []}
for target in ("/gluetun-auth/config.toml", "/iptables/post-rules.txt"):
    if target not in mounts:
        fail(f"gluetun does not mount {target}")
# The tunnel's key reaches gluetun as the file host-prep.sh writes, root's,
# and no service through its environment, which container inspect hands to
# whoever reads the API, the gateway's Dozzle through the agent among them.
# Nor does any other service mount the file, a directory above it, or
# gluetun's mounts.
KEY_FILE, KEY_TARGET = "/etc/selfhost-media/wireguard_private_key", "/run/secrets/wireguard_private_key"
if str(genv.get("WIREGUARD_PRIVATE_KEY") or "").strip():
    fail("gluetun's environment carries WIREGUARD_PRIVATE_KEY, which inspect hands to whoever reads the API, the"
         f" gateway's Dozzle among them: gluetun reads its key from {KEY_TARGET}")
if genv.get("WIREGUARD_PRIVATE_KEY_SECRETFILE") != KEY_TARGET:
    fail(f"gluetun's WIREGUARD_PRIVATE_KEY_SECRETFILE is {genv.get('WIREGUARD_PRIVATE_KEY_SECRETFILE')!r},"
         f" not {KEY_TARGET!r}, where its key is bound")
# The preshared key, which a provider such as AirVPN gives, goes the same
# way, to a file of its own that host-prep.sh writes empty while .env has
# none.
PSK_FILE, PSK_TARGET = "/etc/selfhost-media/wireguard_preshared_key", "/run/secrets/wireguard_preshared_key"
if str(genv.get("WIREGUARD_PRESHARED_KEY") or "").strip():
    fail("gluetun's environment carries WIREGUARD_PRESHARED_KEY, which inspect hands to whoever reads the API:"
         f" gluetun reads it from {PSK_TARGET}")
if genv.get("WIREGUARD_PRESHARED_KEY_SECRETFILE") != PSK_TARGET:
    fail(f"gluetun's WIREGUARD_PRESHARED_KEY_SECRETFILE is {genv.get('WIREGUARD_PRESHARED_KEY_SECRETFILE')!r},"
         f" not {PSK_TARGET!r}, where its preshared key is bound")
for path, target, what in ((KEY_FILE, KEY_TARGET, "its key"), (PSK_FILE, PSK_TARGET, "its preshared key")):
    kb = [v for v in gluetun.get("volumes") or [] if v.get("target") == target]
    if len(kb) != 1 or kb[0].get("type") != "bind" or kb[0].get("source") != path or not kb[0].get("read_only") \
            or (kb[0].get("bind") or {}).get("create_host_path") is not False:
        fail(f"gluetun does not bind {path} read-only at {target} with create_host_path: false. host-prep.sh"
             f" writes {what} there, and a missing one must stop gluetun, never stand in as an empty directory")
# Its server list, the provider's servers and their keys, which choose where
# the tunnel goes, is in a folder host-prep.sh gives root alone, outside
# CONFIG_ROOT, whose folders the stack's account owns: gluetun holds no DAC
# capability to read any other.
LIST_DIR = "/var/lib/selfhost-media/gluetun"
lb = [v for v in gluetun.get("volumes") or [] if v.get("target") == "/gluetun"]
if len(lb) != 1 or lb[0].get("type") != "bind" or lb[0].get("source") != LIST_DIR \
        or (lb[0].get("bind") or {}).get("create_host_path") is not False:
    fail(f"gluetun does not bind {LIST_DIR} at /gluetun with create_host_path: false. host-prep.sh makes it root's,"
         " and gluetun, with no DAC capability, could read no folder of the stack's account")
secret_values = {k: os.environ.get(k, "").strip() for k in ("WIREGUARD_PRIVATE_KEY", "WIREGUARD_PRESHARED_KEY")}
for name, s in sorted(services.items()):
    if name != "gluetun":
        for v in s.get("volumes") or []:
            source = os.path.normpath(v.get("source") or "") if v.get("type") == "bind" else ""
            for path in (KEY_FILE, PSK_FILE, LIST_DIR):
                if source and (source == path or path.startswith(source.rstrip("/") + "/")
                               or source.startswith(path + "/")):
                    fail(f"service {name} mounts {source}, which reaches {path}, gluetun's: gluetun alone may")
        if any((ref.split(":")[1] if ref.startswith("container:") else ref.split(":")[0]) in ("gluetun", "media-gluetun")
               for ref in s.get("volumes_from") or []):
            fail(f"service {name} takes gluetun's mounts by volumes_from, and with them its keys")
    carried = sorted(k for k, v in (s.get("environment") or {}).items()
                     if any(value and str(v or "").strip() == value and (name, k) != ("gluetun", secret)
                            for secret, value in secret_values.items()))
    if carried:
        fail(f"service {name} carries a tunnel key in its environment, as {', '.join(carried)}, which inspect hands"
             " to whoever reads the API")
# With no role in its file, or no file, gluetun v3.41.3 gives its controls,
# PUT /v1/vpn/status among them, to anyone. A default role takes every route
# the file leaves out (middlewares/auth/settings.go, SetDefaults and
# SetDefaultRole, server.go, setupAuthMiddleware).
role_file = "config/static/gluetun/auth.toml"
if genv.get("HTTP_CONTROL_SERVER_AUTH_DEFAULT_ROLE", "{}") != "{}":
    fail(f"gluetun's HTTP_CONTROL_SERVER_AUTH_DEFAULT_ROLE is {genv['HTTP_CONTROL_SERVER_AUTH_DEFAULT_ROLE']!r}, not '{{}}'"
         ": that role would take every route the role file leaves out, stopping the tunnel among them")
for v in gluetun.get("volumes") or []:
    if v.get("target") != "/gluetun-auth/config.toml":
        continue
    source = v.get("source") or ""
    if os.path.realpath(source) != os.path.realpath(role_file):
        shown = source if os.path.relpath(source).startswith("..") else os.path.relpath(source)
        fail(f"gluetun's /gluetun-auth/config.toml is {shown}, not {role_file}: its roles decide who may stop the tunnel")
    elif not v.get("read_only"):
        fail(f"gluetun mounts {role_file} writable: it could rewrite the repository's roles for its control server")
try:
    import tomllib
    with open(role_file, "rb") as fh:
        roles = tomllib.load(fh).get("roles")
    if not (isinstance(roles, list) and len(roles) == 1 and isinstance(roles[0], dict)
            and roles[0].get("auth") == "none" and roles[0].get("routes") == ["GET /v1/version"]):
        shown = "no role" if roles is None else json.dumps(roles, default=str)[:200]
        fail(f"{role_file} must define one role, with auth \"none\" and the routes [\"GET /v1/version\"] alone, not {shown}"
             ": any other route it names is open to every member of the namespace, and with no role gluetun opens its"
             " controls, stopping the tunnel among them, to anyone")
except ImportError:
    fail(f"{role_file} was NOT read: it needs Python 3.11's tomllib")
except (OSError, ValueError) as e:
    fail(f"{role_file} could not be read as TOML ({e}), so the control server's roles were NOT checked")
# Invariant 4 on the model as well as .env: an override file can set these.
resolvers = set()
for s in [os.environ["PI_LAN_IP"], *os.environ["DNS_SERVERS"].split(",")]:
    try:
        resolvers.add(ipaddress.ip_address(s.strip()))
    except ValueError:
        pass
for s in filter(None, genv.get("FIREWALL_OUTBOUND_SUBNETS", "").split(",")):
    if not s.endswith("/32"):
        fail(f"gluetun's outbound subnet {s} is not a /32")
    try:
        net = ipaddress.ip_network(s.strip(), strict=False)
    except ValueError:
        fail(f"gluetun's outbound subnet {s!r} is not a network")
        continue
    if any(r in net for r in resolvers):
        fail(f"gluetun's outbound subnet {s} is a resolver: the namespace would have a DNS path outside the tunnel")

# The one-filesystem layout: the *arrs see the whole tree at /data, the
# download side sees only torrents, and Jellyfin reads the library only.
def binds(name):
    return {(v.get("source", "").rstrip("/"), v.get("target"), v.get("read_only", False))
            for v in services.get(name, {}).get("volumes") or [] if v.get("type") == "bind"}
def within(path, root):
    path, root = os.path.normpath(path), os.path.normpath(root)
    return path == root or path.startswith(root + "/")
def named(path):
    if not within(path, data_root):
        return os.path.normpath(path)
    return "DATA_ROOT" + os.path.normpath(path)[len(os.path.normpath(data_root)):]
for arr in ("sonarr", "radarr", "lidarr", "bookshelf"):
    if arr in services and (data_root, "/data", False) not in binds(arr):
        fail(f"{arr} does not mount DATA_ROOT at /data: imports would copy, or not find the download")
# qui among them: its Local file access reads qBittorrent's files at the
# paths qBittorrent names, so it needs the same mount (its docs'
# _partials/_local-filesystem-docker.mdx at v1.40.0).
for dl in ("qbittorrent", "unpackerr", "qui"):
    if dl in services and (data_root + "/torrents", "/data/torrents", False) not in binds(dl):
        fail(f"{dl} does not mount DATA_ROOT/torrents at /data/torrents")
    for source, target, _ in sorted(binds(dl)):
        if (within(source, data_root) or within(data_root, source)) and \
                (source, target) != (data_root + "/torrents", "/data/torrents"):
            fail(f"{dl} mounts {named(source)} at {target}: the download side mounts nothing of DATA_ROOT but"
                 " torrents/ at /data/torrents, so that it can neither read nor damage the library")
if "jellyfin" in services and (data_root + "/media", "/data/media", True) not in binds("jellyfin"):
    fail("jellyfin does not mount DATA_ROOT/media read-only at /data/media")
# Dispatcharr records to /data/recordings, fixed (apps/channels/tasks.py at
# v0.35.1), inside the config tree it mounts at /data: in Celery, which
# records, and in the web container, which lists and plays the recordings.
# DATA_ROOT/recordings is mounted over it in both, so a recording fills the
# HDD and not the OS disk, and nothing else of DATA_ROOT: it streams IPTV in
# the tunnel, with no use for the library or the downloads. Both run one
# release from one tree, so they mount the same and pin the same image.
for app in ("dispatcharr", "dispatcharr-celery"):
    if app not in services:
        continue
    if (data_root + "/recordings", "/data/recordings", False) not in binds(app):
        fail(f"{app} does not mount DATA_ROOT/recordings at /data/recordings: its recordings would fill the"
             " OS disk under CONFIG_ROOT")
    for source, target, _ in sorted(binds(app)):
        if (within(source, data_root) or within(data_root, source)) and \
                (source, target) != (data_root + "/recordings", "/data/recordings"):
            fail(f"{app} mounts {named(source)} at {target}: it mounts nothing of DATA_ROOT but recordings/"
                 " at /data/recordings")
if "dispatcharr" in services and "dispatcharr-celery" in services:
    if services["dispatcharr"].get("image") != services["dispatcharr-celery"].get("image"):
        fail("dispatcharr and dispatcharr-celery pin different images: Celery would run another release's tasks"
             " against the web container's migrations")
    if binds("dispatcharr") != binds("dispatcharr-celery"):
        fail("dispatcharr and dispatcharr-celery mount different trees: Celery reads the web container's secret"
             " key and writes the recordings it lists, both under /data")
# Lidarr loads any plugin under /config/plugins at every start, and installs
# one from any GitHub repository for whoever holds its key or a session
# (src/NzbDrone.Host/Bootstrap.cs and src/NzbDrone.Core/Plugins at
# v3.1.6.5079). An empty directory bound read-only there, CONFIG_ROOT/.empty,
# which host-prep.sh makes 0555 and refuses with anything in it, leaves it
# nothing to load and nowhere to write.
if "lidarr" in services:
    empty = os.path.join(os.environ["CONFIG_ROOT"].rstrip("/"), ".empty")
    plugins = [v for v in services["lidarr"].get("volumes") or [] if (v.get("target") or "").rstrip("/") == "/config/plugins"]
    if len(plugins) != 1 or plugins[0].get("type") != "bind" or not plugins[0].get("read_only") \
            or os.path.normpath(plugins[0].get("source") or "") != os.path.normpath(empty):
        fail("lidarr does not bind CONFIG_ROOT/.empty read-only at /config/plugins: it would install a plugin from"
             " GitHub for whoever holds LIDARR_API_KEY, and run it as Lidarr, with all of DATA_ROOT, at its next start")
# The config tree. host-prep.sh keeps CONFIG_ROOT and each folder above an
# app's root's, so no container can put a link in place of a folder another
# mounts. config-render alone mounts one of those, rendered, and writes as
# PUID within the folders host-prep.sh makes there, one for each tree.
config_root = os.path.normpath(os.environ["CONFIG_ROOT"])
made = {os.path.normpath(d) for d in os.environ["MEDIA_DIRS"].splitlines() if within(d, config_root)}
above = {config_root}
for d in made:
    while (d := os.path.dirname(d)) != config_root and within(d, config_root):
        above.add(d)
rendered = os.path.join(config_root, "rendered")
for name in sorted(services):
    for source, target, _ in sorted(binds(name)):
        source = os.path.normpath(source)
        if not within(source, config_root) or (name, source) == ("config-render", rendered):
            continue
        if source in above:
            fail(f"{name} mounts {source} at {target}, which root keeps above the apps' folders: it could put"
                 " a link in place of a folder another service mounts")
        elif os.path.dirname(source) not in above:
            fail(f"{name} mounts {source} at {target}, in a folder the stack's account owns, where a container"
                 " could put a link in its place: mount a folder whose parent host-prep.sh keeps root's")
if "config-render" in services:
    trees = set(str((services["config-render"].get("environment") or {}).get("RENDER_TREES") or "").split())
    folders = {os.path.basename(d) for d in made if os.path.dirname(d) == rendered}
    if trees != folders:
        fail(f"config-render renders {', '.join(sorted(trees)) or 'nothing'}, and media_dirs makes rendered/"
             f"{', rendered/'.join(sorted(folders))}: it can make no folder in rendered, which is root's")
# The data tree. host-prep.sh keeps DATA_ROOT, each folder in it that holds
# one media_dirs names and each folder below those root's, so no container
# can rename a folder it makes. Below one, where the apps write, a container
# could.
data_dirs = {os.path.normpath(d) for d in os.environ["MEDIA_DIRS"].splitlines() if within(d, data_root)}
holding = {os.path.normpath(data_root)}
for d in data_dirs:
    while (d := os.path.dirname(d)) != os.path.normpath(data_root) and within(d, data_root):
        holding.add(d)
for name in sorted(services):
    for source, target, _ in sorted(binds(name)):
        source = os.path.normpath(source)
        if not within(source, data_root) or source in data_dirs | holding:
            continue
        if os.path.dirname(source) in holding:
            fail(f"{name} mounts {named(source)} at {target}, which media_dirs does not name, so host-prep.sh"
                 " neither makes it nor keeps it root's: name it in media_dirs")
        else:
            fail(f"{name} mounts {named(source)} at {target}, in a folder the apps write, where a container could"
                 " put a link in its place: mount a folder media_dirs names, or one that holds one")
# Tdarr's start owns each entry under /temp by path, as root, with
# find -exec chown (/etc/cont-init.d/01-setup-perms at 3.14.00), and a chown
# by path follows a link. A service that wrote DATA_ROOT/transcode as Tdarr
# started could swap an entry it found for a link, and have Tdarr hand PUID
# whatever it mounts, DATA_ROOT/media among them. So no other service sees
# it: one that mounts a folder holding it binds CONFIG_ROOT/.empty read-only
# over it.
transcode = os.path.join(os.path.normpath(data_root), "transcode")
empty = os.path.join(config_root, ".empty")
for name in sorted(services):
    if name == "tdarr":
        continue
    mounts = {(os.path.normpath(s), os.path.normpath(t or ""), r) for s, t, r in binds(name)}
    for source, target, read_only in sorted(mounts):
        if within(transcode, source) and source != empty and not read_only:
            over = os.path.normpath(os.path.join(target, os.path.relpath(transcode, source)))
            if (empty, over, True) not in mounts:
                fail(f"{name} mounts {named(source)} at {target}, and so writes transcode, which Tdarr's start owns"
                     f" by path as root: bind CONFIG_ROOT/.empty read-only at {over}, or a link put there as"
                     " Tdarr starts hands PUID whatever Tdarr mounts")
# Unpackerr reads no UMASK, and Podman starts it under 0022, which takes the
# group's write from file_mode and dir_mode (pkg/unpackerr/start.go at 1.1.1).
# The model keeps the stack file's $$, which the container is handed as $.
if "unpackerr" in services:
    want = ["/bin/sh", "-c", 'umask "$$UMASK" && exec /unpackerr']
    have = services["unpackerr"].get("entrypoint")
    umask = (services["unpackerr"].get("environment") or {}).get("UMASK")
    if have != want or umask != os.environ["UMASK"]:
        fail(f"unpackerr's entrypoint is {have!r} with UMASK {umask!r}, not {want!r} with .env's"
             f" {os.environ['UMASK']!r}: under Podman's 0022 its extracts land 0644 and 0755, which no other"
             " member of PGID can change")
# qui reaches qBittorrent and nothing else, and keeps its own sign-in behind the
# gateway's (internal/config/config.go and docs/configuration at v1.40.0).
qui_file = "config/static/qui/config.toml"
if "qui" in services:
    qenv = services["qui"].get("environment") or {}
    for k, want, why in (("QUI__CHECK_FOR_UPDATES", "false", "it would ask api.autobrr.com for releases"),
                         ("QUI__DISABLE_SELF_UPDATE", "true", "its UI would replace the pinned binary with one from"
                                                              " GitHub"),
                         ("QUI__TRACKER_ICONS_FETCH_ENABLED", "false", "it would fetch each tracker's icon from the"
                                                                      " tracker's own site, and peer clients' logos"
                                                                      " from raw.githubusercontent.com")):
        if str(qenv.get(k, "")).lower() != want:
            fail(f"qui's {k} is {qenv[k] if k in qenv else 'unset'}, not {want}: {why}")
    # Its Problem reports answer 404 unless an experimental feature names
    # them, and their switch in Settings starts on (internal/experimental and
    # internal/models/problem_report.go at v1.40.0).
    if "problemreports" in str(qenv.get("QUI__EXPERIMENTAL_FEATURES", "")).lower():
        fail("qui's QUI__EXPERIMENTAL_FEATURES names problemReports: its Report a problem would send a report, logs"
             " and all, to bin.getqui.com at a click, switched on as it starts")
    for k in ("QUI__AUTH_DISABLED", "QUI__I_ACKNOWLEDGE_THIS_IS_A_BAD_IDEA", "QUI__AUTH_DISABLED_ALLOWED_CIDRS"):
        if k in qenv:
            fail(f"qui sets {k}: with its own sign-in off, anything that sends from PI_LAN_IP, the Pi's"
                 " containers among them, reaches every torrent past the gateway's sign-in")
    hosts = [h.strip().lower() for h in str(qenv.get("QUI__ALLOWED_HOSTS", "")).split(",") if h.strip()]
    if f"qbit.{os.environ['DOMAIN']}".lower() not in hosts or vm not in hosts:
        fail(f"qui's QUI__ALLOWED_HOSTS is {qenv.get('QUI__ALLOWED_HOSTS')!r}, not qbit.DOMAIN and VM_MEDIA_HOST."
             " Empty, it answers any Host, which lets a DNS rebinding reach it from a browser. Without either,"
             " the gateway's route, its health check or its monitor is answered 400")
    nets = {model["networks"][n].get("name") for n in services["qui"].get("networks") or {}}
    if nets - {"media_ingress", "media_apps"}:
        fail(f"qui joins {', '.join(sorted(nets - {'media_ingress', 'media_apps'}))}: it needs qBittorrent's alias on"
             " media_apps and its port on media_ingress, and no way out but its sign-in's")
    # Its configuration file is the repository's, which qui cannot rewrite, and
    # its database stays in /config (cmd/qui/main.go, internal/config/config.go).
    qcmd = services["qui"].get("command")
    if qcmd != ["serve", "--config-dir", "/etc/qui/config.toml"]:
        fail(f"qui's command is {qcmd!r}, not serve --config-dir /etc/qui/config.toml: it would write a configuration"
             " of its own in /config, whose empty allow list lets its External Programs start anything")
    qconf = [(os.path.realpath(source), ro) for source, target, ro in binds("qui") if target == "/etc/qui"]
    if qconf != [(os.path.realpath(os.path.dirname(qui_file)), True)]:
        fail(f"qui does not mount {os.path.dirname(qui_file)} read-only at /etc/qui: its configuration would be"
             " another file, or one it could rewrite")
    if qenv.get("QUI__DATA_DIR") != "/config":
        fail(f"qui's QUI__DATA_DIR is {qenv.get('QUI__DATA_DIR')!r}, not /config: its database would go beside its"
             " read-only configuration, where it cannot write, and out of the backup")
    # Its secret reaches it as the file host-prep.sh writes, as gluetun's key
    # does, and through no environment.
    QUI_FILE, QUI_TARGET = "/etc/selfhost-media/qui_session_secret", "/run/secrets/qui_session_secret"
    if "QUI__SESSION_SECRET" in qenv:
        fail(f"qui's environment carries QUI__SESSION_SECRET, which inspect hands to whoever reads the API, the"
             f" gateway's Dozzle among them: qui reads its secret from {QUI_TARGET}")
    if qenv.get("QUI__SESSION_SECRET_FILE") != QUI_TARGET:
        fail(f"qui's QUI__SESSION_SECRET_FILE is {qenv.get('QUI__SESSION_SECRET_FILE')!r}, not {QUI_TARGET!r}: with"
             " no secret, qui makes a new one at every start, and the credentials it stored stop opening")
    qb = [v for v in services["qui"].get("volumes") or [] if v.get("target") == QUI_TARGET]
    if len(qb) != 1 or qb[0].get("type") != "bind" or qb[0].get("source") != QUI_FILE or not qb[0].get("read_only") \
            or (qb[0].get("bind") or {}).get("create_host_path") is not False:
        fail(f"qui does not bind {QUI_FILE} read-only at {QUI_TARGET} with create_host_path: false. host-prep.sh"
             " writes its secret there, and a missing one must stop qui, never stand in as an empty directory")
    qui_secret = os.environ.get("QUI_SESSION_SECRET", "").strip()
    for name, s in sorted(services.items()):
        for v in s.get("volumes") or [] if name != "qui" else ():
            source = os.path.normpath(v.get("source") or "") if v.get("type") == "bind" else ""
            if source and (source == QUI_FILE or QUI_FILE.startswith(source.rstrip("/") + "/")):
                fail(f"service {name} mounts qui's session secret, or a directory above it: qui alone may")
        carried = sorted(k for k, v in (s.get("environment") or {}).items() if qui_secret and str(v or "").strip() == qui_secret)
        if carried:
            fail(f"service {name} carries qui's session secret in its environment, as {', '.join(carried)}, which"
                 " inspect hands to whoever reads the API")
# qui starts any program while its allow list is empty, and only one under a
# path listed otherwise (IsPathAllowed, internal/services/externalprograms at
# v1.40.0). Its secret comes from .env.
try:
    import tomllib
    with open(qui_file, "rb") as fh:
        qtoml = tomllib.load(fh)
    allow = qtoml.get("externalProgramAllowList")
    if not (isinstance(allow, list) and allow and
            all(isinstance(a, str) and os.path.normpath(a).startswith("/dev/null/") for a in allow)):
        fail(f"{qui_file}'s externalProgramAllowList is {allow!r}, not paths under /dev/null alone: qui starts any"
             " program its External Programs settings name, by hand or from an automation, with that list empty,"
             " and any under a path listed")
    if "problemreports" in str(qtoml.get("experimentalFeatures", "")).lower():
        fail(f"{qui_file}'s experimentalFeatures names problemReports: its Report a problem would send a report, logs"
             " and all, to bin.getqui.com at a click, switched on as it starts")
    for k in ("sessionSecret", "authDisabled", "oidcEnabled", "metricsEnabled", "pprofEnabled", "dataDir"):
        if k in qtoml:
            fail(f"{qui_file} sets {k}: the stack's environment decides it, and a secret has no place in the repository")
except ImportError:
    fail(f"{qui_file} was NOT read: it needs Python 3.11's tomllib")
except (OSError, ValueError) as e:
    fail(f"{qui_file} could not be read as TOML ({e}), so qui's allow list was NOT checked")
for source, target, ro in sorted(binds("jellyfin")):
    if not (within(source, data_root) or within(data_root, source)) or \
            (source, target) == (data_root + "/media", "/data/media"):
        continue
    if not ro:
        fail(f"jellyfin mounts {named(source)} at {target} writable: the most exposed service could delete or rewrite what is there")
    if not within(source, data_root + "/media"):
        fail(f"jellyfin mounts {named(source)} at {target}: beyond DATA_ROOT/media, the most exposed service would read more than the library it serves")

# Homarr signs in through Authentik alone, reaches out for nothing itself, and
# resolves names as the system does.
henv = services.get("homarr", {}).get("environment") or {}
for k, want, why in (("AUTH_PROVIDERS", "oidc", "anything else gives Homarr a password sign-in that never meets"
                                             " Authentik"),
                     ("ENABLE_DOCKER", "false", "with no host given, Homarr reads /var/run/docker.sock"),
                     ("NO_EXTERNAL_CONNECTION", "true", "Homarr would send analytics and ask GitHub, jsDelivr and a"
                                                        " weather service on its own"),
                     ("ENABLE_DNS_CACHING", "false", "Homarr v2.17.1 then caches what DNS answers before /etc/hosts,"
                                                     " so before extra_hosts, and keeps an address five minutes at"
                                                     " least, past a recreated service's new one")):
    if "homarr" in services and henv.get(k) != want:
        fail(f"homarr's {k} is {repr(henv[k]) if k in henv else 'unset'}, not {want!r}: {why}")
# From v2.11 the image is Debian's, with neither wget nor curl, so a check
# through either reports Homarr unhealthy for good: its own asks through Node.
htest = (services.get("homarr", {}).get("healthcheck") or {}).get("test") or []
if "homarr" in services and (htest[:2] != ["CMD", "node"] or "/api/health/live" not in " ".join(map(str, htest))):
    fail(f"homarr's healthcheck is {htest}, not CMD node asking /api/health/live, as its image's own does: it"
         " has no curl, and wget only from v2.12.0")
# v2.4.0's board playground, /debug/board, framed a preview served from a
# root of its own, outside the app's session guard, while ENABLE_BOARD_DEBUG
# was on. v2.4.1 removed both (#7130), and v2.17.1 reads no such switch. It
# stays refused should a release bring it back. Homarr reads a switch as off
# for 0, no, f or false in any case, as on for 1, yes, t or true, and unset
# as its default, which was off for this one
# (packages/core/src/infrastructure/env/schemas.ts).
if "homarr" in services and str(henv.get("ENABLE_BOARD_DEBUG", "false")).lower() not in ("0", "no", "f", "false"):
    fail(f"homarr's ENABLE_BOARD_DEBUG is {henv['ENABLE_BOARD_DEBUG']!r}: leave it unset. It turned on v2.4.0's"
         " board playground, whose preview sat outside Homarr's session guard")
# Its entrypoint replaces each X with the file X_FILE names (entrypoint.sh at
# v2.17.1), around the five values above.
for k in ("AUTH_PROVIDERS_FILE", "ENABLE_DOCKER_FILE", "NO_EXTERNAL_CONNECTION_FILE", "ENABLE_DNS_CACHING_FILE",
          "ENABLE_BOARD_DEBUG_FILE"):
    if k in henv:
        fail(f"homarr sets {k}, whose file would replace {k[:-5]} as Homarr starts")

# The Dozzle agent (the logs profile) does whatever a hub holding the pair
# asks, writes included, and checks nothing itself, so it reaches Podman's
# API, which speaks Docker's, through dozzle-socket-proxy alone: no network,
# read-only with no capability, and the policy below, line for line, comments
# aside, which allows the reads the agent makes and refuses the rest. The
# socket the proxy answers on is a volume the two alone mount. The agent's
# pair comes from the files host-prep.sh writes, never from its environment,
# where every reader of container inspect would see it, and never from its
# image's own, which anyone holds: Podman refuses to create it while either
# file is missing.
agent, sproxy = services.get("dozzle-agent"), services.get("dozzle-socket-proxy")
SOCKET_DIRS = ("/", "/var", "/var/run", "/run", "/run/podman", "/var/run/podman", "/var/run/docker.sock",
               "/run/docker.sock")
for name, s in sorted(services.items()):
    for v in s.get("volumes") or []:
        source = os.path.normpath(v.get("source") or "/") if v.get("type") == "bind" else ""
        if name != "dozzle-socket-proxy" and (source in SOCKET_DIRS or "docker.sock" in source or "podman.sock" in source):
            fail(f"service {name} mounts Podman's API socket, or a directory above it: dozzle-socket-proxy alone may,"
                 " under the policy validate.sh holds: whoever reaches it can start a container as root")
    held = {"dozzle-agent", "dozzle-socket-proxy", "media-dozzle-agent", "media-dozzle-socket-proxy"}
    taken = [ref for ref in s.get("volumes_from") or []
             if (ref.split(":")[1] if ref.startswith("container:") else ref.split(":")[0]) in held]
    if taken:
        fail(f"service {name} takes the mounts of {', '.join(taken)} by volumes_from, and with them the API's socket"
             " or the agent's pair")
if (agent is None) != (sproxy is None):
    fail("dozzle-agent and dozzle-socket-proxy are not declared together: the agent reaches the API through the proxy alone")
SOCKET_POLICY = [
    "global", "uid 0", "log stdout format raw daemon warning", "maxconn 4000",
    "defaults", "mode http", "log global", "option httplog", "option dontlognull", "timeout connect 5s",
    "timeout client 10m", "timeout server 10m", "timeout http-request 10s",
    "frontend agent", "bind {socket} mode 600",
    "acl get method GET", "acl ping method HEAD GET",
    r"acl ping_path path -m reg ^(/v[0-9]+\.[0-9]+)?/_ping$",
    r"acl daemon path -m reg ^(/v[0-9]+\.[0-9]+)?/(version|info)$",
    r"acl events path -m reg ^(/v[0-9]+\.[0-9]+)?/events$",
    r"acl list path -m reg ^(/v[0-9]+\.[0-9]+)?/containers/json$",
    r"acl one path -m reg ^(/v[0-9]+\.[0-9]+)?/containers/[A-Za-z0-9][A-Za-z0-9_.-]*/(json|logs|stats)$",
    "http-request allow if ping ping_path", "http-request allow if get daemon", "http-request allow if get events",
    "http-request allow if get list", "http-request allow if get one", "http-request deny",
    "use_backend events if events", "default_backend docker",
    "backend docker", "server docker /var/run/docker.sock",
    "backend events", "timeout server 1d", "server docker /var/run/docker.sock",
]
socket_key = socket_dir = None
if sproxy is not None:
    where = "service dozzle-socket-proxy"
    if not re.fullmatch(r"ghcr\.io/tecnativa/docker-socket-proxy:v[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}",
                        sproxy.get("image", "")):
        fail(f"{where} runs {sproxy.get('image')}, not docker-socket-proxy's image, whose HAProxy the policy was read against")
    if sproxy.get("network_mode") != "none" or sproxy.get("networks") or sproxy.get("ports"):
        fail(f"{where} has a network or a port: network_mode none leaves it its socket alone")
    if sproxy.get("read_only") is not True or "ALL" not in [str(c).upper() for c in sproxy.get("cap_drop") or []] \
            or sproxy.get("cap_add") or sproxy.get("privileged"):
        fail(f"{where} is not read-only with every capability dropped")
    if sproxy.get("profiles") != ["logs"]:
        fail(f"{where} runs under {sproxy.get('profiles')}, not the logs profile alone, the agent's")
    mounts = sproxy.get("volumes") or []
    by_target = {v.get("target"): v for v in mounts}
    sock, cfg = by_target.get("/var/run/docker.sock") or {}, by_target.get("/usr/local/etc/haproxy/haproxy.cfg.template") or {}
    vols = [v for v in mounts if v.get("type") == "volume"]
    if sock.get("type") != "bind" or sock.get("source") != "/run/podman/podman.sock" or not sock.get("read_only"):
        fail(f"{where} does not mount Podman's API socket, /run/podman/podman.sock, read-only at /var/run/docker.sock")
    if cfg.get("type") != "bind" or os.path.realpath(cfg.get("source") or "") != os.path.realpath(
            "config/static/socket-proxy/dozzle-agent.cfg") or not cfg.get("read_only"):
        fail(f"{where} does not mount config/static/socket-proxy/dozzle-agent.cfg read-only as its template,"
             " so it runs upstream's, which serves every container's files and environment")
    if len(vols) != 1 or vols[0].get("read_only") or len(mounts) != 3:
        fail(f"{where} mounts {', '.join(str(v.get('target')) for v in mounts)}: the API's socket, its policy and its"
             " own socket's volume are all it needs")
    else:
        socket_key, socket_dir = vols[0]["source"], vols[0]["target"]
        sharers = sorted(n for n, s in services.items() for v in s.get("volumes") or []
                         if v.get("type") == "volume" and v.get("source") == socket_key)
        if sharers != ["dozzle-agent", "dozzle-socket-proxy"]:
            fail(f"{', '.join(sharers)} mount the agent's socket volume, which dozzle-agent and dozzle-socket-proxy"
                 " alone may: whoever mounts it reads the API")
    # Read as HAProxy reads it: split at \n alone, and a line ended at a \r as
    # at a #, so `#\r http-request deny` would be a comment to HAProxy, which
    # would then serve everything, and a rule to a check splitting lines as
    # Python does (the gateway's docs/decisions.md, The dashboard reads
    # containers through a socket proxy of its own).
    try:
        raw = open("config/static/socket-proxy/dozzle-agent.cfg", "rb").read().split(b"\n")
    except OSError as exc:
        raw = []
        fail(f"config/static/socket-proxy/dozzle-agent.cfg cannot be read: {exc}")
    stray = [n for n, l in enumerate(raw, 1) if re.search(rb"[^\t -~]", l)]
    if stray:
        fail("config/static/socket-proxy/dozzle-agent.cfg holds a byte other than printable ASCII, a tab or a newline"
             f" on line {', '.join(map(str, stray[:5]))}, which HAProxy may read otherwise than this check")
    lines = [l.strip() for l in (r.decode("ascii", "replace") for r in raw) if l.strip() and not l.strip().startswith("#")]
    want = [l.replace("{socket}", (socket_dir or "/socket").rstrip("/") + "/docker.sock") for l in SOCKET_POLICY]
    if raw and lines != want:
        n = next((i for i, (a, b) in enumerate(zip(lines, want)) if a != b), min(len(lines), len(want)))
        fail("config/static/socket-proxy/dozzle-agent.cfg is not the policy validate.sh holds: line %d of its"
             " directives is %r, not %r" % (n + 1, lines[n] if n < len(lines) else "missing", want[n] if n < len(want) else "nothing"))
if agent is not None:
    where, aenv = "service dozzle-agent", agent.get("environment") or {}
    if not re.fullmatch(r"docker\.io/amir20/dozzle:v[0-9]+\.[0-9]+\.[0-9]+@sha256:[0-9a-f]{64}", agent.get("image", "")):
        fail(f"{where} runs {agent.get('image')}, not Dozzle's image at an exact release, pinned by its digest")
    if agent.get("command") != ["agent"]:
        fail(f"{where} runs {agent.get('command')}, not Dozzle's agent alone")
    if agent.get("profiles") != ["logs"]:
        fail(f"{where} runs under {agent.get('profiles')}, not the logs profile alone")
    if agent.get("read_only") is not True or "ALL" not in [str(c).upper() for c in agent.get("cap_drop") or []] \
            or agent.get("cap_add") or agent.get("privileged") or agent.get("user") not in (None, "", "0", "0:0", "root"):
        fail(f"{where} is not root in its image, read-only with every capability dropped: root for the API's socket and"
             " the pair's files, nothing more")
    # Set to false, the agent itself refuses actions and the shell from any
    # hub. Unset, it does what the hub asks (internal/cli/agent_command.go at
    # v11.6.6).
    want_env = {"DOZZLE_NO_ANALYTICS": "true", "DOZZLE_CERT": "/run/dozzle-pair/cert.pem",
                "DOZZLE_KEY": "/run/dozzle-pair/key.pem", "DOZZLE_ENABLE_ACTIONS": "false",
                "DOZZLE_ENABLE_SHELL": "false"}
    amounts = agent.get("volumes") or []
    asock = [v for v in amounts if v.get("type") == "volume" and v.get("source") == socket_key]
    if socket_key and (len(asock) != 1 or not asock[0].get("read_only")):
        fail(f"{where} does not mount the proxy's socket volume read-only")
    elif asock:
        want_env["DOCKER_HOST"] = "unix://%s/docker.sock" % asock[0]["target"].rstrip("/")
    for k, v in want_env.items():
        if str(aenv.get(k)) != v:
            fail(f"{where}'s {k} is {aenv.get(k)!r}, not {v!r}")
    for k in ("DOZZLE_CERT_PEM", "DOZZLE_KEY_PEM", "DOZZLE_CERT_PEM_FILE", "DOZZLE_KEY_PEM_FILE"):
        if k in aenv:
            fail(f"{where} sets {k}: the pair goes in as root's files, never through the environment, which every"
                 " reader of container inspect sees")
    for half in ("cert", "key"):
        b = [v for v in amounts if v.get("target") == f"/run/dozzle-pair/{half}.pem"]
        if len(b) != 1 or b[0].get("type") != "bind" or b[0].get("source") != f"/etc/selfhost-media/dozzle-pair/{half}.pem" \
                or not b[0].get("read_only") or (b[0].get("bind") or {}).get("create_host_path") is not False:
            fail(f"{where} does not bind /etc/selfhost-media/dozzle-pair/{half}.pem read-only at /run/dozzle-pair/{half}.pem"
                 " with create_host_path false: without the file Dozzle presents the pair built into its image")
    if len(amounts) != 3:
        fail(f"{where} mounts {', '.join(str(v.get('target')) for v in amounts)}: the proxy's socket and the pair are all it needs")
    ports = agent.get("ports") or []
    if [(str(p.get("published")), str(p.get("target")), p.get("protocol") or "tcp") for p in ports] != [("7007", "7007", "tcp")]:
        fail(f"{where} publishes {ports}, not 7007/tcp alone, the port the gateway's DOZZLE_REMOTE_AGENTS names")
    nets = sorted(model["networks"][n].get("name") for n in agent.get("networks") or {})
    if nets != ["media_ingress"]:
        fail(f"{where} is on {', '.join(nets) or 'no network'}, not media_ingress alone, from which it answers the Pi"
             " and starts nothing")
    if str((agent.get("labels") or {}).get("selfhost.dozzle-pair", "")) != os.environ.get("DOZZLE_AGENT_CERT", ""):
        fail(f"{where}'s selfhost.dozzle-pair label is not DOZZLE_AGENT_CERT: it is what recreates the agent on a new pair")
    test = (agent.get("healthcheck") or {}).get("test") or []
    if test != ["CMD", "/dozzle", "healthcheck"]:
        fail(f"{where}'s healthcheck is {test}, not /dozzle healthcheck, its RPC to itself over the pair")

print("\n".join(out))
INVARIANTS
}
if [[ -s "${work}/real.json" || -s "${work}/all.json" ]]; then
  [[ -s "${work}/nft.json" ]] ||
    note "the addresses the firewall names were NOT compared with the fixed ones: nft could not load it in a scratch namespace"
  real="it did not resolve, so nothing in it was checked"
  intel="${real}"
  if [[ -s "${work}/real.json" ]]; then
    real="$(invariants "${work}/real.json")" || real="${real:-the check stopped on the error above, so nothing in it was checked}"
  fi
  if [[ -s "${work}/all.json" ]]; then
    intel="$(invariants "${work}/all.json")" || intel="${intel:-the check stopped on the error above, so nothing in it was checked}"
  fi
  if [[ -z "${real}${intel}" ]]; then
    pass "invariants hold: networks, namespace, publishing, images, authentication, tunnel, layout"
  elif [[ "${real}" == "${intel}" ]]; then
    bad "invariants broken:"
    printf '%s\n' "${real}" | sed 's/^/      /'
  else
    [[ -z "${real}" ]] || { bad "invariants broken with COMPOSE_FILE:"; printf '%s\n' "${real}" | sed 's/^/      /'; }
    [[ -z "${intel}" ]] || { bad "invariants broken with compose.gpu-intel.yaml:"; printf '%s\n' "${intel}" | sed 's/^/      /'; }
  fi
else
  bad "the resolved model is empty: the invariants were NOT checked"
fi

# --- the NVIDIA file ------------------------------------------------------------
# jellyfin-transcode.sh proves the card through what this grants Jellyfin:
# video for NVDEC and NVENC, compute for the CUDA filters, utility for
# nvidia-smi, and a device request, which tools/quadlet.py renders as the
# toolkit's device nvidia.com/gpu=all, from the spec its nvidia-cdi-refresh
# writes. That spec's hooks write into the root of each container given the
# card, after Debian 13's crun has made a read-only root read-only, so such a
# service starts only with a tmpfs at each folder they write in. Root alone
# may write in each, and the one with the card's nodes must admit devices
# (docs/decisions.md, Ollama's read-only root with the card).
# ../tests/media-vm.sh runs the hooks.
if [[ -s "${work}/nvidia.json" ]]; then
  nvidia="$(python3 - "${work}/nvidia.json" <<'NVIDIA'
import json, sys
s = json.load(open(sys.argv[1]))["services"]["jellyfin"]
caps = set(((s.get("environment") or {}).get("NVIDIA_DRIVER_CAPABILITIES") or "").split(","))
lack = [] if "all" in caps else sorted({"compute", "video", "utility"} - caps)
devices = (((s.get("deploy") or {}).get("resources") or {}).get("reservations") or {}).get("devices") or []
out = ["NVIDIA_DRIVER_CAPABILITIES lacks " + ", ".join(lack)] if lack else []
if not any(d.get("driver") == "nvidia" and "gpu" in (d.get("capabilities") or []) for d in devices):
    out.append("no device request for an nvidia gpu")
print("; ".join(out))
NVIDIA
)" || nvidia="${nvidia:-the check stopped on the error above, so nothing in it was checked}"
  if [[ -z "${nvidia}" ]]; then
    pass "compose.gpu-nvidia.yaml gives Jellyfin the card, with the video, compute and utility capabilities"
  else
    bad "compose.gpu-nvidia.yaml, for jellyfin: ${nvidia}"
  fi
  hooks="$(python3 - "${work}/nvidia.json" <<'HOOKS'
import json, sys
NODES = "/dev/dri"
WRITTEN = ("/usr/lib/x86_64-linux-gnu/nvidia/current", "/etc", "/run", NODES)
for name, s in json.load(open(sys.argv[1]))["services"].items():
    devices = (((s.get("deploy") or {}).get("resources") or {}).get("reservations") or {}).get("devices")
    if not devices or not s.get("read_only"):
        continue
    tmpfs = {path: opts.split(",") for path, _, opts in (t.partition(":") for t in s.get("tmpfs") or [])}
    for path in WRITTEN:
        if path not in tmpfs:
            print(f"{name} has the card and a read-only root with no tmpfs at {path}, so it cannot start")
        elif "mode=0755" not in tmpfs[path]:
            print(f"{name}'s tmpfs at {path} is not mode=0755, so its own account can write there")
    if "dev" not in tmpfs.get(NODES, ["dev"]):
        print(f"{name}'s tmpfs at {NODES} lacks dev, so nothing can open the card's nodes there")
HOOKS
)" || hooks="${hooks:-the check stopped on the error above, so nothing in it was checked}"
  if [[ -z "${hooks}" ]]; then
    pass "every read-only root given the card has a tmpfs wherever NVIDIA's hooks write"
  else
    bad "compose.gpu-nvidia.yaml, where NVIDIA's hooks write:"; printf '%s\n' "${hooks}" | sed 's/^/      /'
  fi
else
  bad "compose.gpu-nvidia.yaml did not resolve: access to the card was NOT checked"
fi

# --- Jellyfin's plugins ---------------------------------------------------------
# Each Intro Skipper build targets one Jellyfin release line. Jellyfin refuses
# a build for a newer release, and one for an older line may load and then
# fail, so moving the Jellyfin tag alone would leave the plugin unloaded.
# Jellyfin compares the target with its own version in all four components,
# 12.2.0.0 for the 12.2 image (PluginManager.cs L755 at v12.2). A line is
# major.minor for 10.x and the major alone from 12, whose builds target x.0.
abi="$(python3 - <<'ABI'
import re
script = open("scripts/jellyfin-plugins.sh").read()
pin = re.search(r"(?m)^INTRO_SKIPPER_ABI=(\d+)\.(\d+)\.(\d+)\.(\d+)$", script)
tag = re.search(r"linuxserver/jellyfin:(?:version-)?(\d+)\.(\d+)(?:\.(\d+))?(?![\d.])", open("stacks/library.yaml").read())
if not pin or not tag:
    print("INTRO_SKIPPER_ABI in scripts/jellyfin-plugins.sh, or Jellyfin's tag in stacks/library.yaml, could not be read")
else:
    line = lambda v: v[:1] if v[0] >= 12 else v[:2]
    want = tuple(map(int, pin.groups()))
    have = (tuple(int(x or 0) for x in tag.groups()) + (0,))[:4]
    if line(want) != line(have) or want > have:
        print("Intro Skipper's pinned build targets Jellyfin %s, and the image is %s: move INTRO_SKIPPER_VERSION,"
              " INTRO_SKIPPER_SHA256, INTRO_SKIPPER_ASSEMBLIES and INTRO_SKIPPER_ABI with the Jellyfin pin"
              % (".".join(map(str, want)), ".".join(x for x in tag.groups() if x)))
ABI
)" || abi="${abi:-the Intro Skipper check stopped on the error above, so its pin was NOT compared with the Jellyfin image}"
if [[ -z "${abi}" ]]; then
  pass "Intro Skipper's pinned build is one the pinned Jellyfin loads"
else
  bad "${abi}"
fi

# --- Homarr's declaration ---------------------------------------------------
# Read whatever the profiles, so a broken declaration is found before the
# profile that converges it is switched on.
homarr_rc=0
"${ROOT}/scripts/homarr.sh" --expected > "${work}/homarr.json" 2>&1 || homarr_rc=$?
case "${homarr_rc}" in
  0) pass "config/static/homarr/dashboard.yaml declares Homarr's groups, apps, integrations and boards, none public and nothing for everyone"
     # The header image's checks are --expected's. This says what passed.
     header="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
h = d.get("header")
if h:
    n = lambda s: len(s.encode("utf-16-le")) // 2
    css = n((d["settings"]["branding"]["customTheme"] or {}).get("customCss") or "") + n(h["rule"].replace("<id>", "x" * 32))
    kind = {"image/png": "a PNG", "image/jpeg": "a JPEG", "image/webp": "a WebP", "image/gif": "a GIF",
            "image/svg+xml": "an SVG"}[h["type"]]
    print("config/static/homarr/%s, the header image, is %s of %s bytes, as Homarr takes, and with the rule naming it"
          " the custom CSS is at most %s of the 16,384 characters Homarr keeps"
          % (h["file"], kind, format(h["bytes"], ","), format(css, ",")))' "${work}/homarr.json" 2>/dev/null)" || true
     [[ -z "${header}" ]] || pass "${header}"
     python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print("\n".join((d.get("notes") or []) + (d.get("waiting") or [])))' \
       "${work}/homarr.json" 2>/dev/null |
       while IFS= read -r line; do
         [[ -z "${line}" ]] || ! profile_on homarr || note "${line}"
       done ;;
  2) if profile_on homarr; then
       bad "config/static/homarr/dashboard.yaml was NOT read: $(head -n1 "${work}/homarr.json")"
     else
       note "config/static/homarr/dashboard.yaml was NOT checked: $(head -n1 "${work}/homarr.json")"
     fi ;;
  *) bad "config/static/homarr/dashboard.yaml does not declare a Homarr that homarr.sh can converge:"
     sed -e '/^$/d' -e 's/^FAIL  //' -e 's/^/      /' "${work}/homarr.json" ;;
esac

# --- the download side's wiring ---------------------------------------------
# Its checks are downloads.sh's, asking no app, so a declaration that could
# not converge fails here before the downloads step would refuse it.
downloads_rc=0
"${ROOT}/scripts/downloads.sh" --expected > "${work}/downloads.txt" 2>&1 || downloads_rc=$?
if [[ ${downloads_rc} -eq 0 ]]; then
  pass "$(tail -n1 "${work}/downloads.txt")"
else
  bad "config/static/downloads/downloads.yaml does not declare a download side downloads.sh can converge:"
  sed -e '/^$/d' -e 's/^FAIL  config\/static\/downloads\/downloads.yaml: //' -e 's/^/      /' "${work}/downloads.txt"
fi

# --- scripts ----------------------------------------------------------------
for f in scripts/*.sh config/static/*/*.sh; do
  if [[ "$(head -n 1 "${f}")" == '#!/bin/sh' ]]; then
    sh -n "${f}" || bad "${f} does not parse as POSIX sh"
  else
    bash -n "${f}" || bad "${f} does not parse"
  fi
done
if command -v shellcheck >/dev/null; then
  # One process a script, as many at once as there are processors: run as one,
  # ShellCheck was this check's slowest part, and so takes half the time or less.
  if sc="$(printf '%s\0' scripts/*.sh config/static/*/*.sh |
             xargs -0 -P "$(nproc)" -n 1 shellcheck -x -S warning 2>&1)"; then
    pass "shellcheck finds nothing at warning level"
  else
    bad "shellcheck:"; printf '%s\n' "${sc}" | sed 's/^/      /'
  fi
else
  note "shellcheck is not installed: the scripts were only parsed"
fi
# Every timer schedule.sh writes names TZ's zone, and systemd refuses one
# whose zone it cannot read, so systemd's own parser judges TZ.
if [[ -n "${TZ:-}" ]]; then
  if ! command -v systemd-analyze >/dev/null; then
    note "TZ NOT checked as a zone: systemd-analyze is not installed here"
  elif systemd-analyze calendar "daily ${TZ}" >/dev/null 2>&1; then
    pass "TZ=${TZ} is a zone systemd reads, which every timer here names"
  else
    bad "TZ=${TZ} is not a zone systemd reads, and every timer schedule.sh writes names it: pick one from timedatectl list-timezones"
  fi
fi
# A script nobody runs is worse than none: each is a setup.sh step, a unit
# schedule.sh installs, or a tool listed here as run by hand.
outside=(lib.sh render.sh validate.sh check-tags.sh restore.sh proxmox-firewall.sh)
for f in scripts/*.sh; do
  base="$(basename "${f}")"
  # Matched in the shell, not by printf into grep -q: printf writes a line at
  # a time, and grep leaving at its first match can cost printf a SIGPIPE,
  # which under pipefail reads as no match and failed a sound tree now and
  # then.
  [[ " ${outside[*]} " == *" ${base} "* ]] && continue
  grep -q "${base}" scripts/setup.sh scripts/schedule.sh || bad "${base} is neither a setup.sh step, a scheduled unit nor listed as run by hand"
done

if [[ ${fail} -eq 0 ]]; then
  echo "All checks passed."
else
  echo "Validation failed."
fi
exit "${fail}"
