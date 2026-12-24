# shellcheck shell=bash
# Shared helpers for the host-side scripts. Sourced, never executed. The
# apps VM's, less what this VM has none of: an account for containers, data
# trees, declared networks and backups.

# Debian gives /usr/sbin, where nft and runuser are, to root's PATH alone,
# in a login and in a command ssh runs alike. Steps run as root find them
# through sudo's secure_path, and the operator's checks find them here.
case ":${PATH}:" in *:/usr/sbin:*) ;; *) PATH="${PATH}:/usr/sbin" ;; esac

# .env is a Compose env file, not a shell script. Sourcing it would execute
# anything it contains and expand a doubled '$$' into a process ID, so every
# script parses it literally through here, as each VM's lib.sh does.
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

# Every substitution goes through scripts/render.sh, so firewall.sh and
# validate.sh cannot drift apart on what a variable means.
render_trees() {
  local root="${1:?}" out="${2:?}"
  shift 2
  RENDER_SRC="${root}/config/templates" RENDER_OUT="${out}" RENDER_TREES="$*" \
    STACK_UID="${STACK_UID}" sh "${root}/scripts/render.sh"
}

# The stack runs rootless, as the account renovate in its own session, its
# units where Quadlet reads them and its environment kept apart
# (../tools/podman.sh). Its UID and GID are fixed, 2000 as the apps and
# personal VMs' accounts are by default, because the firewall polices the
# account's sockets by UID: nft refuses a name it cannot resolve, so a
# table that named it would not load before the account existed, nor parse
# anywhere else.
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_PROJECT=renovate STACK_ROOTLESS=1 STACK_ACCOUNT=renovate STACK_ENV_DIR=/etc/selfhost-renovate/env
STACK_UID=2000
# shellcheck source=../../tools/podman.sh
source "${ROOT}/../tools/podman.sh" 2>/dev/null || {
  echo "tools/ is not checked out beside this directory, and the stacks run through it:" >&2
  echo "  git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}

# The values render.sh writes into table inet renovate as they stand, and nft
# -c takes a range or a second address where one belongs. Their rules live
# here alone, so validate.sh, which fails each line printed, and firewall.sh
# and proxmox-firewall.sh, which refuse to render while there is one, cannot
# drift apart. Reads the environment load_env exported. Prints nothing when
# all hold. The apps VM's, less its networks.
firewall_values() {
  python3 - <<'FWPY'
import ipaddress, os, re
env, out = os.environ, []
def address(name, value, shown):
    try:
        a = ipaddress.IPv4Address(value)
    except ValueError:
        out.append(f"{shown} is not an IPv4 address")
        return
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
# the host (docs/01-proxmox.md, section 5), enforced at the VM's network
# device, where nothing the VM runs, root included, can rewrite it. The other
# VMs' file, with this VM's values: the Pi's SSH and the admin range's SSH
# and ping in. DNS to the resolvers, the Pi's 443 and its Squid, and the
# public IPv4 space, listed, out. Nothing here answers the Pi's Traefik or
# its Uptime Kuma, so the Pi is let in for SSH alone. Proxmox skips a rule it
# cannot parse, which then takes reach away and never grants it, and an
# option it cannot parse falls back to its default, policy_out's ACCEPT, so
# the rules end in a drop each way as well. IPv6 has no accept at all. Reads
# the environment load_env exported, once firewall_values passed. Prints the
# reason and fails on a value it cannot use.
proxmox_firewall() {
  python3 - <<'PVEFW'
import ipaddress, os, sys
env = os.environ
try:
    vm = ipaddress.IPv4Address(env.get("VM_RENOVATE_HOST", ""))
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
         f"IN ACCEPT -source {pi} -p tcp -dport 22 # SSH from the Pi",
         f"IN ACCEPT -source {admin} -p tcp -dport 22 # SSH from the admin range",
         f"IN ACCEPT -source {admin} -p icmp # ping from the admin range",
         f"OUT ACCEPT -dest {dns} -p udp -dport 53 # DNS",
         f"OUT ACCEPT -dest {dns} -p tcp -dport 53 # DNS",
         f"OUT ACCEPT -dest {pi} -p tcp -dport 443 # the Pi's Traefik, the control beside smoke.sh's canary on 80",
         f"OUT ACCEPT -dest {pi} -p tcp -dport 3128 # Squid, which refuses every destination at home"]
chunks = [public[i:i + 10] for i in range(0, len(public), 10)]
for n, chunk in enumerate(chunks, 1):
    lines.append(f"OUT ACCEPT -dest {','.join(map(str, chunk))} # the internet, {n} of {len(chunks)}")
lines += ["IN DROP # everything else, whatever policy_in says",
          "OUT DROP -log info # everything else, whatever policy_out says"]
print("\n".join(lines))
PVEFW
}

require_root() {
  [[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
}

# The one schedule this VM keeps, in the zone renovate.json5 reads its own
# schedule in: Monday 04:47 in Sydney, in either season, inside the first six
# hours of Monday that renovate.json5 gives the week's digest refresh, so
# that each week's run proposes it. schedule.sh installs it. validate.sh
# holds it to renovate.json5's timezone and digest schedule.
# shellcheck disable=SC2034  # read by schedule.sh and validate.sh
RENOVATE_RUN_AT="Mon *-*-* 04:47:00 Australia/Sydney"

# The weekly scan of the estate's images, an hour after the run and in its
# zone, past the 45 minutes a run may take and the 15 its job may wait for
# what it needs first, so that the two never hold the VM's memory at once.
# schedule.sh installs it, and orders it after the run as well. validate.sh
# holds it an hour after the run, on the same day, in the same zone.
# shellcheck disable=SC2034  # read by schedule.sh and validate.sh
RENOVATE_SCAN_AT="Mon *-*-* 05:47:00 Australia/Sydney"

# What a scan needs free while it runs: Trivy's two databases as they are
# fetched, the Java index first, at their peak of 3.5 GiB, the files it
# unpacks an image's layers into, under 250 MiB, and room to spare
# (docs/records.md).
SCAN_ROOM=$(( 9 * 1024 * 1024 * 1024 / 2 ))

# Whether the filesystem that holds the account's images and volumes has
# room for a scan: SCAN_ROOM free, and SCAN_ROOM more still under the share
# HEALTH_DISK_PCT lets it fill, read as tools/host-health.sh reads it, so
# that a scan neither fills the disk nor sets the resources check off. Prints
# why not, and fails, when it has not. Reads the environment load_env
# exported.
scan_room() {
  local home used avail mount limit pair
  local -a spec
  home="$(getent passwd "${STACK_ACCOUNT}" | cut -d: -f6)"
  read -r used avail mount < <(df -B1 --output=used,avail,target "${home:-/}" 2>/dev/null | tail -n1)
  if [[ ! "${used}" =~ ^[0-9]+$ || ! "${avail}" =~ ^[0-9]+$ ]]; then
    echo "the space free where ${STACK_ACCOUNT} keeps its images could not be read"
    return 1
  fi
  read -r -a spec <<<"${HEALTH_DISK_PCT:-}"
  limit="${spec[0]:-85}"
  for pair in "${spec[@]:1}"; do
    [[ "${pair}" == "${mount}="* ]] && limit="${pair#*=}"
  done
  if (( avail < SCAN_ROOM || (used + SCAN_ROOM) * 100 > limit * (used + avail) )); then
    echo "${mount} has $(( avail / 1048576 )) MiB free, and a scan needs $(( SCAN_ROOM / 1048576 )) MiB there without passing the ${limit}% the resources check allows: give the VM the disk docs/01-proxmox.md, section 2, sizes"
    return 1
  fi
}

# A title and a message to ALERT_URL, as ntfy takes them. The URL goes in on
# curl's standard input, never in an argument: an ntfy topic is the
# credential, and every local account can read an argument from
# /proc/<pid>/cmdline while curl runs. -f fails only 400 and above, and a
# redirect, which curl does not follow here, delivered nothing, so anything
# but 2xx fails, saying so.
send_alert() {
  local code
  code="$(printf 'url = "%s"\n' "${ALERT_URL:?}" |
    curl -K - -fsS -m 20 -o /dev/null -w '%{http_code}' \
      -H "Title: $1" -H "Tags: warning" --data-raw "$2")" || return 1
  [[ "${code}" == 2?? ]] || { echo "ALERT_URL answered ${code}: the alert was not delivered." >&2; return 1; }
}

# Renovate's GitHub token as GitHub writes one: a fine-grained token, the
# kind renovate.yml's comment and docs/02-install.md ask for, or a classic
# one, which reaches every repository its account can. The letters after the
# prefix are not checked here. smoke.sh asks GitHub whether it is accepted.
# shellcheck disable=SC2034  # read by validate.sh and smoke.sh
RENOVATE_TOKEN_FORM='^(github_pat_|ghp_)[A-Za-z0-9_-]{8,}$'

# The repository's name as GitHub gives it now, asked of the API at $1 with
# the token in a header on curl's standard input, never on its command line.
# Nothing should GitHub not answer or not know it. A renamed repository's old
# name answers 301, to the repository's number, which curl follows here.
repository_now() {
  printf 'header = "Authorization: Bearer %s"\n' "${RENOVATE_TOKEN}" |
    curl -K - -sSL -m 20 -H 'Accept: application/vnd.github+json' \
      -H 'X-GitHub-Api-Version: 2022-11-28' "$1/repos/${RENOVATE_REPOSITORY}" 2>/dev/null |
    python3 -I -c 'import json, re, sys
name = json.load(sys.stdin).get("full_name") or ""
if re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", name):
    print(name)' 2>/dev/null || true
}

# Renovate stops at a renamed repository's old name, and the scan would take
# GitHub's answer that it moved for its list. So a run, a refresh and a scan
# go on under the name GitHub gives now, and say so, while smoke.sh fails
# until .env names it: the old name redirects only until another repository
# takes it.
follow_rename() {
  local now
  now="$(repository_now "$1")"
  if [[ -n "${now}" && "${now,,}" != "${RENOVATE_REPOSITORY,,}" ]]; then
    echo "GitHub has renamed ${RENOVATE_REPOSITORY} to ${now}, which this follows: set RENOVATE_REPOSITORY=${now} in .env." >&2
    RENOVATE_REPOSITORY="${now}"
  fi
}
