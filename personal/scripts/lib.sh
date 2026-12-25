# shellcheck shell=bash
# Shared helpers for the host-side scripts. Sourced, never executed.

# Debian gives /usr/sbin, where nft and runuser are, to root's PATH alone,
# in a login and in a command ssh runs alike. Steps run as root find them
# through sudo's secure_path, and the operator's checks find them here.
case ":${PATH}:" in *:/usr/sbin:*) ;; *) PATH="${PATH}:/usr/sbin" ;; esac

# .env is a Compose env file, not a shell script. Sourcing it would execute
# anything it contains and expand a doubled '$$' into a process ID, so every
# script parses it literally through here: no quotes stripped, no '$'
# expanded, the value everything after the first '='. A line that is not
# KEY=value is skipped, which validate.sh fails. The gateway's scripts/lib.sh
# carries the same function without the test for '=', so it still exports a
# bare NAME line as NAME=NAME.
load_env() {
  local file="${1:?load_env needs a path}" line key value
  [[ -f "${file}" ]] || { echo "Missing ${file}: copy .env.example" >&2; exit 1; }
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^[[:space:]]*(#|$) ]] && continue
    [[ "${line}" == *=* ]] || continue
    key="${line%%=*}"
    value="${line#*=}"
    [[ "${key}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    export "${key}=${value}"
  done < "${file}"
}

# Sets KEY to VALUE in an env file, in place of its line or after the rest.
# The value reaches python through the environment, which /proc shows to this
# account and root alone, never as an argument, which every local account
# could read while python ran. The file is replaced whole by a rename, keeping
# its owner and mode, so a reader sees it before or after and never half
# written. A value holding a line break is refused: .env holds one a line.
#   env_put FILE KEY VALUE
env_put() {
  PUT_VALUE="$3" python3 -I - "$1" "$2" <<'PUT'
import os, re, sys
path, key = sys.argv[1:3]
value = os.environ["PUT_VALUE"]
if "\n" in value or "\r" in value:
    sys.exit("%s's value holds a line break, which .env cannot hold" % key)
st = os.stat(path)
with open(path, encoding="utf-8") as fh:
    text = fh.read()
line = key + "=" + value
text, n = re.subn(r"(?m)^" + re.escape(key) + r"=.*$", lambda m: line, text, count=1)
if not n:
    text = text.rstrip("\n") + "\n" + line + "\n"
part = "%s.%d.tmp" % (path, os.getpid())
fd = os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as fh:
    fh.write(text)
if os.geteuid() == 0:
    os.chown(part, st.st_uid, st.st_gid)
os.chmod(part, st.st_mode & 0o7777)
os.replace(part, path)
PUT
}

# Every substitution goes through scripts/render.sh, so firewall.sh and
# validate.sh cannot drift apart on what a variable means. Renders the named
# trees of config/templates into OUT. Exits non-zero when a template does not
# render, render.sh having said which and why. PERSONAL_PORTS, the ports the
# firewall admits the Pi to, comes from the stacks themselves.
#   render_trees ROOT OUT TREE...
render_trees() {
  local root="${1:?}" out="${2:?}" ports
  shift 2
  ports="$(published_ports)" || return 1
  RENDER_SRC="${root}/config/templates" RENDER_OUT="${out}" RENDER_TREES="$*" PERSONAL_PORTS="${ports}" \
    sh "${root}/scripts/render.sh"
}

# The stacks run rootless, as the account PUID names, in its own session:
# each service a unit Quadlet makes from the one tools/quadlet.py renders,
# its environment kept apart, and each unit with a network applying
# STACK_NETNS_NFT inside the account's network namespace as it starts
# (../tools/podman.sh).
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_PROJECT=personal STACK_ROOTLESS=1 STACK_ACCOUNT=personal STACK_ENV_DIR=/etc/selfhost-personal/env
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_NETNS_NFT=/etc/selfhost-personal/netns.nft
# The account's home, where its images and containers are kept: on the data
# disk where the VM has one (../tools/data-disk.sh).
# shellcheck disable=SC2034  # read by host-prep.sh and ../tools/data-disk.sh
STACK_HOME=/var/lib/selfhost-personal/podman
# shellcheck source=../../tools/podman.sh
source "${ROOT}/../tools/podman.sh" 2>/dev/null || {
  echo "tools/ is not checked out beside this directory, and the stacks run through it:" >&2
  echo "  git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}

# The TCP ports the stacks publish, comma-separated, from the model with
# COMPOSE_PROFILES as .env has it. Rootless Podman's published ports are the
# account's own listeners, so the Pi meets them in the input chain, and the
# firewall admits it to these and to nothing else.
published_ports() {
  python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --format json | python3 -I -c '
import json, sys
m = json.load(sys.stdin)
ports = sorted({int(p["published"]) for s in m["services"].values() for p in s.get("ports") or []
                if p.get("protocol", "tcp") == "tcp" and p.get("published")})
print(", ".join(map(str, ports)))'
}

# The address space of the stack's own networks, every PERSONAL_NETWORKS
# subnet inside it. One VM's kernel holds it, so it may repeat another VM's.
# 172.29.0.0/16 keeps it apart from the media VM's 172.30.0.0/16 all the
# same, so that an address read in a log or a rule says which VM it is. No LAN
# address may fall inside it: the account's namespace would route that
# address to a bridge rather than to the LAN.
# shellcheck disable=SC2034  # read by validate.sh
PERSONAL_RANGE=172.29.0.0/16

# The values render.sh writes into table inet personal as they stand, and nft
# -c takes a range or a second address where one belongs: another host
# admitted to every published port and to SSH, another resolver every
# container may reach. Their rules live here alone, so validate.sh, which
# fails each line printed, and firewall.sh and proxmox-firewall.sh, which
# refuse to render while there is one, cannot drift apart. Reads the
# environment load_env exported. Prints one reason per line, and nothing when
# all four hold.
firewall_values() {
  PERSONAL_RANGE="${PERSONAL_RANGE}" python3 - <<'FWPY'
import ipaddress, os, re
env, out = os.environ, []
container_range = ipaddress.ip_network(env["PERSONAL_RANGE"])
def address(name, value, shown):
    try:
        a = ipaddress.IPv4Address(value)
    except ValueError:
        out.append(f"{shown} is not an IPv4 address")
        return
    if a in container_range:
        out.append(f"{name} {a} is inside {container_range}, the stack's container networks")
    if not a.is_private:
        out.append(f"{name} {a} is not a private address")
    elif a.is_unspecified or a.is_loopback or a.is_link_local or a.is_reserved:
        out.append(f"{name} {a} is not a LAN host's address: it is unspecified, loopback, link-local or reserved")
if not re.fullmatch(r"[A-Za-z0-9_.-]{1,15}", env.get("LAN_IF", "")):
    out.append(f"LAN_IF={env.get('LAN_IF', '')!r} is not an interface name")
address("PI_LAN_IP", env.get("PI_LAN_IP", ""), f"PI_LAN_IP={env.get('PI_LAN_IP', '')!r}")
for s in env.get("DNS_SERVERS", "").split(","):
    address("DNS_SERVERS", s.strip(), f"DNS_SERVERS entry {s!r}")
try:
    admin = ipaddress.IPv4Network(env.get("ADMIN_SUBNET", ""), strict=True)
    if admin.prefixlen < 24:
        out.append(f"ADMIN_SUBNET {admin} is wider than a /24: SSH would be open to most of the LAN")
except ValueError:
    out.append(f"ADMIN_SUBNET={env.get('ADMIN_SUBNET', '')!r} is not an IPv4 network with its host bits clear")
print("\n".join(out))
FWPY
}

# The firewall Proxmox keeps around this VM, /etc/pve/firewall/<vmid>.fw on
# the host (docs/01-proxmox.md, section 6). The host enforces it at the VM's
# network device, where nothing the VM runs, root included, can rewrite it.
# The LAN this VM may open is the resolvers' 53 and the Pi's 443 and 3128,
# and the internet is the public IPv4 space, listed: Proxmox skips a rule it
# cannot parse, which then takes reach away and never grants it. An option it
# cannot parse falls back to its default, and policy_out's is ACCEPT, so the
# rules end in a drop each way as well as both policies saying so. IPv6 has
# no accept at all. Reads the environment load_env exported, once
# firewall_values passed. Prints the file on stdout, or the reason on stderr
# and fails on a value it cannot use.
proxmox_firewall() {
  python3 - <<'PVEFW'
import ipaddress, os, sys
env = os.environ
try:
    vm = ipaddress.IPv4Address(env.get("VM_PERSONAL_HOST", ""))
    pi = ipaddress.IPv4Address(env.get("PI_LAN_IP", ""))
    admin = ipaddress.IPv4Network(env.get("ADMIN_SUBNET", ""), strict=True)
    resolvers = [ipaddress.IPv4Address(s.strip()) for s in env.get("DNS_SERVERS", "").split(",") if s.strip()]
except ValueError as e:
    sys.exit(f"cannot render Proxmox's firewall for this VM: {e}")
if not resolvers:
    sys.exit("cannot render Proxmox's firewall for this VM: DNS_SERVERS is empty")
reserved = [ipaddress.ip_network(n) for n in ("0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
            "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4", "240.0.0.0/4")]
public = [ipaddress.ip_network("0.0.0.0/0")]
for r in reserved:
    public = [p for n in public
              for p in (n.address_exclude(r) if r.subnet_of(n) else () if n.subnet_of(r) else (n,))]
public = sorted(ipaddress.collapse_addresses(public))
dns = ",".join(map(str, resolvers))
lines = ["[OPTIONS]", "enable: 1", "dhcp: 0", "ipfilter: 1", "macfilter: 1", "ndp: 0", "radv: 0",
         "policy_in: DROP", "policy_out: DROP", "log_level_in: nolog", "log_level_out: info",
         "", "[IPSET ipfilter-net0]", str(vm),
         "", "[RULES]",
         f"IN ACCEPT -source {pi} # the Pi: Traefik, Uptime Kuma and SSH",
         f"IN ACCEPT -source {admin} -p tcp -dport 22 # SSH from the admin range",
         f"IN ACCEPT -source {admin} -p icmp # ping from the admin range",
         f"OUT ACCEPT -dest {dns} -p udp -dport 53 # DNS",
         f"OUT ACCEPT -dest {dns} -p tcp -dport 53 # DNS",
         f"OUT ACCEPT -dest {pi} -p tcp -dport 443 # Authentik through Traefik",
         f"OUT ACCEPT -dest {pi} -p tcp -dport 3128 # Squid, which refuses every destination at home"]
chunks = [public[i:i + 10] for i in range(0, len(public), 10)]
for n, chunk in enumerate(chunks, 1):
    lines.append(f"OUT ACCEPT -dest {','.join(map(str, chunk))} # the internet, {n} of {len(chunks)}")
lines += ["IN DROP # everything else, whatever policy_in says",
          "OUT DROP -log info # everything else, whatever policy_out says"]
print("\n".join(lines))
PVEFW
}

# Exits with a reason unless the script runs as root.
require_root() {
  [[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
}

# Refuses a BACKUP_DEST whose filesystem /etc/fstab mounts and is not mounted
# now. Its disk missing at boot, nofail leaves the empty directory beneath it,
# on the OS disk: the timer's archives would fill that disk, and a drill or a
# restore would find none there (../tools/data-disk.sh).
require_backup_dest() {
  local target
  while read -r target; do
    [[ "${target}" == /* && "${target}" != / && "${BACKUP_DEST%/}/" == "${target%/}/"* ]] || continue
    mountpoint -q "${target}" ||
      { echo "${target}, where /etc/fstab mounts BACKUP_DEST's filesystem, is not mounted. Nothing was done: make storage mounts it." >&2; exit 1; }
  done < <(findmnt -s -n -l -o TARGET 2>/dev/null)
  return 0
}

# One backup, drill or restore at a time, and what a run killed outright left
# in BACKUP_DEST removed once the lock is held. Each makes its working files
# there, a backup its .staging-* and personal-*.tar.gz.partial and a drill or
# a restore its .unpack-*, and removes them in an EXIT trap, which a run ended
# by SIGKILL or a power cut never reaches. The lock is held while any process
# that inherited it runs, a tar outliving its killed script included, so a
# file found while holding it is no live run's. Under /run, at 0700, where
# only root can make anything: an account that could open the file could
# hold the lock. Waits up to $1 minutes for the run that holds it. 0 refuses
# at once. Holds the lock on file descriptor 8 until the caller exits.
#   backup_lock MINUTES
backup_lock() {
  local minutes="$1" dir=/run/selfhost-personal f why
  local -a left
  install -d -m 0700 "${dir}" 2>/dev/null ||
    { echo "Cannot create ${dir} for the lock a backup, a drill and a restore share. Nothing was written." >&2; exit 1; }
  exec 8>"${dir}/backup.lock"
  if ! flock -n 8; then
    (( minutes > 0 )) ||
      { echo "A backup, a drill or another restore holds ${dir}/backup.lock. Try again once it has finished." >&2; exit 1; }
    echo "A backup, a drill or a restore holds ${dir}/backup.lock. Waiting up to ${minutes} minutes for it to finish."
    flock -w $(( minutes * 60 )) 8 ||
      { echo "${dir}/backup.lock is still held after ${minutes} minutes. Nothing was written." >&2; exit 1; }
  fi
  [[ -d "${BACKUP_DEST}" ]] || return 0
  mapfile -d '' -t left < <(find "${BACKUP_DEST}" -mindepth 1 -maxdepth 1 \
    \( -name '.staging-*' -o -name 'personal-*.tar.gz.partial' -o -name '.unpack-*' \) -printf '%f\0')
  for f in "${left[@]}"; do
    why="left by a run killed outright"
    [[ ! -L "${BACKUP_DEST}/${f}" ]] || why="a link, removed as one: no run makes a link there"
    rm -rf -- "${BACKUP_DEST:?}/${f}"
    echo "swept ${f}, ${why}"
  done
}

# The declared networks: name | subnet | dynamic range | internal | bridge |
# icc. Each is made in the account's Podman, so its bridge is in the
# account's network namespace, not the VM's.
#
# The bridge name is pinned because the table inside that namespace
# (config/templates/nftables/personal-netns.nft.tmpl) accepts and drops
# container traffic by interface name, and Podman's own podman<n> follows the
# order networks are made in. The dynamic range leaves the bottom of each
# subnet for fixed addresses, so no container Podman addresses itself can
# inherit one (PERSONAL_FIXED and PERSONAL_NAMED below). Names stay under 15
# characters, the kernel's limit: personal-ingress would be 16, hence the
# pers- prefix.
#
# None has a name service of its own. Podman's, aardvark-dns, would answer
# every lookup itself, from its own address, where the firewall cannot tell
# one container's from another's, and on an internal network it answers
# every name outside it as one that does not exist, Nametag's mail server and
# Ghostfolio's quotes among them. So each container asks DNS_SERVERS from its
# own address, which the namespace's table admits per network and address,
# and an app finds its backend by the backend's fixed address, named in its
# extra_hosts (PERSONAL_NAMED below).
#
# icc false is for the two networks that reach out of the VM, where nothing
# needs its neighbour: each container there talks to the Pi, the internet or
# its own backend network, never to the next app. Wallos serves php-fpm on
# 9000 to anything beside it, and a compromised linkding would otherwise be
# one hop from it. Podman has no such option, so the namespace's table drops
# the bridge's traffic to itself. The internal networks keep icc on: each
# joins an app to its own database or to the job that reads it.
#
# validate.sh compares this list with the stacks, with each network Podman
# holds and with both firewall templates. smoke.sh probes each by its class.
# shellcheck disable=SC2034  # read by every script that sources this file
PERSONAL_NETWORKS=(
  "personal_direct|172.29.1.0/24|172.29.1.128/25|false|pers-direct|false"
  "personal_ingress|172.29.2.0/24|172.29.2.128/25|false|pers-ingress|false"
  "personal_apps|172.29.3.0/24|172.29.3.128/25|true|pers-apps|true"
  "personal_folio|172.29.4.0/24|172.29.4.128/25|true|pers-folio|true"
  "personal_gym|172.29.6.0/24|172.29.6.128/25|true|pers-gym|true"
  "personal_inbox|172.29.7.0/24|172.29.7.128/25|true|pers-inbox|true"
  "personal_circle|172.29.8.0/24|172.29.8.128/25|true|pers-circle|true"
  "personal_nutrition|172.29.9.0/24|172.29.9.128/25|true|pers-nutrition|true"
)

# The fixed addresses: service | network | address. Each is below its
# network's dynamic range, set by the service's ipv4_address, and named in
# config/templates/nftables/personal.nft.tmpl, where it keys an exception no
# other container may inherit:
#   actual, linkding, wallos, ghostfolio,  their single sign-on, the code
#   opengym-api                            exchange with Authentik on the
#                                          Pi's 443
#   nametag                                its single sign-on, and its mail:
#                                          SMTP submission on 465 and 587
#                                          and the DNS to find the server
#   opennutrition                          openGym's server on its port,
#                                          and nothing else on personal_gym
#   inbox-zero                             Ollama, the media VM's model,
#                                          through Traefik on the Pi's 443
# validate.sh ties this list to the stacks and to the namespace's template
# both ways. An address the template names that no service fixes is an
# exception waiting for whichever container gets it next.
# shellcheck disable=SC2034  # read by validate.sh and smoke.sh
PERSONAL_FIXED=(
  "actual|personal_ingress|172.29.2.10"
  "linkding|personal_direct|172.29.1.11"
  "wallos|personal_direct|172.29.1.12"
  "ghostfolio|personal_direct|172.29.1.13"
  "nametag|personal_ingress|172.29.2.16"
  "opengym-api|personal_ingress|172.29.2.17"
  "opennutrition|personal_gym|172.29.6.11"
  "inbox-zero|personal_direct|172.29.1.14"
)

# The backends, fixed below their networks' dynamic ranges so that each app
# finds its own by address, with no name service: service | network |
# address. Each app that uses one names it in its extra_hosts, as the stack
# names it. They key no exception in the firewall, which names none of them.
# validate.sh ties this list to the stacks, and each extra_hosts entry to it.
# shellcheck disable=SC2034  # read by validate.sh
PERSONAL_NAMED=(
  "actual|personal_apps|172.29.3.10"
  "ghostfolio-db|personal_folio|172.29.4.10"
  "ghostfolio-cache|personal_folio|172.29.4.11"
  "opengym-api|personal_gym|172.29.6.10"
  "inbox-zero-db|personal_inbox|172.29.7.10"
  "inbox-zero-cache|personal_inbox|172.29.7.11"
  "inbox-zero-kv|personal_inbox|172.29.7.12"
  "inbox-zero|personal_inbox|172.29.7.13"
  "nametag-db|personal_circle|172.29.8.10"
  "opennutrition-db|personal_nutrition|172.29.9.10"
)

# Every Compose profile a service carries. validate.sh refuses any other name
# in COMPOSE_PROFILES, where a typo starts nothing and says nothing, and holds
# the invariants to the model with all of these on.
# shellcheck disable=SC2034  # read by validate.sh
KNOWN_PROFILES="gym inbox circle nutrition bills jobs"

# The profiles whose services are never started by `up`: each is a one-shot
# that scripts/household.sh and its timer run once each time, as the
# account, with tools/podman.sh's stack_run. validate.sh refuses one in
# COMPOSE_PROFILES, where `up` would render the job a unit of its own, start
# it with no subcommand, and wait in vain for it to stay up.
# shellcheck disable=SC2034  # read by validate.sh
RUN_ONLY_PROFILES="jobs"

# The databases backup.sh dumps rather than tars, and restore.sh and its
# drill load: container | engine | user | database | dump name | profile.
# A database server whose profile is on, or that has none, and that is not
# running fails the backup: its data directory is excluded from the archive,
# so the archive would hold nothing of it. Postgres trusts its own socket,
# so no password reaches a command line on the host.
# shellcheck disable=SC2034  # read by backup.sh and restore.sh
PERSONAL_DATABASES=(
  "personal-ghostfolio-db|postgres|ghostfolio|ghostfolio|ghostfolio|"
  "personal-inbox-zero-db|postgres|inboxzero|inboxzero|inbox-zero|inbox"
  "personal-nametag-db|postgres|nametag|nametag|nametag|circle"
  "personal-opennutrition-db|postgres|opennutrition|opennutrition|opennutrition|nutrition"
)

# The trees every container expects to find, owned by PUID:PGID. Podman
# refuses a bind-mount source that does not exist, so host-prep.sh makes
# each. Each database's data directory is here too:
# it is dumped, never archived, so after a restore only host-prep.sh makes it
# again, and a database running as PUID cannot initialise one root owns.
# Prints one absolute path per line, a parent before what it holds. Inbox
# Zero's, Nametag's and openNutrition's only while each one's profile is on:
# an install of its own makes nothing while it is off. validate.sh asks with
# every profile on.
personal_dirs() {
  local app
  for app in actual ghostfolio-db wallos opengym household household/feeds household/calendar; do
    printf '%s\n' "${CONFIG_ROOT}/${app}"
  done
  if profile_on inbox; then printf '%s\n' "${CONFIG_ROOT}/inbox-zero-db"; fi
  if profile_on circle; then
    printf '%s\n' "${CONFIG_ROOT}/nametag" "${CONFIG_ROOT}/nametag/photos" "${CONFIG_ROOT}/nametag-db"
  fi
  if profile_on nutrition; then
    printf '%s\n' "${CONFIG_ROOT}/opennutrition" "${CONFIG_ROOT}/opennutrition/uploads" "${CONFIG_ROOT}/opennutrition-db"
  fi
}

# The trees a container writes as an account other than the one it runs
# as, so as an ID other than PUID:PGID on the VM: dir under CONFIG_ROOT |
# uid:gid as the container sees them. Kept apart from personal_dirs, whose
# owner a restore and host-prep.sh impose, because handing these to PUID
# would lock their container out of its own state:
#   linkding   runs as root, which rootless Podman makes the stack's account
#              outside the container, and its bootstrap chowns its data to
#              www-data (33) at every start, as which uWSGI and the task
#              worker then write. The image reads no PUID (bootstrap.sh at
#              1.47.0), and its 33 is the account's subordinate ID 32 above
#              its first on the VM (tools/podman.sh, stack_mapped_id)
#   wallos/db and wallos/logos
#              Wallos runs as root the same way, and its startup.sh chowns
#              both to www-data at every start, as which PHP then writes. It
#              would renumber www-data to a PUID, which the stack leaves out:
#              www-data keeps its image's 82 (startup.sh at 6.2.0)
# host-prep.sh creates each at 0750 with the VM's owner, a parent before
# what it holds. A restore puts every file back with the owner it was
# archived with (tar --same-owner, and OWNERS for the SQLite snapshots),
# never a chown to PUID, then runs host-prep.sh, which puts each of these
# tops back.
# shellcheck disable=SC2034  # read by host-prep.sh and validate.sh
PERSONAL_IMAGE_OWNED=(
  "linkding|33:33"
  "wallos/db|82:82"
  "wallos/logos|82:82"
)

# Whether a Compose profile is in COMPOSE_PROFILES, as Compose would read it.
# validate.sh allows the variable to be absent, which means none.
#   profile_on NAME
profile_on() {
  local profiles="${COMPOSE_PROFILES:-}"
  [[ ",${profiles// /}," == *",${1:?},"* ]]
}

# COMPOSE_PROFILES with one profile added at the end (+NAME) or taken out
# (-NAME), the rest kept in their order: what make inbox, make circle and
# make nutrition write to .env.
#   profiles_with +NAME|-NAME
profiles_with() {
  python3 -I - "${1:?+NAME or -NAME}" "${COMPOSE_PROFILES:-}" <<'PROFILES'
import sys
want, have = sys.argv[1], [p.strip() for p in sys.argv[2].split(",") if p.strip()]
name = want[1:]
have = [p for p in have if p != name] + ([name] if want.startswith("+") else [])
print(",".join(have))
PROFILES
}

# setup.sh's reload, for a script that has more to say once it is through. A 3
# is a reload that went on without what it has named, so the rest is still said,
# and the caller ends with that status.
reloaded=0
setup_reload() {
  "${ROOT}/scripts/setup.sh" --reload || reloaded=$?
  (( reloaded == 0 || reloaded == 3 )) || exit "${reloaded}"
}
