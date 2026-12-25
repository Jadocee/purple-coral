#!/usr/bin/env bash
# Pre-flight checks. Run before every change, not just the first. setup.sh
# runs it before it touches the host.
#
# Every check here enforces something AGENTS.md records, and each one can
# fail: a check that could not run says so and never counts as a pass. Do not
# disable a check to make a change pass. Change the check, and say why in
# AGENTS.md.
#
# Ported from media/scripts/validate.sh, keeping each check that
# guards the same guarantee here. Its VPN, namespace, GPU, library-layout and
# per-app checks have no counterpart and are gone. What this stack adds is
# checked where media checks its own: the secrets' forms, SearXNG's,
# PrivateBin's and ConvertX's files in config/static, no container reaching
# another, who may reach the internet, and each service's mounts and health
# check.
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

# What a Python check printed, each line to its kind. A line of no kind, or
# nothing at all, is a check that did not finish, and fails. The media VM's
# validate.sh reads a values check that crashed as one blank note.
report() {
  local what="$1" output="$2" line
  [[ -n "${output}" ]] || { bad "${what} printed nothing, so it was NOT checked"; return; }
  while IFS= read -r line; do
    case "${line}" in
      "OK "*) pass "${line#OK }" ;;
      "FAIL "*) bad "${line#FAIL }" ;;
      "NOTE "*) note "${line#NOTE }" ;;
      ?*) bad "${what}: ${line}" ;;
    esac
  done <<<"${output}"
}
stopped="the check stopped on the error above, so nothing after it was checked"
nl=$'\n'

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
envsyntax="$(python3 -I - .env <<'ENVPY'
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
)" || envsyntax=STOPPED
if [[ "${envsyntax}" == CLEAN ]]; then
  pass ".env is plain KEY=value throughout, so the stacks and the scripts read the same values"
elif [[ "${envsyntax}" == STOPPED ]]; then
  bad "the check of .env's lines stopped on the error above, so they were NOT checked"
else
  bad ".env has lines the stacks and the scripts read differently: write each as KEY=value, unquoted:"
  printf '%s\n' "${envsyntax}" | sed 's/^/      /'
fi

# --- the values themselves ------------------------------------------------------
fw_values="$(firewall_values)" ||
  fw_values="firewall_values in scripts/lib.sh did not run: LAN_IF, PI_LAN_IP, ADMIN_SUBNET and DNS_SERVERS were NOT checked"
have_age=no; command -v age >/dev/null && have_age=yes
have_rclone=no; command -v rclone >/dev/null && have_rclone=yes
values="$(FIREWALL_VALUES="${fw_values}" KNOWN_PROFILES="${KNOWN_PROFILES}" \
          APPS_CONTAINER_RANGE="${APPS_CONTAINER_RANGE}" HAVE_AGE="${have_age}" HAVE_RCLONE="${have_rclone}" \
          STACK_TOOLS="${STACK_TOOLS}" python3 -I -B - .env .env.example <<'VALUES'
import base64, hashlib, hmac, ipaddress, os, re, sys

env = {}
for raw in open(sys.argv[1]):
    m = re.match(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)$", raw.rstrip("\n"))
    if m:
        env[m.group(1)] = m.group(2)
# The four values the firewall is rendered from are judged by lib.sh's
# firewall_values, which firewall.sh and proxmox-firewall.sh run too. Below
# they are only related to the rest.
out = ["FAIL " + line for line in os.environ["FIREWALL_VALUES"].splitlines()]
def fail(msg): out.append("FAIL " + msg)
def note(msg): out.append("NOTE " + msg)

required = """TZ DOMAIN LAN_IF VM_APPS_HOST PI_LAN_IP ADMIN_SUBNET DNS_SERVERS
CONFIG_ROOT PUID PGID UMASK COMPOSE_FILE SEARXNG_SECRET CONVERTX_JWT_SECRET
CHANGEDETECTION_SALTED_PASS BACKUP_DEST BACKUP_KEEP""".split()
missing = [k for k in required if not env.get(k)]
if missing:
    fail("missing or empty in .env: " + ", ".join(missing) +
         (". The env step makes each secret and the hash: ./scripts/setup.sh --from env"
          if any(k.endswith(("SECRET", "SALTED_PASS")) for k in missing) else ""))

for k, v in env.items():
    if "example.com" in v:
        fail(f"{k} still holds the example's placeholder")

# Wikimedia's policy asks every client for a way to reach its operator, and
# SearXNG loads its Wikipedia engine only with one (setup() in
# searx/engines/wikipedia.py at 2026.12.23-bb5d8579f), which the smoke test
# searches through. It strips a mailto: before sending it.
contact = env.get("SEARXNG_CONTACT_URL", "")
if not contact:
    fail("SEARXNG_CONTACT_URL is empty: SearXNG loads its Wikipedia engine only with a contact for Wikimedia:"
         " mailto:<address> or an https:// address (.env.example)")
elif not re.fullmatch(r"mailto:[^@\s]+@[^@\s]+\.[^@\s]+|https://[^\s]+", contact):
    fail(f"SEARXNG_CONTACT_URL is {contact!r}, neither mailto:<address> nor an https:// address. Wikimedia"
         " reads it as the way to reach whoever runs this instance")

# SearXNG and changedetection.io write it into the links they hand out,
# https://search.<DOMAIN>/ and https://watch.<DOMAIN>/, and the gateway routes
# those names: a scheme, a path or a port in it breaks every one.
label = r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
if env.get("DOMAIN") and not re.fullmatch(rf"(?:{label}\.)+{label}", env["DOMAIN"]):
    fail(f"DOMAIN={env['DOMAIN']!r} is not a bare domain name such as the gateway's, with no scheme, path or port")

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

container_range = ipaddress.ip_network(os.environ["APPS_CONTAINER_RANGE"])
vm = ip("VM_APPS_HOST")
pi = parsed(ipaddress.IPv4Address, env.get("PI_LAN_IP", ""))
admin = parsed(lambda v: ipaddress.IPv4Network(v, strict=True), env.get("ADMIN_SUBNET", ""))
resolvers = [r for r in (parsed(ipaddress.IPv4Address, s.strip()) for s in env.get("DNS_SERVERS", "").split(",")) if r]
if vm and vm.version != 4:
    fail(f"VM_APPS_HOST {vm} is not an IPv4 address. The firewall and Proxmox's file name IPv4 alone")
    vm = None
if vm and pi and vm == pi:
    fail("VM_APPS_HOST and PI_LAN_IP are the same address")
if vm and vm in container_range:
    fail(f"VM_APPS_HOST {vm} is inside {container_range}, the stack's container networks")
if vm and not vm.is_private:
    fail(f"VM_APPS_HOST {vm} is not a private address")
elif vm and (vm.is_unspecified or vm.is_loopback or vm.is_link_local or vm.is_reserved):
    fail(f"VM_APPS_HOST {vm} is not a LAN host's address: it is unspecified, loopback, link-local or reserved")
# The gateway refuses the same overlap from its side: the Pi masquerades to
# PI_LAN_IP, and chain-admin must not admit the host it protects.
if admin and vm and vm in admin:
    fail(f"ADMIN_SUBNET {admin} contains VM_APPS_HOST: the gateway's validate.sh rejects that too")
# host-prep.sh hands DNS_SERVERS to the account's Podman as every container's
# resolver. This host runs none, and its firewall answers no container.
if vm and vm in resolvers:
    fail(f"DNS_SERVERS names VM_APPS_HOST {vm}, which runs no resolver and answers no container: every name the"
         " containers look up would fail")

for k in ("PUID", "PGID"):
    if not re.fullmatch(r"[1-9][0-9]{2,5}", env.get(k, "")):
        fail(f"{k} must be a numeric ID of 100 or more, not root's")
if env.get("UMASK") not in ("002", "022", "027", "007"):
    fail(f"UMASK={env.get('UMASK')!r}: use 002, so the stack's group can write what any member writes")
for k in ("CONFIG_ROOT", "BACKUP_DEST"):
    v = env.get(k, "")
    if v and (not v.startswith("/") or v.rstrip("/") in ("", "/srv", "/mnt", "/home", "/var")):
        fail(f"{k}={v!r} must be an absolute directory of its own")
def within(path, root):
    path, root = os.path.normpath(path), os.path.normpath(root)
    return path == root or path.startswith(root + "/")
config, dest = (env.get(k, "") for k in ("CONFIG_ROOT", "BACKUP_DEST"))
if dest and config and within(dest, config):
    fail(f"BACKUP_DEST={dest!r} is inside CONFIG_ROOT, which backup.sh archives whole, each archive would hold every earlier one")
# backup.sh's prune, the drill's choice and the sweep of a killed run's files
# each list it with find, which does not follow a link it starts from.
if dest and os.path.islink(dest.rstrip("/")):
    fail(f"BACKUP_DEST={dest!r} is a link: the prune, the drill and the sweep would find nothing in it. "
         "Name the directory it points to")
if not re.fullmatch(r"[1-9][0-9]*", env.get("BACKUP_KEEP", "")):
    fail("BACKUP_KEEP must be a positive number of archives")

# --- secrets --------------------------------------------------------------------
# setup.sh generates both as 64 lowercase hex characters, openssl rand -hex 32,
# and neither is bound to anything stored, so one in another form was pasted
# by hand and costs nothing to make again.
secrets = ("SEARXNG_SECRET", "CONVERTX_JWT_SECRET")
for k in secrets:
    if env.get(k) and not re.fullmatch(r"[0-9a-f]{64}", env[k]):
        fail(f"{k} is not 64 lowercase hex characters, the form setup.sh generates: empty it, and"
             " ./scripts/setup.sh --from env makes a new one")
if all(env.get(k) for k in secrets) and env["SEARXNG_SECRET"] == env["CONVERTX_JWT_SECRET"]:
    fail("SEARXNG_SECRET and CONVERTX_JWT_SECRET are the same: a key read out of SearXNG would sign ConvertX's sign-in cookies")

# --- passwords ------------------------------------------------------------------
# changedetection.io's, as SALTED_PASS hands it over: a 32-byte salt and the
# 32-byte key pbkdf2_hmac makes from the password with it, in base64
# (setup.sh's env step). One that does not match CHANGEDETECTION_PASSWORD
# would have the household sign in with another password than .env's.
held = env.get("CHANGEDETECTION_SALTED_PASS", "")
if held:
    try:
        raw = base64.b64decode(held, validate=True)
    except ValueError:
        raw = b""
    if len(raw) != 64:
        fail("CHANGEDETECTION_SALTED_PASS is not the hash changedetection.io's sign-in reads, a 32-byte salt and a"
             " 32-byte key in base64: empty it, and ./scripts/setup.sh --from env makes it from CHANGEDETECTION_PASSWORD")
    elif env.get("CHANGEDETECTION_PASSWORD") and not hmac.compare_digest(
            raw[32:], hashlib.pbkdf2_hmac("sha256", env["CHANGEDETECTION_PASSWORD"].encode(), raw[:32], 100000)):
        fail("CHANGEDETECTION_SALTED_PASS does not match CHANGEDETECTION_PASSWORD, so changedetection.io would take"
             " another password than .env's: ./scripts/setup.sh --from env makes it again from the password")

# --- backups off the VM ---------------------------------------------------------
# Both optional here (docs/decisions.md). Half of the pair is the dangerous
# state: schedule.sh installs no push without both, so the operator would believe
# there is a copy off the VM and there is none. The remote's value is never
# repeated: an inline connection string carries its key.
sys.path.insert(0, os.environ["STACK_TOOLS"])
from age_recipient import reason as age_reason
recipient, remote = env.get("BACKUP_AGE_RECIPIENT", ""), env.get("BACKUP_OFFBOX_REMOTE", "")
# A post-quantum recipient, checked to its checksum, since a mistyped one
# fails every night's backup until someone reads the alert
# (../tools/age_recipient.py).
if recipient and age_reason(recipient):
    fail("BACKUP_AGE_RECIPIENT " + age_reason(recipient))
elif recipient and os.environ["HAVE_AGE"] != "yes":
    note("BACKUP_AGE_RECIPIENT is set, and age is not in /usr/local/bin: backup.sh refuses to run without it: make packages")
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
    elif recipient and os.environ["HAVE_RCLONE"] != "yes":
        note("BACKUP_OFFBOX_REMOTE is set, and rclone is not installed here: backup-push.sh cannot push: sudo apt install rclone")
else:
    note("BACKUP_OFFBOX_REMOTE is empty: every archive stays on this host, where it undoes a mistake made in an"
         " app and not the loss of the host (docs/01-proxmox.md, section 4)")

# alert.sh hands it to curl inside a double-quoted line of curl's own
# configuration, where a quote or a backslash would end or escape it. Never
# repeated: an ntfy topic is the credential.
alert = env.get("ALERT_URL", "")
if alert and not re.fullmatch(r"https?://[^\s\"\\]+", alert):
    fail("ALERT_URL is not an http or https URL free of quotes, backslashes and whitespace, which alert.sh needs")
elif alert.startswith("http://"):
    note("ALERT_URL is plain http: its topic, which is the credential, crosses the internet readable on the way")

# --- profiles -------------------------------------------------------------------
known = set(os.environ["KNOWN_PROFILES"].split())
enabled = {p.strip() for p in env.get("COMPOSE_PROFILES", "").split(",")} - {""}
for p in sorted(enabled - known):
    fail(f"COMPOSE_PROFILES names {p!r}, which no service carries: a typo starts nothing and says nothing")

# ConvertX's first account, which convertx-account.sh makes from these the
# moment ConvertX serves. Its sign-in page takes only an address a browser
# accepts as one (the HTML standard's valid email address).
if "convert" in enabled:
    lacking = [k for k in ("CONVERTX_EMAIL", "CONVERTX_PASSWORD") if not env.get(k)]
    if lacking:
        fail("the profile convert needs " + " and ".join(lacking) + ": convertx-account.sh makes ConvertX's account"
             " from CONVERTX_EMAIL and CONVERTX_PASSWORD, and ./scripts/setup.sh --from env sets both")
email = env.get("CONVERTX_EMAIL", "")
if email and not re.fullmatch(r"[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
                              r"(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*", email):
    fail("CONVERTX_EMAIL is not an address a browser takes as one, and ConvertX's sign-in page would refuse it")

files = env.get("COMPOSE_FILE", "").split(":")
if not files or files[0] != "compose.yaml":
    fail("COMPOSE_FILE must start with compose.yaml")
for f in files:
    if f and not os.path.isfile(f):
        fail(f"COMPOSE_FILE names {f}, which does not exist")

# A key .env.example lacks is read by nothing. A typo in an optional one,
# BACKUP_OFFBOX_REMOTE say, turns its feature off without a word.
try:
    shipped = {m.group(1) for m in (re.match(r"([A-Za-z_][A-Za-z0-9_]*)=", raw) for raw in open(sys.argv[2])) if m}
except OSError as e:
    note(f".env.example could not be read ({e.strerror}), so .env's keys were NOT compared with it")
else:
    for k in sorted(set(env) - shipped):
        note(f"{k} is in .env and not in .env.example, so nothing reads it: a typo, or a setting since retired")

ok = [] if any(o.startswith("FAIL ") for o in out) else ["OK addresses, roots, secrets, backups and profiles are consistent"]
print("\n".join(ok + out))
VALUES
)" || values+="${nl}FAIL the values check stopped on the error above, so nothing after it was checked"
report "the values check" "${values}"

# --- rendering --------------------------------------------------------------
# Every tree renders with the real values, and once more with every profile
# on, so a template error on a path that is off today cannot wait until the
# day it is switched on. A value only a profile that is off needs is rightly
# empty, so in the second render each empty variable the templates name is a
# stand-in. The first has failed any that a profile that is on needs. It runs
# under set -e, as firewall.sh renders: bash ignores that inside an `if`, and
# a render that stops the firewall step would pass here.
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
trees=()
for d in config/templates/*/; do
  [[ -d "${d}" ]] && trees+=("$(basename "${d}")")
done
render_out="$(set -e; render_trees "${ROOT}" "${work}/real" "${trees[@]}" 2>&1)"
if (($? == 0)); then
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
  render_trees "${ROOT}" "${work}/all" "${trees[@]}"
}
if render_all="$(render_all_profiles 2>&1)"; then
  pass "every template renders with every profile on"
else
  bad "a template fails with every profile on:"
  printf '%s\n' "${render_all}" | grep ERROR | sed 's/^/      /'
fi

# A template may only use what render.sh substitutes. The media VM's also
# holds container-side templates to what its config-render service is
# given. Nothing here renders inside a container.
drift="$(python3 -I - <<'DRIFT'
import re, glob
vars_ = set(re.search(r"VARS='([^']*)'", open("scripts/render.sh").read()).group(1).split())
out = []
for tmpl in sorted(glob.glob("config/templates/**/*.tmpl", recursive=True)):
    used = set(re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", open(tmpl).read()))
    for v in sorted(used - vars_):
        out.append(f"{tmpl} uses ${{{v}}}, which is not in VARS in scripts/render.sh")
print("\n".join(out))
DRIFT
)" || drift=STOPPED
if [[ -z "${drift}" ]]; then
  pass "every template variable is in render.sh's VARS"
elif [[ "${drift}" == STOPPED ]]; then
  bad "the check of the templates' variables stopped on the error above, so they were NOT checked"
else
  bad "template variables have drifted:"; printf '%s\n' "${drift}" | sed 's/^/      /'
fi

# --- the configurations in git ----------------------------------------------
# config/static is mounted into the containers as git checked it out, a file
# each, and read there by accounts other than the one that checked it out:
# SearXNG's 977 and the stack's PUID, which also executes ConvertX's soffice.
# SearXNG reads its file with PyYAML, which keeps the last of a key given
# twice, so a second server: block would quietly replace the first. The
# loader below refuses one. yq, where PyYAML is missing, does not.
settings_json="${work}/settings.json"
: > "${settings_json}"
if python3 -I -c 'import yaml' 2>/dev/null; then
  yaml_with=pyyaml
elif command -v yq >/dev/null; then
  yaml_with=yq
  # Go's yq wants -o=json for JSON. The Python one writes JSON already, and
  # passes the flag to jq, which refuses it.
  { yq -o=json '.' config/static/searxng/settings.yml 2>/dev/null ||
    yq '.' config/static/searxng/settings.yml; } > "${settings_json}" 2>/dev/null || : > "${settings_json}"
else
  yaml_with=none
fi
static="$(YAML_WITH="${yaml_with}" python3 -I - "${settings_json}" <<'STATIC'
import configparser, json, os, re, stat, sys
out = []
def fail(msg): out.append("FAIL " + msg)
def note(msg): out.append("NOTE " + msg)
SETTINGS, CONF = "config/static/searxng/settings.yml", "config/static/privatebin/conf.php"
SOFFICE = "config/static/convertx/soffice"

def readable(path, who, fix="644"):
    try:
        mode = os.stat(path).st_mode
    except OSError as e:
        fail(f"{path} cannot be read here ({e.strerror}), so it was NOT checked")
        return False
    if not stat.S_ISREG(mode):
        fail(f"{path} is not a file")
        return False
    if not mode & stat.S_IROTH:
        fail(f"{path} is mode {stat.S_IMODE(mode):04o}, unreadable by other accounts. {who}: chmod {fix} {path}")
    return True

# SearXNG: the settings the stacks and the gateway rely on, and no secret.
if readable(SETTINGS, "SearXNG reads it as 977, and stops at start"):
    settings, with_ = None, os.environ["YAML_WITH"]
    if with_ == "pyyaml":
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
        try:
            with open(SETTINGS, encoding="utf-8") as stream:
                settings = yaml.load(stream, Loader=UniqueKeys)
        except (UnicodeDecodeError, yaml.YAMLError) as e:
            fail(f"{SETTINGS} is not valid YAML: " + " ".join(str(e).split()))
    elif with_ == "yq":
        note(f"PyYAML is not installed here: yq read {SETTINGS}, and did NOT look for a key given twice, of which"
             " SearXNG keeps the last: sudo apt install python3-yaml")
        try:
            settings = json.load(open(sys.argv[1]))
        except ValueError:
            fail(f"{SETTINGS} is not valid YAML: yq could not read it")
    else:
        note(f"neither PyYAML nor yq is installed here: {SETTINGS} was NOT parsed, nor its settings checked:"
             " sudo apt install python3-yaml")
    def keys(node, path=""):
        if isinstance(node, dict):
            for k, v in node.items():
                here = f"{path}.{k}" if path else str(k)
                yield str(k), here
                yield from keys(v, here)
        elif isinstance(node, list):
            for v in node:
                yield from keys(v, path)
    if settings is not None and not isinstance(settings, dict):
        fail(f"{SETTINGS} is not a mapping of settings")
    elif settings is not None:
        # Merged over upstream's own settings.yml for the pinned release. Without
        # it this file would be the whole configuration, with no engine in it.
        if not settings.get("use_default_settings"):
            fail(f"{SETTINGS} lacks use_default_settings, so it would replace upstream's settings whole, every engine"
                 " among them, rather than adjust them")
        # Three engines take their data from cdn.jsdelivr.net, which nothing
        # here reaches. Off by default, any browser could turn them on in
        # Preferences. Removed, none can.
        defaults = settings.get("use_default_settings")
        engines = defaults.get("engines") if isinstance(defaults, dict) else None
        removed = engines.get("remove") if isinstance(engines, dict) else None
        for engine in ("devicons", "lucide", "selfhst icons"):
            if not isinstance(removed, list) or engine not in removed:
                fail(f"{SETTINGS} leaves the engine {engine!r}, whose data comes from cdn.jsdelivr.net, for any browser"
                     " to turn on: add it to use_default_settings.engines.remove")
        server = settings.get("server") if isinstance(settings.get("server"), dict) else {}
        for key, want, why in (
                ("limiter", False, "the limiter is for an instance open to anyone, and would want a Valkey this stack"
                                   " does not run"),
                ("public_instance", False, "it turns on what only a public instance needs, the limiter's link token"
                                           " among it, and only the household reaches this one"),
                ("image_proxy", True, "every member's browser would fetch each thumbnail from the image hosts"
                                      " itself, showing them its address and taking their cookies"),
                ("method", "GET", "a POST search is lost on the detour through the gateway's sign-in when a session"
                                  " has lapsed")):
            got = server.get(key)
            if type(got) is not type(want) or got != want:
                fail(f"{SETTINGS} sets server.{key} to {got!r}, not {want!r}: {why}")
        lock = (settings.get("preferences") or {}).get("lock") if isinstance(settings.get("preferences"), dict) else None
        lacking = sorted({"method", "image_proxy"} - set(lock if isinstance(lock, list) else []))
        if lacking:
            fail(f"{SETTINGS} leaves {', '.join(lacking)} out of preferences.lock, each browser could undo it in"
                 " its Preferences")
        for key, path in keys(settings):
            if key == "secret_key":
                fail(f"{SETTINGS} sets {path}: a secret in git. SEARXNG_SECRET in .env is SearXNG's, and wins over"
                     " the file")
        # A space, which searxng_useragent takes before general.contact_url and
        # then strips (searx/utils.py at 2026.12.23-bb5d8579f). Empty, the
        # User-Agent of every engine that names itself carries
        # SEARXNG_CONTACT_URL. Any other value names this instance to them all.
        outgoing = settings.get("outgoing") if isinstance(settings.get("outgoing"), dict) else {}
        if outgoing.get("useragent_suffix") != " ":
            fail(f"{SETTINGS} sets outgoing.useragent_suffix to {outgoing.get('useragent_suffix')!r}, not a single"
                 " space, so SearXNG would send SEARXNG_CONTACT_URL, or that suffix, to every engine that names"
                 " itself, not the contact to Wikipedia and Wikidata alone")

# PrivateBin: a PHP INI file, read by parse_ini_file. PHP 8.5, in the pinned
# image, keeps the last of a key given twice, which this parser refuses, and
# reads a line '#header = ...' as a key named #header, as this one does: '#'
# comments nothing out. A line with no '=' PHP passes over, and this refuses.
if readable(CONF, "PrivateBin reads it as PUID, and without a word runs on its defaults: one limit between"
                  " pastes for the whole household, kept on the Pi's address"):
    ini = configparser.ConfigParser(delimiters=("=",), comment_prefixes=(";",), inline_comment_prefixes=(";",),
                                    strict=True, interpolation=None)
    ini.optionxform = str
    try:
        with open(CONF, encoding="utf-8") as fh:
            ini.read_file(fh)
    except (UnicodeDecodeError, configparser.Error) as e:
        fail(f"{CONF} is not an INI file PrivateBin reads as written: " + " ".join(str(e).split()))
    else:
        value = lambda section, key: ini.get(section, key, fallback="").strip()
        lacking = [s for s in ("main", "model", "model_options") if not ini.has_section(s)]
        if lacking:
            fail(f"{CONF} lacks [" + "], [".join(lacking) + "]: with a file there, PrivateBin answers every request"
                 " with an error unless [main], [model] and [model_options] are all in it")
        if value("main", "discussionrequireauthenticatedids").strip('"').lower() not in ("true", "yes", "on", "1"):
            fail(f"{CONF} sets no discussionrequireauthenticatedids = true in [main]: PrivateBin would take a"
                 " comment sealed for no document, so a copy of an old one could be posted under any other")
        if value("traffic", "header").strip('"') != "X_FORWARDED_FOR":
            fail(f"{CONF} sets no header = \"X_FORWARDED_FOR\" in [traffic]: PrivateBin would keep its limit"
                 " between pastes per connection, and every connection comes from the Pi")
        if value("model", "class") != "Filesystem" or value("model_options", "dir") != 'PATH "data"':
            fail(f"{CONF} keeps pastes other than as files in PATH \"data\", which is /srv/data, the"
                 " CONFIG_ROOT/privatebin backup.sh archives. Elsewhere they are refused by the read-only root,"
                 " lost with a tmpfs, or kept where nothing backs them up")

# ConvertX: the soffice every LibreOffice conversion runs, which waits on a
# lock for the one before it, under a time limit. PUID runs it, so other
# accounts must be able to execute it. Without the lock, conversions started
# together share one profile, and all but one fail without a word. Without
# the limit, one that never ends holds the lock, and every later one waits.
if readable(SOFFICE, "ConvertX runs it as PUID, and every document conversion fails", "755"):
    mode = os.stat(SOFFICE).st_mode
    if not mode & stat.S_IXOTH:
        fail(f"{SOFFICE} is mode {stat.S_IMODE(mode):04o}, which other accounts cannot execute. ConvertX runs it as"
             f" PUID, and every document conversion fails: chmod 755 {SOFFICE}")
    text = open(SOFFICE, encoding="utf-8", errors="replace").read()
    if not text.startswith("#!/bin/sh\n") or not re.search(
            r'^exec flock /tmp/\S+ timeout --kill-after=\S+ \S+ /usr/bin/soffice "\$@"$', text, re.M):
        fail(f"{SOFFICE} is not a /bin/sh script ending in exec flock /tmp/<lock> timeout --kill-after=<grace> <limit>"
             " /usr/bin/soffice \"$@\": without the lock, LibreOffice conversions started together share one profile,"
             " and all but one fail, and without the limit, one that never ends holds every later one")

# And no secret in anything git holds: a value .env carries, pasted into a
# stack file or a configuration.
for root in ("compose.yaml", "stacks", "config"):
    for path in ([root] if os.path.isfile(root) else
                 sorted(os.path.join(d, f) for d, _, fs in os.walk(root) for f in fs)):
        try:
            text = open(path, encoding="utf-8", errors="replace").read()
        except OSError:
            continue
        for k in ("SEARXNG_SECRET", "CONVERTX_JWT_SECRET"):
            if len(os.environ.get(k, "")) >= 16 and os.environ[k] in text:
                fail(f"{path} holds the value of {k}: a secret belongs in .env alone, which git never sees")

# With no YAML parser, SearXNG's file was read for its mode alone, and the OK
# says no more than that.
if os.environ["YAML_WITH"] == "none":
    ok_text = ("OK config/static: PrivateBin's configuration and ConvertX's soffice are usable by the accounts that"
               " use them and set what the stacks rely on, SearXNG's settings are readable by 977, and none of it"
               " holds a value from .env")
else:
    ok_text = ("OK config/static: SearXNG's settings, PrivateBin's configuration and ConvertX's soffice are usable by"
               " the accounts that use them, set what the stacks rely on, and hold no secret")
ok = [] if any(o.startswith("FAIL ") for o in out) else [ok_text]
print("\n".join(ok + out))
STATIC
)" || static+="${nl}FAIL the check of config/static stopped on the error above, so nothing after it was checked"
report "the check of config/static" "${static}"

# --- the firewall -----------------------------------------------------------
# nft -c needs a netlink socket even to parse. An unprivileged user namespace
# is enough on Debian 13. Otherwise root, or passwordless sudo. Each checks
# in an empty network namespace, as the walk below loads the file: checked
# against this host's own ruleset, a file deleting a table only the host
# holds would parse, then fail to load there, and go unwalked with a note.
# The VM's table and the one inside the account's network namespace alike.
nft_file="${work}/real/nftables/apps.nft"
netns_file="${work}/real/nftables/apps-netns.nft"
: > "${work}/nft.json"
: > "${work}/netns.json"
if [[ ! -f "${nft_file}" || ! -f "${netns_file}" ]]; then
  bad "the firewall did not render: its syntax was NOT checked"
elif ! command -v nft >/dev/null; then
  note "nft is not installed here: the firewall's syntax was NOT checked"
else
  if [[ $EUID -eq 0 ]]; then
    scratch=(unshare --net)
  elif unshare -rn true 2>/dev/null; then
    scratch=(unshare -rn)
  elif sudo -n true 2>/dev/null; then
    scratch=(sudo -n unshare --net)
  else
    scratch=()
  fi
  nft_rc=200
  if (( ${#scratch[@]} )); then
    nft_out="$("${scratch[@]}" sh -c 'nft -c -f "$1" && nft -c -f "$2"' sh "${nft_file}" "${netns_file}" 2>&1)"; nft_rc=$?
  fi
  case "${nft_rc}" in
    0) pass "both tables parse (nft -c): the VM's and the one inside the account's namespace" ;;
    200) note "the firewall's syntax was NOT checked: nft -c needs root, a user namespace or sudo" ;;
    *) bad "the firewall does not parse:"; printf '%s\n' "${nft_out}" | sed 's/^/      /' ;;
  esac
  # Each table as nft reads it, for the walk below: the order of its chains'
  # rules, and the addresses they name, 172.27.1.53/32, 2887450933 and
  # 0xac1b0135 each 172.27.1.53 to it. Loaded in a scratch namespace, as
  # firewall.sh --check does, beside a stand-in for a table of another's,
  # netavark's in the account's namespace, and the whole ruleset listed
  # before the file and after it: the walk holds each file to its own table.
  if [[ "${nft_rc}" -eq 0 ]]; then
    printf 'table inet netavark {\n  chain forward {\n    type filter hook forward priority filter; policy accept;\n    counter\n  }\n}\n' \
      > "${work}/other.nft"
    "${scratch[@]}" sh -c 'nft -f "$2" && nft -j list ruleset > "$3" && nft -f "$1" &&
      nft -j list ruleset > "$4" && nft -j list table inet apps' sh "${nft_file}" "${work}/other.nft" \
      "${work}/before.json" "${work}/after.json" > "${work}/nft.json" 2>/dev/null || : > "${work}/nft.json"
    "${scratch[@]}" sh -c 'nft -f "$2" && nft -j list ruleset > "$3" && nft -f "$1" &&
      nft -j list ruleset > "$4" && nft -j list table inet apps_netns' sh "${netns_file}" "${work}/other.nft" \
      "${work}/ns-before.json" "${work}/ns-after.json" > "${work}/netns.json" 2>/dev/null || : > "${work}/netns.json"
  fi
fi

# --- the firewall, walked ---------------------------------------------------
# That nft reads a file says nothing of what it does: an accept for the whole
# LAN, or SSH from any address, parses as well as the rule it replaced, and
# smoke.sh cannot see this VM's input chain from inside it. So each table nft
# listed above is walked as the kernel evaluates it: every chain on a hook
# sees each new connection, the first verdict in each decides, else its
# policy, and a drop in any is final, and each flow is held to the model
# AGENTS.md records.
#
# The VM's table, table inet apps. In: SSH from the Pi and ADMIN_SUBNET on
# LAN_IF, the Pi to the ports the stacks publish on VM_APPS_HOST, the Omada
# controller's own ports aside, which OMADA_DEVICES reaches instead, and
# nothing else but the ICMP types the input chain lists, with its policy drop. This
# VM routes nothing. Out: every account as before but the one the stack runs
# as, PUID, which reaches DNS_SERVERS' 53, then HTTP, HTTPS and HTTP/3 on the
# internet over IPv4, and never home.
#
# The namespace's table, table inet apps_netns, inside the account's network
# namespace, where the bridges are: each declared network as smoke.sh's
# EGRESS classes it (web is DNS_SERVERS' 53, then HTTP, HTTPS and HTTP/3 to
# the internet, none is nothing), and never home. No container to another,
# on its own bridge or across. A bridge no network declares, Podman's own
# podman0 among them, to or from nothing.
#
# Every address and port a table names is walked at its edges, and a rule
# the walk cannot read fails rather than passing unread. The flows are TCP
# and UDP at those ports, every ICMP and ICMPv6 type nft names, and other
# protocols, any the table names among them. And each file is held to its
# own table: firewall.sh loads each whole, so another table in one would
# take effect unwalked, and a flush in one would empty netavark's.
if [[ -s "${work}/nft.json" && -s "${work}/netns.json" ]]; then
  fwwalk="$(NETWORKS="$(printf '%s\n' "${APPS_NETWORKS[@]}")" PORTS="$(published_ports)" STACK_TOOLS="${STACK_TOOLS}" \
            python3 -I - "${work}/nft.json" "${work}/netns.json" scripts/smoke.sh "${work}/before.json" \
            "${work}/after.json" "${work}/ns-before.json" "${work}/ns-after.json" "${nft_file}" "${netns_file}" <<'FWWALK'
import os, re, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from nftwalk import named_tables, DHCP, HOME, LISTED, WEB, Table, Walk, alone, edges, flows_for, home, ip, net
env, out = os.environ, []
def fail(msg): out.append("FAIL " + msg)
lan_if = env["LAN_IF"]
vm, pi = ip(env["VM_APPS_HOST"]), ip(env["PI_LAN_IP"])
admin = net(env["ADMIN_SUBNET"], strict=False)
resolvers = {ip(s.strip()) for s in env["DNS_SERVERS"].split(",") if s.strip()}
account = int(env["PUID"])
published, omada_tcp, omada_udp = ({int(p) for p in line.replace(" ", "").split(",") if p}
                                    for line in (env.get("PORTS", "").splitlines() + ["", "", ""])[:3])
if not published:
    fail("the stacks publish no port, so the walk has no published port to hold the Pi's accept to")
devices = {ip(d.strip()) for d in env.get("OMADA_DEVICES", "").split(",") if d.strip()} if omada_tcp else set()

# Each declared network's class is smoke.sh's, which it proves on the running
# VM. A container on it is walked from an address in its dynamic range, and
# from each address the table names in its subnet, since a container given
# that address would be the one a rule keyed on it lets through. The stray
# stands for any bridge no network declares, Podman's podman0 among them.
found = re.search(r"(?m)^declare -A EGRESS=\(([^)]*)\)$", open(sys.argv[3]).read())
classes = dict(re.findall(r"\[([A-Za-z0-9_]+)\]=([a-z]+)", found.group(1))) if found else {}
if not found:
    fail("the walk found no EGRESS in scripts/smoke.sh, so it does not know what each network may reach")
bridges, icc, member, subnet = {}, {}, {}, {}
for row in env["NETWORKS"].splitlines():
    name, sub, rng, _, bridge, on = row.split("|")
    cls = classes.get(name.split("_", 1)[-1])
    if cls not in ("web", "none"):
        fail(f"smoke.sh's EGRESS gives {name} {'the class ' + repr(cls) if cls else 'no class'}, not web or none,"
             f" so what {bridge} may reach is NOT known")
    bridges[bridge], icc[bridge], member[bridge] = cls, on == "true", net(rng).network_address + 2
    subnet[bridge] = net(sub)
STRAY, OUT = "podman0", "pasta0"
bridges[STRAY], icc[STRAY], member[STRAY] = "nothing", False, ip("10.88.0.2")
subnet[STRAY] = net("10.88.0.0/16")

host = Table(sys.argv[1], "table inet apps", fail)
ns = Table(sys.argv[2], "table inet apps_netns", fail)
for hook in sorted(set(host.hooks) - {"input", "forward", "output"}):
    fail(f"table inet apps has a chain on the {hook} hook, which the walk does not model")
for hook in ("input", "forward", "output"):
    if hook not in host.hooks:
        fail(f"table inet apps has no chain on the {hook} hook")
for chain in host.hooks.get("input", []) + host.hooks.get("forward", []):
    if chain.get("policy", "accept") != "drop":
        fail(f"table inet apps' {chain['hook']} chain {chain['name']} has the policy {chain.get('policy', 'accept')},"
             " so whatever no rule names passes")
for hook in sorted(set(ns.hooks) - {"forward"}):
    fail(f"table inet apps_netns has a chain on the {hook} hook, which the walk does not model")
if "forward" not in ns.hooks:
    fail("table inet apps_netns has no chain on the forward hook")

if not out:
    named, flows, others = flows_for((host, ns), published | omada_tcp | omada_udp)
    lan = net(f"{vm}/24", strict=False)
    near = [pi, *sorted(resolvers), lan.network_address + 1, vm - 1, vm + 1, admin.network_address,
            admin.broadcast_address, lan.broadcast_address - 1, ip("1.1.1.1"), ip("8.8.8.8")]
    v4 = sorted(a for a in named if a.version == 4)
    on_bridge = {b: [member[b], *(a for a in v4 if a in subnet[b] and a != member[b])] for b in bridges}
    sources = [a for a in dict.fromkeys(near + v4) if a != vm]
    targets = [a for a in dict.fromkeys(near + v4 + sorted(a for h in HOME for a in edges(h[0], h[-1]))) if a != vm]
    w = Walk()

    # The VM's input: SSH from the Pi and ADMIN_SUBNET on LAN_IF, the Pi to a
    # published port on VM_APPS_HOST, DHCP's answer and the ICMP listed, and
    # nothing else to this VM, from the LAN.
    v6 = [ip("fe80::1"), ip("fd00::1"), ip("2606:4700:4700::1111"), *sorted(a for a in named if a.version == 6)]
    for src in sources + list(dict.fromkeys(v6)):
        for proto, sport, dport in flows + others[src.version]:
            if (proto, sport, dport) == DHCP or (proto, dport) in LISTED:
                continue
            ssh = proto == "tcp" and dport == 22 and src.version == 4 and (src == pi or src in admin)
            port = proto == "tcp" and dport in published and src == pi
            device = src in devices and dport in (omada_tcp if proto == "tcp" else omada_udp if proto == "udp" else ())
            asked = (proto, dport) == ("icmpv6", "mld-listener-query")
            label = ("SSH from the Pi and ADMIN_SUBNET" if ssh else "the Pi, to a published port" if port else
                     "an Omada device, to the controller's ports" if device else
                     "the LAN's multicast querier, or no host may find this VM" if asked else
                     "nothing else from the LAN reaches this VM")
            for on in (lan_if, "wg0") if asked else (lan_if,):
                w.expect(host, "pass" if (ssh or port or device or asked) and on == lan_if else "drop", "input", label,
                         on, src, None, vm if src.version == 4 else ip("fe80::2"), proto, sport, dport)
    for proto, sport, dport in [(p, 40000, d) for p in ("tcp", "udp") for d in published | omada_tcp | omada_udp]:
        for src in (pi, *sorted(devices)):
            for to in (vm + 1, lan.network_address + 1):
                w.expect(host, "drop", "input", "each accept is for VM_APPS_HOST alone", lan_if, src, None, to,
                         proto, sport, dport)
    # Of what conntrack calls invalid, the answers to smoke.sh's ping of
    # ff02::1 pass, on LAN_IF alone, or its check could never fail.
    for src in [pi, admin.network_address, *dict.fromkeys(v6)]:
        for proto, sport, dport in flows + others[src.version]:
            answer = (proto, dport) == ("icmpv6", "echo-reply")
            label = ("an answer to smoke.sh's ping of ff02::1" if answer else
                     "nothing else that conntrack calls invalid reaches this VM")
            for on in (lan_if, "wg0") if answer else (lan_if,):
                w.expect(host, "pass" if answer and on == lan_if else "drop", "input", label, on, src, None,
                         vm if src.version == 4 else ip("fe80::2"), proto, sport, dport, ct="invalid")

    # The VM routes nothing.
    for src in sources:
        for dst in (lan.network_address + 1, ip("1.1.1.1"), member[next(iter(bridges))]):
            for proto, sport, dport in flows + others[4]:
                w.expect(host, "drop", "forward", "this VM routes nothing", lan_if, src, lan_if, dst, proto, sport,
                         dport)

    # The VM's output: every account but the stack's as before, and the
    # stack's, by its UID, to DNS_SERVERS' 53, then the web on the internet,
    # and never home.
    for uid in (0, 1000, account):
        for dst in targets + list(dict.fromkeys(v6)):
            for proto, sport, dport in flows + others[dst.version]:
                if uid != account:
                    want, label = "pass", "every other account's traffic passes"
                elif dst.version == 6:
                    want, label = "drop", "the stack's account has no IPv6"
                elif dst in resolvers and dport == 53 and proto in ("tcp", "udp"):
                    want, label = "pass", "the stack's account to DNS_SERVERS' 53"
                elif home(dst):
                    want, label = "drop", "the stack's account never home"
                elif not dst.is_global:
                    continue
                else:
                    want = "pass" if (proto, dport) in WEB else "drop"
                    label = "the stack's account to the web" if want == "pass" else "the stack's account to nothing past the web"
                w.expect(host, want, "output", label, None, vm if dst.version == 4 else ip("fe80::2"), lan_if, dst,
                         proto, sport, dport, uid=uid)
    # What no account sent has no UID: the kernel's own. Of its IPv6, its
    # answers to who holds this VM's address and to which multicast groups it
    # hears pass, on LAN_IF alone. A host that hears that ping needs the
    # first to answer it, and a bridge that snoops the second.
    for dst in [ip("ff02::1"), *dict.fromkeys(v6)]:
        for proto, sport, dport in flows + others[6]:
            answer = proto == "icmpv6" and dport in ("nd-neighbor-advert", "mld-listener-report", "mld2-listener-report")
            label = ("the kernel's answers to its neighbours" if answer else
                     "nothing else of the kernel's own IPv6 leaves")
            for on in (lan_if, "wg0") if answer else (lan_if,):
                w.expect(host, "pass" if answer and on == lan_if else "drop", "output", label, None, ip("fe80::2"), on,
                         dst, proto, sport, dport)

    # The namespace's forward: from a container to its class beyond the
    # namespace, and to no other container, on its own bridge or another.
    for b, cls in bridges.items():
        for src, dst in ((s, d) for s in on_bridge[b] for d in targets):
            for proto, sport, dport in flows + others[4]:
                if cls == "nothing":
                    want, label = "drop", "a bridge no network declares sends nothing"
                elif dst in resolvers and dport == 53:
                    want = "drop" if cls == "none" else "pass"
                    label = f"{b} to nothing" if cls == "none" else f"{b} to DNS_SERVERS' 53"
                elif home(dst):
                    want, label = "drop", f"{b} never home"
                elif not dst.is_global:
                    continue
                elif cls == "web":
                    want = "pass" if (proto, dport) in WEB else "drop"
                    label = f"{b} to the web" if want == "pass" else f"{b} to nothing past the web"
                else:
                    want, label = "drop", f"{b} to nothing"
                w.expect(ns, want, "forward", label, b, src, OUT, dst, proto, sport, dport)
        for o in bridges:
            if o == b and icc[b]:
                continue
            label = ("a bridge no network declares sends and receives nothing" if STRAY in (b, o) else
                     "no container reaches another")
            for src, to in ((s, t) for s in on_bridge[b] for t in on_bridge[o]):
                for proto, sport, dport in flows + others[4]:
                    w.expect(ns, "drop", "forward", label, b, src, o, to, proto, sport, dport)

    if w.wrong():
        fail(f"the two tables decide {w.wrong()} of {w.total} walked flows against their model:")
        out.extend(w.report())
    else:
        held = ", ".join(f"{b} {'DNS_SERVERS and the web' if c == 'web' else 'nothing'}" for b, c in bridges.items()
                         if b != STRAY)
        theirs = ", and the Omada controller's from OMADA_DEVICES" if devices else ""
        out.append(f"OK both tables hold their model, walked over {w.total} flows. In come SSH from the Pi and ADMIN_SUBNET"
                   f" and the ICMP listed, alone, and the published ports, {', '.join(map(str, sorted(published)))},"
                   f" from the Pi alone{theirs}. Nothing is"
                   f" routed. UID {account} reaches DNS_SERVERS and the web, never home. In"
                   f" its namespace {held}, no container another, and an undeclared bridge nothing")

# Each file holds its own table and nothing else. firewall.sh loads each
# whole, so another table in one, a prerouting chain giving what arrives on
# LAN_IF the Pi's address, say, would take effect unwalked, and a flush or a
# delete in it, such as the `flush ruleset` heading Debian's own
# nftables.conf, would empty netavark's table as it empties the stand-in for
# it loaded before it.
for own, before, after, raw in (("inet apps", sys.argv[4], sys.argv[5], sys.argv[8]),
                                ("inet apps_netns", sys.argv[6], sys.argv[7], sys.argv[9])):
    beside, touched = alone(own, before, after)
    # A table made and deleted within the file leaves the namespace above as
    # it found it, and on the VM would delete a table of that name, such as
    # fail2ban's, so the file's own text is held to its table too.
    named, flushes = named_tables(raw)
    others = sorted(named - {own})
    if flushes:
        fail(f"table {own}'s file flushes the whole ruleset: on the VM that empties netavark's table and every"
             " other")
    if others:
        fail(f"table {own}'s file names table {', '.join(others)} beside its own: one made and deleted there"
             " leaves this check's namespace as it found it, and on the VM deletes that table")
    if beside:
        fail(f"table {own}'s file defines table {', '.join(beside)} beside it: firewall.sh would load it, and"
             " nothing here walks it")
    if touched:
        fail(f"table {own}'s file flushes, deletes or adds to table {', '.join(touched)}, standing here for"
             " netavark's own: firewall.sh would do the same to it")
    if not beside and not touched and not others and not flushes:
        out.append(f"OK table {own}'s file holds that table alone, names no other, and leaves the tables beside it as"
                   " it found them")
print("\n".join(out))
FWWALK
)" || fwwalk+="${nl}FAIL the walk of the firewall stopped on the error above, so it was NOT held to its model"
  report "the walk of the firewall" "${fwwalk}"
else
  note "the firewall was NOT walked against its model: nft did not list it in a scratch namespace"
fi

# --- Proxmox's firewall around the VM ---------------------------------------
# What make proxmox-firewall prints, walked as Proxmox evaluates it: past the
# source filter, each rule of the direction in order, the first match
# deciding, else the policy. A rule's addresses decide the family it exists
# in. It holds the file to what docs/01-proxmox.md section 6 promises, and
# smoke.sh proves the host enforces it. media/docs/records.md
# records the same file read by Proxmox's own compiler and simulator. The
# internet the file lists is held to the complement of the set table inet
# apps calls private, so the two firewalls agree on what is home.
if ! pvefw="$(proxmox_firewall 2>&1)"; then
  bad "Proxmox's firewall for this VM did not render: ${pvefw}"
else
  pvewalk="$(PVEFW="${pvefw}" PORTS="$(published_ports)" NETWORKS="$(printf '%s\n' "${APPS_NETWORKS[@]}")" \
             python3 -I - config/templates/nftables/apps.nft.tmpl <<'PVEWALK'
import ipaddress, os, re, sys
env, out = os.environ, []
def fail(msg): out.append("FAIL " + msg)
ip, net = ipaddress.ip_address, ipaddress.ip_network
vm, pi = ip(env["VM_APPS_HOST"]), ip(env["PI_LAN_IP"])
admin = net(env["ADMIN_SUBNET"])
resolvers = [ip(s.strip()) for s in env["DNS_SERVERS"].split(",") if s.strip()]
block = re.search(r"set private \{.*?elements = \{([^}]*)\}", open(sys.argv[1]).read(), re.S)
private = [net(e.strip()) for e in block.group(1).split(",")] if block else []
if not private:
    fail("the walk found no private set in table inet apps, so what the Proxmox file calls the internet was NOT checked")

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
    fail(f"ipfilter-net0 is {sections.get('IPSET ipfilter-net0')}, not VM_APPS_HOST alone: the VM may send as another address")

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

# The grants proxmox_firewall in scripts/lib.sh renders, and no others.
def allowed(dst, proto, port):
    return (dst in resolvers and port == 53 and proto in ("tcp", "udp")) or \
           (dst == pi and proto == "tcp" and port in (443, 3128))
# Each block's first, middle and last address and its two neighbours: where
# the file's internet and the complement of the private set differ at all,
# one of them changes at a boundary, so an address either side is walked.
def edges(n):
    lo, hi = int(n.network_address), int(n.broadcast_address)
    return {ipaddress.IPv4Address(p) for p in (lo - 1, lo, (lo + hi) // 2, hi, hi + 1) if 0 <= p < 2 ** 32}
# 8080 to 8086 are the ports stacks/*.yaml publish for the Pi. The Omada
# controller's are walked at the edges of the rules that grant them.
published = tuple(range(8080, 8087))
probes = [("tcp", p) for p in (22, 53, 80, 443, 445, 3128, 8006, *published)] + \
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
expect(True, "OUT", vm, pi, "tcp", 443, "Traefik on the Pi's 443")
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
for a in (ip("fe80::1"), ip("ff02::1"), ip("fd00::1"), ip("2606:4700:4700::1111")):
    for proto, port in (("tcp", 443), ("udp", 53), ("icmpv6", None)):
        expect(False, "OUT", ip("fe80::2"), a, proto, port, "IPv6")
# A container's own address, as one would leave the VM were its traffic not
# pasta's, the VM's own: one from each declared network's dynamic range.
spoofed = [net(row.split("|")[2]).network_address + 2 for row in env["NETWORKS"].splitlines() if row.count("|") >= 2]
for src in (pi, vm + 1, *spoofed):
    expect(False, "OUT", src, ip("1.1.1.1"), "tcp", 443, "a source other than VM_APPS_HOST")
for proto, port in [("tcp", 22), ("tcp", 443), *(("tcp", p) for p in published), ("icmp", None)]:
    expect(True, "IN", pi, vm, proto, port, "the Pi, to anything")
for a in (admin.network_address, admin.broadcast_address):
    expect(True, "IN", a, vm, "tcp", 22, "SSH from ADMIN_SUBNET")
    expect(True, "IN", a, vm, "icmp", None, "ping from ADMIN_SUBNET")
    for proto, port in probes if a != pi else ():
        if (proto, port) not in (("tcp", 22), ("icmp", None)):
            expect(False, "IN", a, vm, proto, port, "ADMIN_SUBNET, past SSH and ping")
lan = net(f"{vm}/24", strict=False)
strangers = {lan.network_address + 1, lan.broadcast_address - 1, vm - 1, admin.network_address - 1,
             *resolvers, ip("8.8.8.8")} - {pi, vm, *admin}
for a in strangers:
    for proto, port in probes:
        expect(False, "IN", a, vm, proto, port, "any other host")
for proto, port in (("tcp", 22), ("udp", 53), ("icmpv6", None)):
    expect(False, "IN", ip("fe80::1"), ip("fe80::2"), proto, port, "IPv6 in")
# The Omada devices, while the omada profile is on: to the controller's ports,
# TCP and UDP as it publishes each, and to nothing else.
_, omada_tcp, omada_udp = ({int(p) for p in line.replace(" ", "").split(",") if p}
                           for line in (env.get("PORTS", "").splitlines() + ["", "", ""])[:3])
devices = [ip(d.strip()) for d in env.get("OMADA_DEVICES", "").split(",") if d.strip()] if omada_tcp else []
for d in devices:
    for proto, port in dict.fromkeys(probes + [("tcp", p) for p in omada_tcp] + [("udp", p) for p in omada_udp]):
        want = (proto == "tcp" and port in omada_tcp) or (proto == "udp" and port in omada_udp)
        expect(want, "IN", d, vm, proto, port, "an Omada device, to the controller's ports and nothing else")

if groups["wrong"]:
    fail(f"the Proxmox file decides {len(groups['wrong'])} of {len(groups['must'])} walked flows wrongly:")
    out.extend("FAIL   " + w for w in groups["wrong"][:12])
elif not out:
    out.append(f"OK Proxmox's firewall for this VM, walked over {len(groups['must'])} flows. In, the Pi and "
               f"ADMIN_SUBNET's SSH and ping{', and the Omada devices to the controller' if devices else ''}. Out, "
               f"DNS_SERVERS, the Pi's 443 and 3128, and the public IPv4 internet. Nothing over IPv6, nothing sent "
               f"as another address, and so whatever the policies read")
print("\n".join(out))
PVEWALK
)" || pvewalk+="${nl}FAIL the walk of Proxmox's firewall stopped on the error above, so the file was NOT checked"
  report "the walk of Proxmox's firewall" "${pvewalk}"
fi

# --- the stacks' model ------------------------------------------------------
# compose.yaml as tools/quadlet.py reads it, as Compose did, which is what
# the units are rendered from. Every profile is '*' below, not
# KNOWN_PROFILES: a service under a profile lib.sh does not know would
# otherwise drop out of every check after this one. The invariants then hold
# KNOWN_PROFILES to the profiles the services carry.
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
if COMPOSE_PROFILES='*' model -f compose.yaml --format json > "${work}/all.json" 2>"${work}/all.err"; then
  pass "the stack resolves from compose.yaml alone with every profile on"
else
  bad "the stack does not resolve from compose.yaml with every profile on:"; sed 's/^/      /' "${work}/all.err"
  : > "${work}/all.json"
fi
if COMPOSE_PROFILES='*' model --format json > "${work}/real.json" 2>"${work}/real.err"; then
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
# compose.yaml alone, which the gateway reads. Each with every profile on.
invariants() {
  local dirs=""
  [[ -z "${CONFIG_ROOT:-}" ]] || dirs="$(apps_dirs)"
  NETWORKS="$(printf '%s\n' "${APPS_NETWORKS[@]}")" VM_APPS_HOST="${VM_APPS_HOST:-}" \
    CONFIG_ROOT="${CONFIG_ROOT:-}" APPS_DIRS="${dirs}" APPS_CONTAINER_RANGE="${APPS_CONTAINER_RANGE}" \
    KNOWN_PROFILES="${KNOWN_PROFILES}" DATABASES="$(printf '%s\n' "${APPS_DATABASES[@]}")" \
    python3 -I - "$1" config/templates/nftables/apps-netns.nft.tmpl "${work}/netns.json" <<'INVARIANTS'
import ipaddress, json, os, re, sys

model = json.load(open(sys.argv[1]))
nft = open(sys.argv[2]).read()
listed = json.load(open(sys.argv[3]))["nftables"] if os.path.getsize(sys.argv[3]) else []
services = model.get("services") or {}
networks = model.get("networks") or {}
vm = os.environ["VM_APPS_HOST"]
containers = ipaddress.ip_network(os.environ["APPS_CONTAINER_RANGE"])
out = []
def fail(msg): out.append(msg)
def within(path, root):
    path, root = os.path.normpath(path), os.path.normpath(root)
    return path == root or path.startswith(root + "/")
config_root = os.path.normpath(os.environ["CONFIG_ROOT"]) if os.environ["CONFIG_ROOT"] else None
dirs = {os.path.normpath(d) for d in os.environ["APPS_DIRS"].splitlines() if d}
def shown(path):
    if config_root and within(path, config_root):
        return "CONFIG_ROOT" + os.path.normpath(path)[len(config_root):]
    rel = os.path.relpath(path)
    return path if rel.startswith("..") else rel

# --- the declared networks, and the namespace's table's hold on each ---------
declared = {}
for row in os.environ["NETWORKS"].splitlines():
    fields = row.split("|")
    if len(fields) != 6:
        fail(f"APPS_NETWORKS in scripts/lib.sh has the row {row!r}, not name|subnet|dynamic range|internal|bridge|icc")
        continue
    name, subnet, rng, internal, bridge, icc = fields
    try:
        subnet, rng = ipaddress.ip_network(subnet), ipaddress.ip_network(rng)
    except ValueError as e:
        fail(f"APPS_NETWORKS row {name}: {e}")
        continue
    if internal not in ("true", "false") or icc not in ("true", "false"):
        fail(f"APPS_NETWORKS row {name}: internal is {internal!r} and icc {icc!r}; each is true or false")
    # The kernel refuses an interface name over 15 characters, and the
    # namespace's table finds the stack's bridges by the pattern below.
    if not re.fullmatch(r"apps-[a-z0-9-]+", bridge) or len(bridge) > 15:
        fail(f"APPS_NETWORKS row {name}: bridge {bridge!r} is not apps- and lower-case letters, digits or '-',"
             " 15 characters at most")
    if subnet.version != 4 or not subnet.subnet_of(containers):
        fail(f"APPS_NETWORKS row {name}: {subnet} is outside {containers}, the range firewall_values keeps the LAN out of")
    elif rng.version != 4 or not rng.subnet_of(subnet):
        fail(f"APPS_NETWORKS row {name}: its dynamic range {rng} is not inside its subnet {subnet}")
    for other, held in declared.items():
        if subnet.version == held[0].version and subnet.overlaps(held[0]):
            fail(f"APPS_NETWORKS rows {other} and {name} overlap")
    declared[name] = (subnet, rng, internal == "true", bridge, icc == "true")
bridges = {held[3]: name for name, held in declared.items()}

for key, net in networks.items():
    if not net.get("external"):
        fail(f"network {key} is not external: host-prep.sh creates every network in the account's Podman, with its bridge name pinned")
    elif net.get("name") not in declared:
        fail(f"network {net.get('name')} is not in APPS_NETWORKS in scripts/lib.sh")
for name, (_, _, _, bridge, _) in declared.items():
    if f'"{bridge}"' not in nft:
        fail(f"the namespace's table never names bridge {bridge} ({name}), so it would drop that network's traffic as undeclared")
extra = set(re.findall(r'"(apps-[a-z0-9-]+)"', nft)) - set(bridges)
if extra:
    fail("the namespace's table names bridges no network uses: " + ", ".join(sorted(extra)))

# No container reaches another. Podman has no option against it, within a
# network or between two, so the namespace's table is the lock, on a
# container's address. A published port, which a container would reach as
# the Pi does, it asks for at the namespace's own copy of VM_APPS_HOST,
# where nothing listens, and the VM's own table refuses the account it as
# a private address besides.
def drop_line(src, dst):
    return re.search(r'(?m)^[ \t]*iifname "%s" oifname "%s"(?: counter)? drop(?: comment "[^"\n]*")?[ \t]*$'
                     % (re.escape(src), re.escape(dst)), nft)
for name, (_, _, _, bridge, icc) in declared.items():
    if not icc and not drop_line(bridge, bridge):
        fail(f'{name} has icc false in APPS_NETWORKS, and the namespace table has no plain'
             f' iifname "{bridge}" oifname "{bridge}" drop, so one container would reach another')
    if icc and drop_line(bridge, bridge):
        fail(f"{name} has icc true in APPS_NETWORKS, and the namespace's table drops what passes within {bridge}"
             ", so the containers meant to talk there could not")
for a in bridges:
    for b in bridges:
        if a != b and not drop_line(a, b):
            fail(f'the namespace table has no plain iifname "{a}" oifname "{b}" drop: a container on {bridges[a]}'
                 f" could reach one on {bridges[b]} by its address")
# And before anything in the forward chain could accept that traffic: an
# accept above a drop leaves the drop nothing to see. Read from nft's own
# listing, where a rule is what nft made of it.
forward = [n["rule"] for n in listed if isinstance(n, dict) and "rule" in n and n["rule"].get("chain") == "forward"]
def matches(rule):
    return [e["match"] for e in rule.get("expr", []) if isinstance(e, dict) and "match" in e]
def verdict(rule):
    return next((k for e in rule.get("expr", []) if isinstance(e, dict)
                 for k in ("accept", "drop", "reject", "jump", "goto", "return") if k in e), None)
def names(right):
    if isinstance(right, dict) and "set" in right:
        return right["set"]
    return right if isinstance(right, list) else [right]
def holds(values, name):
    return any(v == name or (isinstance(v, str) and v.endswith("*") and name.startswith(v[:-1])) for v in values)
def could_take(rule, src, dst):
    for m in matches(rule):
        left, op = m.get("left") or {}, m.get("op")
        if isinstance(left.get("ct"), dict) and left["ct"].get("key") == "state" and op in ("==", "in") \
                and set(names(m.get("right"))) <= {"established", "related"}:
            return False
        key = (left.get("meta") or {}).get("key") if isinstance(left.get("meta"), dict) else None
        if key in ("iifname", "oifname"):
            inside = holds(names(m.get("right")), src if key == "iifname" else dst)
            if (op in ("==", "in") and not inside) or (op == "!=" and inside):
                return False
    return True
if forward:
    for a in bridges:
        for b in bridges:
            if a == b and declared[bridges[a]][4]:
                continue
            exact = [i for i, r in enumerate(forward) if verdict(r) == "drop" and len(matches(r)) == 2 and
                     {((m.get("left") or {}).get("meta") or {}).get("key"): m.get("right") for m in matches(r)
                      if m.get("op") == "=="} == {"iifname": a, "oifname": b}]
            if not exact:
                continue
            for r in forward[:exact[0]]:
                if verdict(r) in ("accept", "jump", "goto", "return") and could_take(r, a, b):
                    fail(f"the forward chain lets a rule take traffic from {a} to {b} before it drops it: "
                         + json.dumps(r.get("expr"))[:160])
                    break

# --- the project, its profiles and each service ---------------------------
if model.get("name") != "apps":
    fail(f"the stacks' project is {model.get('name')!r}, not apps: its units, their target and their"
         " directories are named for it")
known = set(os.environ["KNOWN_PROFILES"].split())
carried = set()
for name, s in sorted(services.items()):
    profiles = s.get("profiles") or []
    if len(profiles) > 1:
        fail(f"service {name} carries {len(profiles)} profiles: the gateway's Uptime Kuma waits for one")
    carried |= set(profiles)
for p in sorted(carried - known):
    fail(f"profile {p} is not in KNOWN_PROFILES in scripts/lib.sh, so COMPOSE_PROFILES could not name it")
for p in sorted(known - carried):
    fail(f"KNOWN_PROFILES in scripts/lib.sh names {p}, which no service carries")
# backup.sh and the drill require a database only while its profile is on,
# and a profile KNOWN_PROFILES lacks never is: an archive without it would
# pass.
for row in filter(None, os.environ["DATABASES"].splitlines()):
    p, _, db = row.partition("|")
    if p not in known:
        fail(f"APPS_DATABASES in scripts/lib.sh ties {db} to the profile {p}, which KNOWN_PROFILES does not name: no"
             " archive would ever be required to hold it")

# The one network with a way out of the VM, and who joins it. The static
# tools run in the browser and PrivateBin and ConvertX are handed what they
# work on, so none of them starts a connection. The Omada controller fetches
# its devices' firmware from TP-Link. A new member here is a decision, made
# here and recorded in AGENTS.md.
EGRESS = {"apps_direct": {"searxng", "changedetection", "omada"}}
# Capabilities a service may add back after dropping ALL. None does today.
CAP_ADD = {}
# Services exempt from a read-only root, and from a numeric account other
# than root's. None is today.
WRITABLE, AS_ROOT = set(), set()
# The files in config/static validate.sh checks above, and where each service
# reads its own. Mounted from anywhere else, the file checked would not be
# the one in use.
CONFIG_FILES = {"searxng": [("config/static/searxng/settings.yml", "/etc/searxng/settings.yml")],
                "privatebin": [("config/static/privatebin/conf.php", "/srv/cfg/conf.php")],
                "convertx": [("config/static/convertx/soffice", "/usr/local/bin/soffice")],
                "it-tools": [("config/static/it-tools/tools-settings.json", "/usr/share/nginx/html/tools-settings.json"),
                             ("config/static/it-tools/tools-filter.json", "/usr/share/nginx/html/tools-filter.json")]}
# Images built here rather than pulled: from which directory, with which build
# arguments. Each is tagged apps-<service>:<the release its Dockerfile's
# upstream stage builds from>, is never pulled, since a registry's image of
# that name is no one's here, and fetches each file it adds against a sha256.
BUILT = {"bentopdf": ("images/bentopdf", {"ORIGIN": "https://pdf.{DOMAIN}"}),
         "searxng": ("images/searxng", {}), "changedetection": ("images/changedetection", {}),
         "it-tools": ("images/it-tools", {})}
EXACT = r"(?<![\d.])\d+(\.\d+){2,}(?![\d.])"
# What each image would do, unset or set otherwise, that nothing else here
# stops. Read in the pinned images: SearXNG's granian binds '::' by default.
# changedetectionio/__init__.py, flask_app.py and
# content_fetchers/requests.py. ConvertX's dist/src/helpers/env.js, which
# reads anything but "true" as false, and its /entrypoint.sh.
NO_IPV6 = "bound to '::', as granian is by default, it stops at start on a kernel without IPv6"
PINS = {
    "searxng": {"GRANIAN_HOST": ("0.0.0.0", NO_IPV6)},
    "changedetection": {
        "LISTEN_HOST": ("0.0.0.0", NO_IPV6),
        "DISABLE_VERSION_CHECK": ("true", "it would post its version, its install's identifier and how many pages it"
                                          " watches to changedetection.io once a day"),
        "ALLOW_FILE_URI": ("false", "a file:// watch would read the container's own files"),
        "ALLOW_IANA_RESTRICTED_ADDRESSES": ("false", "a watch could name a private, loopback or other reserved"
                                                     " address, refused today by the firewall alone"),
        "DISABLE_MCP": ("true", "its MCP server for AI assistants and the OAuth sign-in beside it are registered,"
                                " one switch in its settings from open")},
    "convertx": {
        "ACCOUNT_REGISTRATION": ("false", "anyone who reaches it could make an account, after the first"),
        "ALLOW_UNAUTHENTICATED": ("true", "each member would sign in again after the gateway's sign-in, to the one"
                                          " account, and see every other member's files"),
        "UNAUTHENTICATED_USER_SHARING": ("false", "every browser would be given the one identity, and reach every"
                                                  " other's files"),
        "HTTP_ALLOWED": ("false", "each browser's cookie would lose the Secure flag")},
}
ABSENT = {"convertx": {"PUID": "its entrypoint would renumber its account in /etc/passwd and chown its trees,"
                               " which the read-only root and the missing capabilities refuse, and stop",
                       "PGID": "its entrypoint refuses to start on PGID without PUID, and with PUID stops as above"}}
HEALTH = re.compile(r"https?://(?:localhost|127\.0\.0\.1):(\d+)(/[^\s'\"|]*)")
mounted = set()
for name, s in sorted(services.items()):
    where = f"service {name}"
    if s.get("container_name") != f"apps-{name}":
        fail(f"{where} is named {s.get('container_name')!r}, not apps-{name}: smoke.sh, backup.sh and the docs find"
             " each container by that name")
    mode = s.get("network_mode")
    if not mode and (not s.get("networks") or "default" in s.get("networks", {})):
        fail(f"{where} declares no networks, so it lands on the project's default network: an undeclared bridge the namespace's table drops")
    if mode and mode != "none":
        fail(f"{where} uses network_mode {mode}")
    for net in s.get("networks") or {}:
        gname = (networks.get(net) or {}).get("name")
        if gname in EGRESS and name not in EGRESS[gname]:
            fail(f"{where} joins {gname}, the network with a way out, only " + " and ".join(sorted(EGRESS[gname]))
                 + " fetch anything themselves: a service that starts no connection goes on apps_ingress")
    if "no-new-privileges:true" not in (s.get("security_opt") or []):
        fail(f"{where} lacks no-new-privileges")
    # A PID limit, at most 2048, so a fork bomb or a thread leak in one
    # service stops there rather than at the VM's own (docs/decisions.md).
    limit = s.get("pids_limit")
    if not isinstance(limit, int) or isinstance(limit, bool) or not 0 < limit <= 2048:
        fail(f"{where} has no pids_limit from 1 to 2048, so a fork bomb or a thread leak in it could take every"
             " process the VM can start")
    for opt in s.get("security_opt") or []:
        if re.search(r"unconfined|label[=:]disable", opt):
            fail(f"{where} sets {opt}, lifting a confinement Podman applies to every container")
    if s.get("privileged"):
        fail(f"{where} is privileged")
    for key in ("pid", "ipc", "uts", "userns_mode", "cgroup"):
        if s.get(key) == "host":
            fail(f"{where} shares the host's {key} namespace")
    if s.get("devices"):
        fail(f"{where} is given host devices")
    # Podman reads a capability's name in any case, with or without CAP_.
    caps = {key: {c.upper().removeprefix("CAP_") for c in s.get(key) or []} for key in ("cap_drop", "cap_add")}
    if "ALL" not in caps["cap_drop"]:
        fail(f"{where} keeps Podman's default capabilities: drop ALL")
    for c in sorted(caps["cap_add"] - CAP_ADD.get(name, set())):
        fail(f"{where} adds {c}, which CAP_ADD in validate.sh does not allow it")
    # Both numbers: an account the image does not list, given no group, runs
    # in root's.
    user = str(s.get("user") or "")
    ids = re.fullmatch(r"(\d+):(\d+)", user)
    if name not in AS_ROOT and (not ids or 0 in (int(ids.group(1)), int(ids.group(2)))):
        fail(f"{where} runs as {user or 'whatever its image says'}, not a numeric account and group other than root's")
    if name not in WRITABLE and not s.get("read_only"):
        fail(f"{where} has a writable root: a compromised process could rewrite the programs it runs, and keep"
             " the change until the container is recreated")
    if s.get("restart") not in ("unless-stopped", "always"):
        fail(f"{where} restarts {s.get('restart') or 'never'}, so a crash or a reboot leaves it down")
    hc = s.get("healthcheck") or {}
    test = hc.get("test") or []
    test = " ".join(map(str, test)) if isinstance(test, list) else str(test)
    if hc.get("disable") or not test or test.split()[0] == "NONE":
        fail(f"{where} has no healthcheck: setup.sh waits on it, smoke.sh reads it, and the gateway's Uptime Kuma"
             " asks the same path")
    elif s.get("ports"):
        health = HEALTH.search(test)
        targets = {int(p.get("target") or 0) for p in s["ports"]}
        if not health or int(health.group(1)) not in targets:
            fail(f"{where}'s healthcheck asks no port it publishes as http(s)://localhost:PORT/PATH: the gateway's"
                 " Uptime Kuma reads it there, and asks the published port at the same path")
    # An exact release names its version whole, major.minor.patch. A shorter
    # tag (alpine:3.25, gluetun:v3) is an alias that moves with each release.
    # A pulled image is pinned by its tag and by the digest of the index that
    # tag named when it was chosen, name:tag@sha256:<64 hex>: the tag says
    # which release, the digest that every host runs the same bytes of it.
    image = s.get("image", "")
    ref, _, digest = image.partition("@")
    tag = ref.rpartition(":")[2]
    if name in BUILT:
        context, args = BUILT[name]
        try:
            dockerfile = open(os.path.join(context, "Dockerfile"), encoding="utf-8").read()
        except OSError:
            dockerfile = ""
        up = re.search(r"(?m)^FROM\s+(\S+)\s+AS\s+upstream\s*$", dockerfile)
        base = up.group(1) if up else ""
        base_ref, _, base_digest = base.partition("@")
        if not re.match(r"^(ghcr\.io|docker\.io)/[^:@]+:[^:@]+$", base_ref) or \
                not re.search(EXACT, base_ref.rpartition(":")[2]) or \
                not re.fullmatch(r"sha256:[0-9a-f]{64}", base_digest):
            fail(f"{context}/Dockerfile's upstream stage is {base or 'missing'}, not an exact tag on an explicit registry"
                 " pinned by its digest")
        elif image != f"apps-{name}:{base_ref.rpartition(':')[2]}":
            fail(f"{where} image {image!r} is not apps-{name}:{base_ref.rpartition(':')[2]}, the release"
                 f" {context}/Dockerfile builds from")
        if s.get("pull_policy") != "never":
            fail(f"{where} may be pulled: apps-{name} is built here, and a registry's image of that name is no one's here")
        build = s.get("build") or {}
        if os.path.realpath(str(build.get("context") or "")) != os.path.realpath(context):
            fail(f"{where} is not built from {context}")
        for key, want in args.items():
            want = want.format(DOMAIN=os.environ.get("DOMAIN", ""))
            got = (build.get("args") or {}).get(key)
            if got != want:
                fail(f"{where} is built with {key}={got!r}, not {want!r}")
        for line in re.findall(r"(?m)^ADD\b.*$", dockerfile):
            # npm's registry, or one commit of googlefonts' Noto repositories
            # on GitHub's raw host, for BentoPDF's fonts.
            if not re.fullmatch(r"ADD\s+--checksum=sha256:[0-9a-f]{64}\s+(https://registry\.npmjs\.org/\S+\.tgz"
                                r"|https://raw\.githubusercontent\.com/googlefonts/noto-(cjk|fonts)/[0-9a-f]{40}/\S+)\s+/tmp/\S+",
                                line.strip()):
                fail(f"{context}/Dockerfile adds a file with no sha256 to check it against, or from elsewhere than npm's"
                     f" registry or one commit of googlefonts' Noto fonts: {line.strip()[:90]}")
    elif not re.match(r"^(ghcr\.io|docker\.io)/[^:@]+:[^:@]+$", ref) or not re.search(EXACT, tag) or \
            not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        fail(f"{where} image {image!r} is not an exact tag on an explicit registry, pinned by its digest")
    for p in s.get("ports") or []:
        if p.get("host_ip") != vm:
            fail(f"{where} publishes {p.get('published')} on {p.get('host_ip') or 'every address'}, not VM_APPS_HOST")
        if not re.fullmatch(r"[1-9][0-9]*", str(p.get("published") or "")):
            fail(f"{where} publishes its {p.get('target')} on {p.get('published') or 'a port Podman picks'}, which the"
                 " gateway cannot route to")
    # State in CONFIG_ROOT/<service> and nowhere else, which backup.sh
    # archives. Configuration from the repository, read-only.
    for v in s.get("volumes") or []:
        source, target, kind = v.get("source") or "", v.get("target"), v.get("type")
        if "docker.sock" in source or "podman.sock" in source:
            fail(f"{where} mounts a container engine's socket")
        elif kind == "volume":
            fail(f"{where} keeps {target} in a named volume, which backup.sh never archives")
        elif kind == "bind" and config_root and within(source, config_root):
            if not within(source, os.path.join(config_root, name)):
                fail(f"{where} mounts {shown(source)}: each service mounts its own tree in CONFIG_ROOT and nothing"
                     " else of it")
            elif os.path.normpath(source) not in dirs:
                fail(f"{where} mounts {shown(source)}, which apps_dirs in scripts/lib.sh does not list: host-prep.sh"
                     " would not make it, and Podman refuses a mount of nothing")
            mounted.add(os.path.normpath(source))
        elif kind == "bind" and within(os.path.realpath(source), os.path.realpath(os.path.join("config/static", name))):
            if not v.get("read_only"):
                fail(f"{where} mounts {shown(source)} writable: it could rewrite the repository's configuration for itself")
        elif kind != "tmpfs":
            fail(f"{where} mounts {shown(source) if source else kind} at {target}: nothing but its own tree in"
                 f" CONFIG_ROOT and its configuration from config/static/{name}")
    env = s.get("environment") or {}
    for key, (want, why) in PINS.get(name, {}).items():
        if env.get(key) != want:
            fail(f"{name}'s {key} is {repr(env[key]) if key in env else 'unset'}, not {want!r}: {why}")
    for key, why in ABSENT.get(name, {}).items():
        if key in env:
            fail(f"{name} sets {key}: {why}")
    for net, cfg in (s.get("networks") or {}).items():
        addr = (cfg or {}).get("ipv4_address")
        # An undeclared network has failed above, and has no range to hold it to.
        if addr and networks.get(net, {}).get("name") in declared:
            subnet, rng = declared[networks[net]["name"]][:2]
            a = ipaddress.ip_address(addr)
            if a not in subnet or a in rng:
                fail(f"{where} fixes {addr}, which is outside {subnet} or inside its dynamic range {rng}")
            if not re.search(r"(?<![\d.])%s(?![\d.])" % re.escape(addr), nft):
                fail(f"{where} has the fixed address {addr}, which the firewall never mentions")
for name, files in CONFIG_FILES.items():
    vols = (services.get(name) or {}).get("volumes") or []
    if name not in services:
        fail(f"CONFIG_FILES in validate.sh names {name}, which no stack declares")
        continue
    for path, target in files:
        if not any(v.get("target") == target and v.get("read_only") and
                   os.path.realpath(v.get("source") or "") == os.path.realpath(path) for v in vols):
            fail(f"{name} does not mount {path} read-only at {target}: the file validate.sh checks would not be the one"
                 " it reads")
for name in sorted(set(BUILT) - set(services)):
    fail(f"BUILT in validate.sh names {name}, which no stack declares")

# IT-Tools reads both files at its root as each browser opens it
# (tools-settings and tools.store in its assets at 2026.11.22): the currency
# rates from the same dataset's Cloudflare copy, the README's fallback, OCR
# languages from this VM, and the Short URL expander hidden, the one tool
# that sends what it fetches through a public CORS proxy, cors.outils-libre.org
# (short-urls-expander in its assets). Without them it would send each
# browser to jsDelivr for the first two, and that tool's URLs to a stranger's
# server. My IP's country data is served by the image itself (images/it-tools).
try:
    its = json.load(open("config/static/it-tools/tools-settings.json", encoding="utf-8"))
    itf = json.load(open("config/static/it-tools/tools-filter.json", encoding="utf-8"))
    hidden = re.compile(str(itf.get("excludeToolsFilterRegex") or "(?!)"))
except (OSError, ValueError, re.error) as exc:
    fail(f"IT-Tools' settings in config/static/it-tools do not read: {exc}")
else:
    rates = str((its.get("currency-converter") or {}).get("url") or "")
    langs = str((its.get("ocr-image") or {}).get("lang-url") or "")
    if not rates.startswith("https://") or "jsdelivr" in rates.lower():
        fail(f"IT-Tools' currency rates come from {rates or 'jsDelivr, its default'}: name the dataset's Cloudflare"
             " copy, https://latest.currency-api.pages.dev/")
    if not langs or re.match(r"(?i)[a-z][a-z0-9+.-]*:|//", langs):
        fail(f"IT-Tools' OCR languages come from {langs or 'jsDelivr, its default'}: name a path on this VM")
    if not hidden.search("/short-urls-expander"):
        fail("IT-Tools shows its Short URL expander, which sends what it fetches through cors.outils-libre.org:"
             " exclude ^/short-urls-expander$ in tools-filter.json")
    for tool in ("/my-ip", "/currency-converter", "/ocr-image"):
        if hidden.search(tool):
            fail(f"IT-Tools' tools-filter.json hides {tool}, which reaches no outside host it should not")
    if "jsdelivr" in json.dumps([its, itf]).lower():
        fail("IT-Tools' settings in config/static/it-tools name jsDelivr")
# A tree that only holds others, as the Omada controller's holds its data and
# its logs, is mounted through them.
for d in sorted(d for d in dirs - mounted if not any(m.startswith(d + os.sep) for m in mounted)):
    fail(f"apps_dirs in scripts/lib.sh lists {shown(d)}, which no service mounts")

# And the other way: an address the firewall keys an exception on, left behind
# by a service that is gone, would pass to the next service fixed at it. Taken
# from nft's own listing, where a prefix or a range is every address it holds.
# One that holds all of the container range, as the private set's
# 172.16.0.0/12 does, singles out no container. A raw payload match
# (@nh,96,32) lists as a bare integer and is not read.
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

fixed = {ipaddress.ip_address(cfg["ipv4_address"]) for s in services.values()
         for cfg in (s.get("networks") or {}).values() if (cfg or {}).get("ipv4_address")}
stray = set()
for shown_, lo, hi in spans(listed):
    if lo.version != 4:
        continue
    single = lo == hi
    lo, hi = max(lo, containers[0]), min(hi, containers[-1])
    if lo <= hi and (lo, hi) != (containers[0], containers[-1]):
        held = int(hi) - int(lo) + 1
        unfixed = held - sum(lo <= a <= hi for a in fixed)
        if unfixed:
            stray.add((shown_, single, unfixed, held))
for shown_, single, unfixed, held in sorted(stray):
    if single:
        fail(f"the firewall names {shown_}, which no service fixes: a service later given that address would inherit its exception")
    else:
        fail(f"the firewall names {shown_}, and no service fixes {unfixed} of the {held} addresses it holds: a service later given one would inherit its exception")

print("\n".join(out))
INVARIANTS
}
if [[ -s "${work}/real.json" || -s "${work}/all.json" ]]; then
  [[ -s "${work}/nft.json" ]] ||
    note "the firewall's order of drops and the addresses it names were NOT read from nft's own listing: nft could not load it in a scratch namespace"
  real="it did not resolve, so nothing in it was checked"
  alone="${real}"
  if [[ -s "${work}/real.json" ]]; then
    real="$(invariants "${work}/real.json")" || real="${real:+${real}${nl}}${stopped}"
  fi
  if [[ -s "${work}/all.json" ]]; then
    alone="$(invariants "${work}/all.json")" || alone="${alone:+${alone}${nl}}${stopped}"
  fi
  if [[ -z "${real}${alone}" ]]; then
    pass "invariants hold: networks and the firewall's hold on them, privileges, images, publishing, health checks, mounts and pinned settings"
  elif [[ "${real}" == "${alone}" ]]; then
    bad "invariants broken:"
    printf '%s\n' "${real}" | sed 's/^/      /'
  else
    [[ -z "${real}" ]] || { bad "invariants broken with COMPOSE_FILE:"; printf '%s\n' "${real}" | sed 's/^/      /'; }
    [[ -z "${alone}" ]] || { bad "invariants broken with compose.yaml alone:"; printf '%s\n' "${alone}" | sed 's/^/      /'; }
  fi
else
  bad "the resolved model is empty: the invariants were NOT checked"
fi

# --- what the gateway reads -------------------------------------------------
# The gateway's make validate holds its routes to this checkout's ports, and
# finds them in stacks/*.yaml as text, by the short form below: a port written
# any other way reads there as one this VM does not publish, and its route as
# one to nothing. Compared with what compose.yaml publishes, which is what the
# gateway routes to.
if [[ -s "${work}/all.json" ]]; then
  parity="$(python3 -I - "${work}/all.json" <<'PARITY'
import glob, json, re, sys
model = json.load(open(sys.argv[1]))
form = re.compile(r"(?m)^\s*-\s*[\"']?\$\{VM_APPS_HOST(?::\?[^}]*)?\}:(\d+):(\d+)")
written = {}
for stack in sorted(glob.glob("stacks/*.yaml")):
    for host, inner in form.findall(open(stack).read()):
        written.setdefault((int(host), int(inner)), stack)
# A port with no single number to it fails among the invariants above.
published = {(int(p["published"]), int(p["target"])): name
             for name, s in model.get("services", {}).items() for p in s.get("ports") or []
             if re.fullmatch(r"[0-9]+", str(p.get("published"))) and re.fullmatch(r"[0-9]+", str(p.get("target")))}
out = []
for (host, inner), name in sorted(published.items()):
    if (host, inner) not in written:
        out.append(f"FAIL {name} publishes {host}:{inner} in a form the gateway's make validate does not read. Write"
                   f" it in stacks/ as - ${{VM_APPS_HOST:?VM_APPS_HOST must be set in .env}}:{host}:{inner}")
for (host, inner), stack in sorted(written.items()):
    if (host, inner) not in published:
        out.append(f"FAIL {stack} reads to the gateway as publishing {host}:{inner}, and the stacks publish no such port")
if not out:
    out.append("OK every published port is written as the gateway reads it: "
               + ", ".join(f"{h} ({published[(h, i)]})" for h, i in sorted(published)))
print("\n".join(out))
PARITY
)" || parity+="${nl}FAIL the comparison with what the gateway reads stopped on the error above, so it was NOT made"
  report "the comparison with what the gateway reads" "${parity}"
else
  bad "compose.yaml did not resolve: what the gateway reads of the stack was NOT checked"
fi

# --- scripts ----------------------------------------------------------------
for f in scripts/*.sh; do
  if [[ "${f}" == */render.sh ]]; then
    sh -n "${f}" || bad "${f} does not parse as POSIX sh"
  else
    bash -n "${f}" || bad "${f} does not parse"
  fi
done
if command -v shellcheck >/dev/null; then
  # One process a script, as many at once as there are processors: run as one,
  # ShellCheck was this check's slowest part, and so takes half the time or less.
  if sc="$(printf '%s\0' scripts/*.sh | xargs -0 -P "$(nproc)" -n 1 shellcheck -x -S warning 2>&1)"; then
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
if [[ ! -f scripts/setup.sh || ! -f scripts/schedule.sh ]]; then
  bad "scripts/setup.sh or scripts/schedule.sh is missing, so whether each script is run was NOT checked"
else
  for f in scripts/*.sh; do
    base="$(basename "${f}")"
    # Matched in the shell, not by printf into grep -q: under pipefail, grep
    # leaving at its first match can cost printf a SIGPIPE, and the
    # pipeline then reads as no match, failing a sound tree now and then.
    [[ " ${outside[*]} " == *" ${base} "* ]] && continue
    grep -qF "${base}" scripts/setup.sh scripts/schedule.sh ||
      bad "${base} is neither a setup.sh step, a scheduled unit nor listed as run by hand"
  done
fi

if [[ ${fail} -eq 0 ]]; then
  echo "All checks passed."
else
  echo "Validation failed."
fi
exit "${fail}"
