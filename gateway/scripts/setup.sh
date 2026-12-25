#!/usr/bin/env bash
# The gateway's install order, in one place.
#
# Bringing this deployment up means running six things in an order that
# matters: the bouncer cannot register before the LAPI is published, keepalived
# cannot hear the standby before the firewall admits VRRP, the schedule needs
# the volumes to exist, and the firewall must not be applied before there is
# something to protect. That order used to live only in docs/01-install.md,
# where it could drift from the scripts it describes.
#
# Every step is idempotent and re-runnable. Run the whole thing, or one step:
#
#   ./scripts/setup.sh                 all steps, in order
#   ./scripts/setup.sh --list          what the steps are
#   ./scripts/setup.sh --only stack    just one
#   ./scripts/setup.sh --from bouncer  that step and everything after it
#   ./scripts/setup.sh --dry-run       print what would run, change nothing
#   ./scripts/setup.sh --reload        apply a changed .env to a running install
#   ./scripts/setup.sh --reload --renumber
#                                      and move wg-easy's peers to WG_SUBNET
#
# A reload is the same order with the install-only steps left out: it never
# makes .env, though the sso and ntfy steps fill the keys it lacks. It skips
# the questions of the registry and agekey steps, the preflight, the accounts'
# new passwords, the Proxmox host's own setup, the VMs and the blocklists,
# though not the robot vacuum's AdGuard rules, which follow .env, and runs the
# firewall step only when what it would install differs from what is loaded.
# Changing a value after the install is otherwise the same as installing it.
#
# Steps needing root call sudo themselves, so run this as the user who owns
# the checkout rather than as root.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/trusted-admin.sh
source "${ROOT}/scripts/trusted-admin.sh"
# shellcheck source=../tools/progress.sh
source "${ROOT}/../tools/progress.sh" ||
  { echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2; exit 1; }

# name|needs root|description
STEPS=(
  "packages|yes|Podman and Debian's other packages at their floors (../tools/host-packages.sh)"
  "env|no|Create .env: its secrets generated, its LAN and zone read from this host, and on a terminal the rest asked for, the Proxmox host's address among them"
  "sso|no|Each VM's seed, and every OpenID client's secret derived from it, where .env holds none (../tools/sso-secret.py)"
  "ntfy|no|The Pi's ntfy: its two passwords where .env holds none, and ALERT_URL and HOUSEHOLD_ALERT_URL pointed at it where each is empty (scripts/ntfy-setup.sh)"
  "registry|no|GHCR_USER and GHCR_TOKEN, which every host pulls the estate's images with, asked on a terminal and checked with GitHub, or kept unless the token has changed. The packages are public, so Enter pulls them without one (../tools/images.sh)"
  "agekey|no|BACKUP_AGE_RECIPIENT, which every host's backups are encrypted to, asked on a terminal while .env holds none, or its key pair made and the private half shown once (scripts/age-key.sh)"
  "preflight|no|Check the tools, a 64-bit host, and that .env is private and describes this LAN"
  "validate|no|Check .env and what it makes, printing only what fails (scripts/validate.sh --install)"
  "host|yes|Networks, volumes, sysctls, Podman's settings and socket, the OS baseline (scripts/host-prep.sh)"
  "stack|yes|Start the containers, and restart any still running on an older render or config/static file"
  "adguard|yes|Complete AdGuard's setup wizard from this host, and hold its upstream, rate limit, cache, rewrite and look (scripts/adguard-setup.sh)"
  "authentik|yes|Converge Authentik on its blueprints: every route's access, Jellyfin's client, invitations (scripts/authentik-blueprints.sh)"
  "monitors|yes|Converge Uptime Kuma on its declared monitors, status page and alert channel (scripts/uptime-kuma.sh)"
  "vpn|yes|Keep wg-easy's host, port, DNS, masquerade device and keepalive to .env, its routing table off and WG_HOST's A record DNS-only while the DDNS updater keeps it (scripts/wg-easy-config.sh and scripts/wg-record.py)"
  "firewall|yes|VLAN and default-drop policy, auto-reverting (scripts/dmz-setup.sh)"
  "bouncer|yes|CrowdSec decisions enforced in nftables (scripts/bouncer-setup.sh)"
  "crowdsec|yes|CrowdSec registered with the Central API, sending no alert context or bans by hand, and never banning the allowlist's ranges (scripts/crowdsec-setup.sh)"
  "failover|yes|Floating DNS address and standby hand-off, when configured (scripts/failover-setup.sh)"
  "heartbeat|no|The heartbeat's check on healthchecks.io, made from HEALTHCHECKS_API_KEY while HEARTBEAT_URL is empty (../tools/healthchecks.py)"
  "schedule|yes|Log rotation, pruning, backup and its off-box copy, drill, daily smoke test, the dashboard's CrowdSec and updates summaries, host health, Unbound's recursion probe, standby sync, heartbeat, geoblock list, weekly reboot (scripts/schedule.sh)"
  "filters|no|Apply the default AdGuard blocklists, the topics ADGUARD_BLOCK names, and the rules for the robot vacuum, the television, the Quest, the work network and the media VM (scripts/adguard-filters.sh)"
  "email|no|The email aliases on Cloudflare Email Routing while EMAIL_ALIAS_DOMAIN is set: routing on, EMAIL_FORWARD_TO their mailbox, the catch-all and the gateway's own addresses, and while EMAIL_SEND_FROM is set Email Sending and each member's address a destination (../tools/email-aliases.py)"
  "accounts|yes|wg-easy's TOTP and akadmin's new password, each offered on a terminal while a password .env or a container's environment holds opens the account (scripts/wg-easy-totp.sh and scripts/authentik-password.sh)"
  "proxmox|no|The Proxmox host's own setup over SSH, offered on a terminal while PROXMOX_HOST is set: this account's key put there, then what make proxmox-host runs (scripts/proxmox-ssh.sh)"
  "vms|no|The LAN VMs, offered on a terminal once root on the Proxmox host takes this account's key: each made there and installed from here, with what only the operator knows asked first, as make proxmox-vm does (scripts/vm-install.sh)"
)

DRY_RUN=0
ONLY=""
FROM=""
RELOAD=0
RENUMBER=0

usage() { sed -n '2,/^[^#]/p' "$0" | sed '$d' | sed 's/^# \?//'; }

list_steps() {
  printf '%-10s %-5s %s\n' STEP ROOT DESCRIPTION
  local entry name root desc
  for entry in "${STEPS[@]}"; do
    IFS='|' read -r name root desc <<<"${entry}"
    printf '%-10s %-5s %s\n' "${name}" "${root}" "${desc}"
  done
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --reload) RELOAD=1 ;;
    --renumber) RENUMBER=1 ;;
    --only) ONLY="${2:?--only needs a step name}"; shift ;;
    --from) FROM="${2:?--from needs a step name}"; shift ;;
    --list) list_steps; exit 0 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
  shift
done

# A loop, not a pipe into 'grep -q': under pipefail grep's early exit could
# fail the writer with SIGPIPE, rejecting a real step about once in a thousand.
is_step() { local e; for e in "${STEPS[@]}"; do [[ "${e%%|*}" == "$1" ]] && return 0; done; return 1; }
if [[ -n "${ONLY}" ]] && ! is_step "${ONLY}"; then
  echo "No such step: ${ONLY}" >&2; list_steps >&2; exit 1
fi
if [[ -n "${FROM}" ]] && ! is_step "${FROM}"; then
  echo "No such step: ${FROM}" >&2; list_steps >&2; exit 1
fi

# What a stopped or failed run says to resume with. It keeps this run's flags,
# so following it after a dry run is another dry run, not the real install.
RESUME="./scripts/setup.sh"
[[ ${RELOAD} -eq 1 ]] && RESUME+=" --reload"
[[ ${RENUMBER} -eq 1 ]] && RESUME+=" --renumber"
[[ ${DRY_RUN} -eq 1 ]] && RESUME+=" --dry-run"
resume_at() {
  if [[ -n "${ONLY}" ]]; then echo "${RESUME} --only $1"; else echo "${RESUME} --from $1"; fi
}

skip() { printf '    skipped: %s\n' "$1"; }

# Root steps escalate individually rather than the whole script running as
# root, so .env and the checkout stay the user's who owns them. The stack is
# root's Podman, run by systemd (../tools/stack.sh).
as_root() {
  if [[ $EUID -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null; then
    sudo "$@"
  else
    echo "This step needs root and sudo is not installed. Re-run as root." >&2
    return 1
  fi
}

run() {
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would run: %s\n' "$*"
    return 0
  fi
  "$@"
}

# --- steps ------------------------------------------------------------------

# First: the env step asks Podman for an earlier install's volumes, and every
# step after it runs something this installs. A changed pin moves at the next
# make reload (../tools/host-packages.txt).
step_packages() {
  local tool
  tool="$(cd "${ROOT}/.." && pwd)/tools/host-packages.sh"
  if [[ ! -x "${tool}" ]]; then
    echo "    tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2
    return 1
  fi
  run as_root "${tool}" "${ROOT}"
}

# The values only the operator knows. The env step asks for each on a
# terminal and checks it as validate.sh would, so a typo is asked again here
# rather than failing the validate step.
OPERATOR_KEYS=(DOMAIN ACME_EMAIL CF_DNS_API_TOKEN WG_HOST SECURITY_CONTACT)
LAN_LEFT=0

on_terminal() { [[ -t 0 && -t 1 ]]; }

# A key's value as the stacks and scripts read it: its last line.
env_value() { grep -E "^${1}=" "${2:-.env}" 2>/dev/null | tail -n 1 | cut -d= -f2-; }

# As validate.sh's looks_placeholder: a reserved name, whole or a parent.
placeholder() {
  [[ "${1,,}" =~ (^|[.@])example\.(com|net|org)$ ]] && return 0
  case "${1,,}" in *generate-with*|*replace-with*|*cloudflare-scoped-token*) return 0 ;; esac
  return 1
}

# The operator's keys still empty, a placeholder or as the example ships them.
env_unset() {
  local key value left=()
  for key in "${OPERATOR_KEYS[@]}"; do
    value="$(env_value "${key}")"
    if [[ -z "${value}" ]] || placeholder "${value}" ||
       [[ "${value}" == "$(env_value "${key}" .env.example)" ]]; then
      left+=("${key}")
    fi
  done
  echo "${left[*]}"
}

check_DOMAIN() {
  LC_ALL=C grep -qxE '([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]*[a-z0-9])?' <<<"$1" ||
    { echo "not a domain name: labels of letters, digits and inner hyphens, an IDN in its xn-- form"; return 1; }
  placeholder "$1" && { echo "$1 is the example's: give the zone you hold on Cloudflare"; return 1; }
  return 0
}

check_ACME_EMAIL() {
  LC_ALL=C grep -qxE '[^@[:space:]"#]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' <<<"$1" ||
    { echo "not an email address"; return 1; }
  placeholder "$1" && { echo "Let's Encrypt refuses an address at an example domain"; return 1; }
  return 0
}

check_CF_DNS_API_TOKEN() {
  LC_ALL=C grep -qxE '[A-Za-z0-9_-]{20,}' <<<"$1" && return 0
  echo "not a Cloudflare API token, which is letters, digits, dashes and underscores"
  return 1
}

check_WG_HOST() {
  LC_ALL=C grep -qxE '([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]*[a-z0-9])?' <<<"$1" ||
    { echo "not a host name: labels of letters, digits and inner hyphens, an IDN in its xn-- form"; return 1; }
  placeholder "$1" && { echo "$1 is the example's: give the name in your public zone"; return 1; }
  if [[ -n "${GIVEN_DOMAIN:-}" && ( "$1" == "${GIVEN_DOMAIN}" || "$1" == *".${GIVEN_DOMAIN}" ) ]]; then
    echo "$1 is inside DOMAIN, the private zone, which publishes no records: give a name in the public zone"
    return 1
  fi
  return 0
}

check_SECURITY_CONTACT() {
  LC_ALL=C grep -qxE 'mailto:[^@[:space:]<>]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|tel:\+?[0-9][0-9.()-]*[0-9]|https://[A-Za-z0-9.-]+\.[A-Za-z]{2,}(:[0-9]+)?(/[^[:space:]]*)?' <<<"$1" ||
    { echo "not a mailto:, tel: or https:// URI, which RFC 9116 asks of security.txt's Contact"; return 1; }
  placeholder "$1" && { echo "$1 is the example's: give an address someone reads"; return 1; }
  return 0
}

# As validate.sh holds it: an address of its own on the LAN, outside the range
# chain-admin admits, as the host is one of the machines that chain protects.
check_PROXMOX_HOST() {
  ADDR="$1" LAN="$(env_value LAN_SUBNET)" ADMIN="$(env_value ADMIN_SUBNET)" \
    TAKEN="$(for key in PI_LAN_IP ROUTER_IP DNS_VIP STANDBY_LAN_IP $(sed -n 's/^\(VM_[A-Z0-9_]*_HOST\)=.*/\1/p' .env); do
               printf '%s=%s\n' "${key}" "$(env_value "${key}")"
             done)" python3 -I - <<'ADDR'
import ipaddress, os, sys
def refuse(why):
    print(why)
    sys.exit(1)
try:
    addr = ipaddress.IPv4Address(os.environ["ADDR"])
except ValueError:
    refuse("not an IPv4 address, written as four numbers with no leading zero")
try:
    lan = ipaddress.ip_network(os.environ["LAN"], strict=False)
except ValueError:
    lan = None
if lan is not None and (addr not in lan or addr in (lan.network_address, lan.broadcast_address)):
    refuse("not a host on LAN_SUBNET %s, where the Proxmox host is cabled" % lan)
for line in os.environ["TAKEN"].splitlines():
    key, _, value = line.partition("=")
    if value == str(addr):
        refuse("%s is %s's address: the host needs one of its own" % (addr, key))
try:
    admin = ipaddress.ip_network(os.environ["ADMIN"], strict=False)
except ValueError:
    admin = None
if admin is not None and addr in admin:
    refuse("inside ADMIN_SUBNET %s, the range chain-admin admits, which must not hold a host it protects" % admin)
ADDR
}

# One value, asked until it passes its check or is left empty, printed as
# KEY=value. The question and a refusal go to the terminal. 2 is the end of
# input, which leaves this value and the rest for later.
ask() {
  local key="$1" question="$2" default="${3:-}" mode="${4:-}" answer why
  local -a opts=(-r)
  [[ "${mode}" == hidden ]] && opts+=(-s)
  while :; do
    read "${opts[@]}" -p "    ${question}${default:+ [${default}]}: " answer || { echo >&2; return 2; }
    [[ "${mode}" == hidden ]] && echo >&2
    answer="${answer:-${default}}"
    [[ -n "${answer}" ]] || return 0
    [[ "${key}" == DOMAIN || "${key}" == WG_HOST ]] && answer="${answer,,}"
    if why="$("check_${key}" "${answer}")"; then
      printf '%s=%s\n' "${key}" "${answer}"
      return 0
    fi
    echo "      ${why}" >&2
  done
}

# Each operator's key still unset, asked for and written at once, so an
# interrupted run keeps the answers given. Enter leaves one for later.
env_ask() {
  local key line rc domain email
  domain="$(env_value DOMAIN)"; placeholder "${domain}" && domain=""
  email="$(env_value ACME_EMAIL)"; placeholder "${email}" && email=""
  echo "    The values only you know. Enter leaves one as the example gives it."
  for key in $(env_unset); do
    case "${key}" in
      DOMAIN) line="$(ask DOMAIN "DOMAIN, the private zone on Cloudflare every service is named in")" ;;
      ACME_EMAIL) line="$(ask ACME_EMAIL "ACME_EMAIL, Let's Encrypt's contact for the certificate")" ;;
      CF_DNS_API_TOKEN) line="$(ask CF_DNS_API_TOKEN "CF_DNS_API_TOKEN, Cloudflare's token with DNS edit on DOMAIN's zone alone (not shown)" "" hidden)" ;;
      WG_HOST) line="$(GIVEN_DOMAIN="${domain}" ask WG_HOST "WG_HOST, WireGuard's public name, outside DOMAIN")" ;;
      SECURITY_CONTACT) line="$(ask SECURITY_CONTACT "SECURITY_CONTACT, security.txt's mailto: or https:// contact" "${email:+mailto:${email}}")" ;;
    esac
    rc=$?
    if [[ -n "${line}" ]]; then
      env_put .env "${key}" "${line#*=}" || return 1
      [[ "${key}" == DOMAIN ]] && domain="${line#*=}"
      [[ "${key}" == ACME_EMAIL ]] && email="${line#*=}"
    fi
    [[ ${rc} -eq 2 ]] && break
  done
  return 0
}

# PROXMOX_HOST, offered while it is empty and the LAN is set: a host already
# installed is then in every step's render, its route, monitors and tile among
# them, and the proxmox step offers to set it up. Enter leaves the estate
# without one, as .env.example ships it (docs/08-proxmox.md §13).
env_proxmox() {
  local line
  [[ -z "$(env_value PROXMOX_HOST)" && ${LAN_LEFT} -eq 0 ]] || return 0
  line="$(ask PROXMOX_HOST "PROXMOX_HOST, the Proxmox host's address once it is installed, or Enter for none yet")"
  [[ -z "${line}" ]] || env_put .env PROXMOX_HOST "${line#*=}"
}

# The LAN, from this host's default route, in place of the example's, when the
# route leaves by an interface on a private /24, as validate.sh and the
# firewall hold LAN_SUBNET to be. PI_LAN_IP is the address the host has now, for the router to reserve,
# and ADMIN_SUBNET moves with the LAN, at the example's .224/28. TZ is the
# host's zone, unless that is UTC, which a Pi left unset reads as.
env_detect() {
  local dev via cidr found zone yes key value
  read -r dev via < <(ip -4 route show default 2>/dev/null |
    awk 'NR == 1 { for (i = 1; i < NF; i++) { if ($i == "dev") d = $(i + 1); if ($i == "via") v = $(i + 1) } print d, v }')
  cidr="$(ip -4 -o addr show dev "${dev:-none}" scope global 2>/dev/null | awk 'NR == 1 {print $4}')"
  if ! found="$(python3 -I - "${dev:-}" "${via:-}" "${cidr:-}" 2>/dev/null <<'LAN'
import ipaddress, sys
dev, via, cidr = sys.argv[1:4]
host = ipaddress.ip_interface(cidr)
lan = host.network
private = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
if not dev or lan.prefixlen != 24 or ipaddress.ip_address(via) not in lan or \
        not any(lan.subnet_of(p) for p in private):
    sys.exit(1)
print("LAN_IF=%s\nLAN_SUBNET=%s\nPI_LAN_IP=%s\nROUTER_IP=%s\nADMIN_SUBNET=%s/28"
      % (dev, lan, host.ip, via, lan.network_address + 224))
LAN
)"; then
    echo "    This host's default route is not by an interface on a private /24, so the LAN is left as the example gives it"
    LAN_LEFT=1
  else
    echo "    This host's LAN, from its default route:"
    sed 's/^/      /' <<<"${found}"
    if on_terminal; then
      read -r -p "    Use these? [Y/n] " yes || yes=n
      [[ "${yes,,}" == n* ]] && LAN_LEFT=1
    fi
    if [[ ${LAN_LEFT} -eq 0 ]]; then
      while IFS='=' read -r key value; do
        env_put .env "${key}" "${value}" || return 1
      done <<<"${found}"
    fi
  fi
  zone="$(timedatectl show -p Timezone --value 2>/dev/null)"
  if [[ -n "${zone}" && "${zone}" != UTC && "${zone}" != Etc/UTC && -e "/usr/share/zoneinfo/${zone}" &&
        "${zone}" != "$(env_value TZ)" ]]; then
    env_put .env TZ "${zone}" || return 1
    echo "    TZ=${zone}, this host's zone, which every timer names"
  fi
  return 0
}

# What is still to set, said once, with the run paused there while anything
# is. Otherwise the run carries on.
env_left() {
  local left
  left="$(env_unset)"
  [[ ${LAN_LEFT} -eq 1 ]] && left+="${left:+ }LAN_IF LAN_SUBNET PI_LAN_IP ROUTER_IP ADMIN_SUBNET"
  cat <<ADMIN
    ADMIN_SUBNET is $(env_value ADMIN_SUBNET). Reserve the machines you administer
    from into it, outside the router's DHCP pool, or chain-admin answers them
    with 403 (docs/01-install.md).
ADMIN
  if [[ -z "${left}" ]]; then
    echo "    Every value only you know is set, so the install carries on."
    return 0
  fi
  cat <<LEFT
    Still to set in .env, because only you know them:
      ${left}
    Then carry on with ./scripts/setup.sh --from env, which asks on a terminal
    for any still unset.
LEFT
  return 10   # stop the run: the operator has to edit .env before anything else
}

step_env() {
  if [[ -f .env ]]; then
    if [[ ${DRY_RUN} -eq 0 && -n "$(env_unset)" ]] && on_terminal; then
      echo "    .env exists, and these are still the example's: $(env_unset)"
      env_ask || return 1
      env_proxmox || return 1
      env_left
      return
    fi
    skip ".env already exists, not touching it"
    return 0
  fi

  # The secrets below are new, and an earlier install's volumes keep state bound
  # to that install's: wg-easy's account to its WG_ADMIN_PASSWORD, Postgres's
  # role to its PG_PASS, CrowdSec's bouncers to its two keys, Uptime Kuma's
  # account to its UPTIME_KUMA_PASSWORD. Each would refuse the new value later,
  # in a step that cannot see why. The volumes outlive the checkout and the
  # stack's down, which never removes one. Unable to ask Podman is not the
  # same as Podman having none, so a refusal stops here.
  local vol vols kept=()
  if [[ ${DRY_RUN} -eq 1 ]]; then
    vols="$(as_root podman volume ls -q 2>/dev/null)" ||
      { printf '    would stop: Podman did not answer, so volumes from an earlier install cannot be looked for\n'; return 0; }
  elif ! vols="$(as_root podman volume ls -q 2>/dev/null)"; then
    cat >&2 <<'NOPODMAN'
    Podman did not answer, so whether an earlier install's volumes survive
    cannot be checked, and secrets generated over them would be refused later.
    Install it (./scripts/setup.sh --only packages), then run this step again.
NOPODMAN
    return 1
  fi
  for vol in gw_wg_easy gw_authentik_db gw_crowdsec_data gw_uptime_kuma; do
    grep -qx "${vol}" <<<"${vols}" && kept+=("${vol}")
  done
  if [[ ${#kept[@]} -gt 0 ]]; then
    if [[ ${DRY_RUN} -eq 1 ]]; then
      printf '    would stop: %s survive from an earlier install\n' "${kept[*]}"
      return 0
    fi
    cat <<LEFT
    These volumes survive from an earlier install: ${kept[*]}
    They hold that install's secrets and .env would get new ones, which
    wg-easy, Postgres, CrowdSec and Uptime Kuma would each refuse. Either put
    back the .env that made them and resume:

      ./scripts/setup.sh --from preflight

    or remove them and run this step again:

      sudo podman rm -f --filter name=^gw-
      sudo podman volume rm ${kept[*]}

    Only these need to go. Keeping gw_traefik_acme keeps the certificate, which
    Let's Encrypt reissues for the same names only five times a week.
LEFT
    return 1
  fi

  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would create .env from .env.example and fill in the generated secrets\n'
    return 0
  fi

  # Made at 600 rather than narrowed to it: a reader that opened it while it
  # was wider would keep that descriptor, and read the secrets written below.
  ( umask 077 && cp .env.example .env ) || { rm -f .env; return 1; }
  chmod 600 .env

  # Generated here so the placeholders validate.sh rejects are never the thing
  # standing between a fresh checkout and a working gateway.
  # The bootstrap password is safe to generate here: this step refuses above
  # while gw_authentik_db survives, and on any other database it does nothing.
  local secret pg csb csf wgpw akpw agpw kuma value written=0
  # Nothing below stops on its own failure, and a half-written .env is skipped
  # by the next run, so every failure removes it. An empty
  # AUTHENTIK_BOOTSTRAP_PASSWORD is the dangerous one: Authentik would start
  # with its initial-setup flow open to the first visitor.
  if ! command -v openssl >/dev/null || ! command -v python3 >/dev/null; then
    rm -f .env
    echo "    openssl and python3 generate the secrets. Install them and run this step again" >&2
    return 1
  fi
  secret="$(openssl rand -base64 60 | tr -d '\n')"
  pg="$(openssl rand -base64 36 | tr -d '\n')"
  csb="$(openssl rand -hex 32)"
  csf="$(openssl rand -hex 32)"
  wgpw="$(openssl rand -base64 24 | tr -d '\n')"
  akpw="$(openssl rand -base64 24 | tr -d '\n')"
  agpw="$(openssl rand -base64 24 | tr -d '\n')"
  kuma="$(openssl rand -base64 24 | tr -d '\n')"
  # On stdin, one per line, by printf, a builtin: in an argument each would
  # be readable from /proc by every local user while python ran.
  printf '%s\n' "$secret" "$pg" "$csb" "$csf" "$wgpw" "$akpw" "$agpw" "$kuma" |
    python3 -c '
import sys, re, pathlib
secret, pg, csb, csf, wgpw, akpw, agpw, kuma = sys.stdin.read().split("\n")[:8]
p = pathlib.Path(".env"); s = p.read_text()
for key, value in (("AUTHENTIK_SECRET_KEY", secret), ("PG_PASS", pg),
                   ("CROWDSEC_BOUNCER_KEY", csb),
                   ("CROWDSEC_FIREWALL_BOUNCER_KEY", csf),
                   ("WG_ADMIN_PASSWORD", wgpw),
                   ("AUTHENTIK_BOOTSTRAP_PASSWORD", akpw),
                   ("ADGUARD_PASSWORD", agpw),
                   ("UPTIME_KUMA_PASSWORD", kuma)):
    s = re.sub(r"(?m)^%s=.*$" % key, lambda _: "%s=%s" % (key, value), s)
p.write_text(s)
' && written=1
  for value in "$secret" "$pg" "$csb" "$csf" "$wgpw" "$akpw" "$agpw" "$kuma"; do
    [[ -n "${value}" ]] || written=0
  done
  # Each VM's seed, and every OpenID client's secret derived from it, by the
  # tool the sso step and the VMs use, so each side computes the same value.
  if [[ ${written} -eq 1 ]] && ! python3 -I ../tools/sso-secret.py gateway .env >/dev/null; then
    written=0
  fi
  # And the pair Dozzle and its agents authenticate each other with, by the
  # script make dozzle-pair runs.
  if [[ ${written} -eq 1 ]] && ! ./scripts/dozzle-pair.sh >/dev/null; then
    written=0
  fi
  if [[ ${written} -ne 1 ]] || grep -q 'generate-with' .env ||
     ! grep -qE '^AUTHENTIK_BOOTSTRAP_PASSWORD=.' .env ||
     ! grep -qE '^OPENGYM_OIDC_CLIENT_SECRET=.' .env ||
     ! grep -qE '^DOZZLE_AGENT_KEY=.' .env; then
    rm -f .env
    echo "    the secrets were not all generated and written, so .env was removed. Run this step again" >&2
    return 1
  fi

  cat <<'NEXT'
    .env created at mode 600, with its generated secrets, each VM's seed, the
    OpenID clients' secrets derived from them and Dozzle's certificate pair
    filled in.
    Note two of them now: UPTIME_KUMA_PASSWORD is Uptime Kuma's login as
    'admin', and ADGUARD_PASSWORD is AdGuard's as 'admin', which the adguard
    step makes. WG_ADMIN_PASSWORD opens wg-easy as 'admin', and
    AUTHENTIK_BOOTSTRAP_PASSWORD opens Authentik as 'akadmin', only until
    make wg-easy-totp and make authentik-password give each account a
    password of its own, shown once, as the end of the install says. What
    a VM shares with this .env reaches its .env through a pipe, from the
    admin machine, when you install it: each VM's seed as SSO_SEED, Dozzle's
    pair, the addresses and the rest (../tools/vm-env.py):
      ssh <you>@<this Pi> 'cd /opt/selfhost/gateway && make vm-env VM=media' |
        ssh <you>@<the VM> 'cd /opt/selfhost/media && make env-import'
    For the logs profile, put that VM's address and 7007 in
    DOZZLE_REMOTE_AGENTS here (docs/03-security.md, "Dozzle's agents"). A
    VM's COMPOSE_PROFILES comes back here once it differs: the media VM's as
    MEDIA_PROFILES, the apps VM's as APPS_PROFILES and the personal VM's as
    PERSONAL_PROFILES.

    Leave each VM_*_HOST and the DMZ's two hosts empty until each runs.
    PROXMOX_HOST is asked for below on a terminal, for a Proxmox host already
    installed. The proxmox step offers to set that host up, and the vms step
    to make and install the VMs on it, which sets each VM_*_HOST.
NEXT
  env_detect || return 1
  if on_terminal; then
    env_ask || return 1
    env_proxmox || return 1
  fi
  env_left
}

# Every client's secret comes from its VM's seed, so a client added to the
# blueprints is given its secret by the next make reload, on this side and on
# the VM alike. One already set is kept. Before preflight, whose checks
# include them.
step_sso() {
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would make each VM seed and derive each OpenID client secret that .env lacks\n'
    return 0
  fi
  local made
  made="$(python3 -I ../tools/sso-secret.py gateway .env)" || return 1
  if [[ -z "${made}" ]]; then
    echo "    every seed and client secret is already in .env"
    return 0
  fi
  echo "    made in .env: $(paste -sd' ' <<<"${made}")"
  if grep -q '_SSO_SEED$' <<<"${made}"; then
    cat <<'SEED'
    Each new seed reaches its VM's .env as SSO_SEED, with every client
    secret, by this Pi's make vm-env piped into that VM's make env-import
    (../tools/vm-env.py). Then make reload there.
SEED
  fi
}

# The Pi's own ntfy, where every alert goes (docs/01-install.md, Being told
# when something fails). Its passwords before preflight and validate, which
# require them, and in make reload, so an install from before ntfy gains
# them there.
step_ntfy() {
  if [[ ${DRY_RUN} -eq 1 ]]; then
    echo "    would make the ntfy passwords .env lacks, and point an empty ALERT_URL and HOUSEHOLD_ALERT_URL at the Pi's ntfy"
    return 0
  fi
  local said
  said="$(./scripts/ntfy-setup.sh)" || return 1
  if [[ -z "${said}" ]]; then
    echo "    the ntfy passwords are in .env, and ALERT_URL and HOUSEHOLD_ALERT_URL are as they were"
    return 0
  fi
  sed 's/^/    /' <<<"${said}"
  if grep -q '^pointed' <<<"${said}"; then
    cat <<'MOVED'
    Every VM reads the new URLs by this Pi's make vm-env piped into its make
    env-import, then make reload there. The Proxmox host's notifications move
    at its next make proxmox-host (docs/08-proxmox.md §9). Each phone signs
    in to https://ntfy.<domain> as reader, with
    NTFY_READER_PASSWORD, and subscribes to alerts, household or both
    (docs/01-install.md, Being told when something fails).
MOVED
  fi
}

# The account and token every host pulls the estate's images with
# (../tools/images.sh): this Pi in its stack step, and each VM from the copy
# make vm-env sends it. The packages are public, so both may stay empty
# (docs/registry.md). GHCR takes a classic token alone, and each VM's .env
# holds a copy, so the token must be GHCR_USER's, with read:packages alone, as
# GitHub's API says of it, before .env keeps it. Both set are kept unless the
# operator says the token has changed. Before preflight, as the sso and ntfy
# steps, and left out of make reload, which asks nothing.
check_GHCR_USER() {
  LC_ALL=C grep -qxE '[A-Za-z0-9](-?[A-Za-z0-9]){0,38}' <<<"$1" && return 0
  echo "not a GitHub account's name, which is letters, digits and single inner hyphens, 39 at most"
  return 1
}

check_GHCR_TOKEN() {
  if [[ "$1" == github_pat_* ]]; then
    echo "a fine-grained token, which GHCR does not take: make a classic one with read:packages alone (docs/registry.md)"
    return 1
  fi
  LC_ALL=C grep -qxE 'ghp_[A-Za-z0-9]{36}' <<<"$1" && return 0
  echo "not a classic token, which is ghp_ and 36 letters and digits"
  return 1
}

# What GitHub's API says of a token, from GET /user: 0 where it is $1's with
# read:packages alone, 1 where it is not, saying why, and 2 where GitHub does
# not answer. The token reaches python by its environment, never an argument.
# SETUP_GITHUB_API points it at a stand-in.
registry_verify() {
  GH_USER="$1" GH_TOKEN="$2" python3 -I - <<'GH'
import json, os, sys, urllib.error, urllib.request
api = os.environ.get("SETUP_GITHUB_API", "https://api.github.com").rstrip("/")
req = urllib.request.Request(api + "/user", headers={
    "Authorization": "Bearer " + os.environ["GH_TOKEN"],
    "Accept": "application/vnd.github+json",
    "X-GitHub-Api-Version": "2022-11-28",
    "User-Agent": "estate-setup",
})
try:
    with urllib.request.urlopen(req, timeout=20) as r:
        login = str(json.load(r).get("login") or "")
        scopes = sorted(s.strip() for s in (r.headers.get("X-OAuth-Scopes") or "").split(",") if s.strip())
except urllib.error.HTTPError as e:
    print("GitHub refused the token (HTTP %d): it is revoked, expired or mistyped" % e.code)
    sys.exit(1)
except (urllib.error.URLError, OSError, ValueError) as e:
    print("GitHub's API did not answer (%s)" % getattr(e, "reason", e))
    sys.exit(2)
if login.lower() != os.environ["GH_USER"].lower():
    print("the token is %s's, not %s's" % (login or "no account", os.environ["GH_USER"]))
    sys.exit(1)
if scopes != ["read:packages"]:
    print("its scopes are %s, and each VM's .env holds a copy: give it read:packages alone"
          % (", ".join(scopes) or "none"))
    sys.exit(1)
GH
}

step_registry() {
  local user token line rc why
  user="$(env_value GHCR_USER)"
  token="$(env_value GHCR_TOKEN)"
  if [[ ${DRY_RUN} -eq 1 ]]; then
    echo "    would ask for GHCR_USER and GHCR_TOKEN on a terminal, or where both are set whether the token has changed"
    return 0
  fi
  if ! on_terminal; then
    if [[ -n "${user}" && -n "${token}" ]]; then skip "not on a terminal, and GHCR_USER and GHCR_TOKEN are set"
    else skip "not on a terminal, so every host pulls the estate's images without a token (docs/registry.md)"; fi
    return 0
  fi
  if [[ -n "${user}" && -n "${token}" ]]; then
    read -r -p "    GHCR_USER and GHCR_TOKEN hold ${user}'s token from an earlier run. Has it changed? [y/N] " line || line=n
    if [[ "${line,,}" != y* ]]; then
      echo "    kept as they are"
      return 0
    fi
  else
    cat <<'WHY'
    GHCR_USER and GHCR_TOKEN, a GitHub account and its classic token with
    read:packages alone, which every host pulls the estate's images with. The
    packages are public, so Enter leaves both empty and each host pulls them
    without one (docs/registry.md).
WHY
  fi
  while :; do
    line="$(ask GHCR_USER "GHCR_USER, the token's GitHub account" "${user}")"
    rc=$?
    if [[ ${rc} -eq 2 || -z "${line}" ]]; then echo "    .env is as it was"; return 0; fi
    user="${line#*=}"
    line="$(ask GHCR_TOKEN "GHCR_TOKEN, ${user}'s classic token, ghp_ and the rest (not shown)" "" hidden)"
    rc=$?
    if [[ ${rc} -eq 2 || -z "${line}" ]]; then echo "    .env is as it was"; return 0; fi
    token="${line#*=}"
    why="$(registry_verify "${user}" "${token}")"
    case $? in
      0)
        env_put .env GHCR_USER "${user}" && env_put .env GHCR_TOKEN "${token}" || return 1
        echo "    GHCR_USER=${user}, and GHCR_TOKEN its token, which GitHub says reads packages alone."
        echo "    Each VM takes them from this Pi's make vm-env, as the vms step sends it."
        return 0 ;;
      2)
        echo "    ${why}, so .env is as it was: make registry asks again"
        return 0 ;;
      *) echo "      ${why}" ;;
    esac
  done
}

# Before the validate step, which refuses a recipient of another kind, and
# before the VMs, each of which takes this Pi's.
step_agekey() {
  local why
  if [[ ${DRY_RUN} -eq 1 ]]; then
    echo "    would ask for BACKUP_AGE_RECIPIENT on a terminal, or offer to make its key pair, unless .env holds one"
    return 0
  fi
  if ! on_terminal && ! why="$(./scripts/age-key.sh --check)"; then
    skip "not on a terminal. ${why}"
    return 0
  fi
  # Nothing here waits for the pair, so what age-key.sh could not do, and has
  # said, ends no run. Ctrl-C and a lost session do.
  local rc=0
  ./scripts/age-key.sh || rc=$?
  (( rc < 128 )) || return "${rc}"
}

step_preflight() {
  local missing=0 tool
  env_private || return 1
  for tool in podman python3; do
    command -v "${tool}" >/dev/null || { echo "    missing: ${tool}"; missing=1; }
  done
  if command -v python3 >/dev/null && ! python3 -c 'import yaml' 2>/dev/null; then
    echo "    missing: PyYAML, which the validate, authentik and monitors steps read YAML with: sudo apt install python3-yaml"
    missing=1
  fi
  # Needed by later steps rather than this one, so they are reported now
  # instead of failing halfway through a firewall change.
  for tool in nft logrotate; do
    command -v "${tool}" >/dev/null ||
      echo "    WARNING: ${tool} absent. The firewall and schedule steps need it"
  done
  # The failover step installs dig, and with failover off nothing does, while
  # the schedule step installs no timer at all without it once HEARTBEAT_URL
  # is set, or once the heartbeat step sets it from HEALTHCHECKS_API_KEY. A
  # subshell, so .env never reaches the steps after this one.
  if ! command -v dig >/dev/null && [[ -f .env ]] &&
     ( load_env "${ROOT}/.env"
       [[ -n "${HEARTBEAT_URL:-}${HEALTHCHECKS_API_KEY:-}" && -z "${DNS_VIP:-}${STANDBY_LAN_IP:-}" ]] ); then
    echo "    WARNING: dig absent. The schedule step needs it for HEARTBEAT_URL: sudo apt install bind9-dnsutils"
  fi
  [[ ${missing} -eq 0 ]] || { echo "    Install the missing tools and re-run." >&2; return 1; }
  echo "    prerequisites present"
  arch_ok || return 1
  lan_matches_env
}

# .env holds every secret here. The env step makes it 600, but a restore
# decrypted with a redirect, or a copy from another machine, leaves it at the
# umask, readable by every local account, and an install resumed from here
# never passes the env step again. No other account has a reason to read it.
env_private() {
  local mode
  [[ -f .env ]] || return 0
  mode="$(stat -L -c %a .env)" || return 1
  (( 8#${mode} & 8#077 )) || return 0
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would run: chmod 600 .env, which other local accounts can read at mode %s\n' "${mode}"
  elif chmod 600 .env 2>/dev/null; then
    echo "    .env was mode ${mode}, readable by other local accounts. It is 600 now"
  else
    echo "    .env is mode ${mode}, readable by other local accounts, and belongs to $(stat -L -c %U .env)," >&2
    echo "    not $(id -un), who runs every later step: sudo chown $(id -un): .env && chmod 600 .env" >&2
    return 1
  fi
}

# Every pin publishes linux/arm64, and wg-easy 15 and Authentik publish nothing
# for 32-bit ARM. Podman on a 32-bit OS asks for linux/arm/v7, and the pull then
# fails as "no image found in manifest list for architecture", which reads as a
# wrong image name rather than the wrong operating system. Podman asks for the
# architecture its own build is, which is the system's packages', so dpkg says
# it with no root and no Podman: the operator's own podman is rootless, not
# root's that pulls, and asking it would set up a store in the operator's home.
arch_ok() {
  local arch
  arch="$(dpkg --print-architecture 2>/dev/null)"
  case "${arch}" in
    arm64|amd64)
      echo "    Podman pulls linux/${arch} images" ;;
    "")
      echo "    WARNING: the host's architecture not checked. dpkg did not answer" ;;
    *)
      echo "    This system's packages are ${arch}, so Podman asks for 32-bit images." >&2
      echo "    wg-easy 15 and Authentik publish only arm64 and amd64 images, so their" >&2
      echo "    pulls fail whatever the tag. Install the 64-bit Raspberry Pi OS." >&2
      return 1 ;;
  esac
}

# host-prep.sh points this host's resolver at PI_LAN_IP and dmz-setup.sh makes
# the addressing static, both from .env. validate.sh reads only the file, so an
# .env that agrees with itself but describes another LAN: the example's, or a
# router's before it was renumbered: passes there, and fails later as image
# pulls that cannot resolve their registry. A subshell, so the values never
# reach the environment later steps inherit.
lan_matches_env() {
  (
    load_env "${ROOT}/.env"
    if [[ ! -e "/sys/class/net/${LAN_IF:-}" ]]; then
      echo "    LAN_IF '${LAN_IF:-}' is not an interface on this host; 'ip -br link' lists them" >&2
      exit 1
    fi
    HAVE="$(ip -4 -o addr show dev "${LAN_IF}" | awk '{print $4}')" \
    VIA="$(ip -4 route show default dev "${LAN_IF}" |
             awk '{for (i = 1; i < NF; i++) if ($i == "via") print $(i + 1)}')" \
    python3 - <<'PY'
import ipaddress, os, sys

env = os.environ
iface = env["LAN_IF"]
try:
    lan = ipaddress.ip_network(env.get("LAN_SUBNET", ""), strict=False)
    router = ipaddress.ip_address(env.get("ROUTER_IP", ""))
    pi = ipaddress.ip_address(env.get("PI_LAN_IP", ""))
except ValueError as e:
    print("    .env: %s" % e, file=sys.stderr)
    sys.exit(1)

have = [ipaddress.ip_interface(a) for a in env.get("HAVE", "").split()]
via = [ipaddress.ip_address(g) for g in env.get("VIA", "").split()]
ok = True
if not any(a.ip in lan for a in have):
    print("    %s has %s, but LAN_SUBNET is %s: .env describes another network"
          % (iface, ", ".join(map(str, have)) or "no IPv4 address", lan), file=sys.stderr)
    ok = False
if router not in via:
    print("    this host's default route on %s is via %s, but ROUTER_IP is %s"
          % (iface, " and ".join(map(str, via)) or "nothing", router), file=sys.stderr)
    ok = False
if not ok:
    print("    Set LAN_SUBNET, PI_LAN_IP and ROUTER_IP in .env to this network; 'ip -4 addr show %s'"
          " and 'ip route' show it." % iface, file=sys.stderr)
    sys.exit(1)
print("    %s is on LAN_SUBNET %s, routing via ROUTER_IP %s" % (iface, lan, router))
if not any(a.ip == pi for a in have):
    print("    note: PI_LAN_IP %s is not on %s yet. The firewall step assigns it, so reserve it"
          " for this Pi on the router first (docs/05-router.md, section 1)" % (pi, iface))
PY
  )
}

step_validate() { run ./scripts/validate.sh --install; }
step_host()     { run as_root ./scripts/host-prep.sh; }
step_bouncer()  { run as_root ./scripts/bouncer-setup.sh; }
step_crowdsec() { run as_root ./scripts/crowdsec-setup.sh; }
step_failover() { run as_root ./scripts/failover-setup.sh; }
step_schedule() { run as_root ./scripts/schedule.sh; }

# Before the schedule step, which installs the timer that pings what this
# stores. A refused key fails the step. healthchecks.io out of reach leaves .env
# as it was, and the next make reload asks again.
step_heartbeat() {
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would make the heartbeat check from HEALTHCHECKS_API_KEY while HEARTBEAT_URL is empty\n'
    return 0
  fi
  python3 -I ../tools/healthchecks.py .env gateway
  case $? in
    0) return 0 ;;
    2) echo "    The next make reload asks again." >&2; return 0 ;;
    *) return 1 ;;
  esac
}

step_authentik() { run as_root ./scripts/authentik-blueprints.sh; }

# A VM whose install has not finished has its monitors down, which is no fault.
# This account asks the Proxmox host which those are, as root here holds no key
# of its own there. A host that does not answer leaves it unsaid.
step_monitors() {
  local vms="" args=()
  if [[ ${DRY_RUN} -eq 0 ]] && grep -q '^VM_[A-Z]*_HOST=.' .env; then
    vms="$(./scripts/vm-install.sh --not-installed 2>/dev/null)" || vms=""
  fi
  [[ -z "${vms}" ]] || args=(--not-installed "${vms//$'\n'/ }")
  run as_root ./scripts/uptime-kuma.sh "${args[@]}"
}

# WG_HOST's record is held DNS-only with the DDNS updater's own token, since
# the updater keeps a record's proxy status as it finds it (docs/decisions.md,
# The one public record, ${WG_HOST}, is never proxied).
step_vpn() {
  if [[ ${RENUMBER} -eq 1 ]]; then
    run as_root ./scripts/wg-easy-config.sh --renumber || return
  else
    run as_root ./scripts/wg-easy-config.sh || return
  fi
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would set WG_HOST'"'"'s A record DNS-only while CF_DDNS_API_TOKEN is set\n'
    return 0
  fi
  python3 -I scripts/wg-record.py .env
  case $? in
    0) return 0 ;;
    2) echo "    The next make reload asks again." >&2; return 0 ;;
    *) return 1 ;;
  esac
}

# config-render rewrites every file on each up, but an up restarts only the
# services whose own unit or environment changed. The others go on with what
# they read at their last start: Squid, Vector and CrowdSec with all of it, and
# Traefik with its static file and, for its decision stream, the LAPI key. Its
# routes it watches, and each rebuild of them re-reads the key for AppSec alone
# (bouncer.go at plugin v1.8.5 starts the stream once per process). So a
# changed .env or template reached the routes and nothing else, and after a
# plain 'make up' it still does. The stack step restarts each reader whose
# files now differ from what it started with. That is recorded in READ_RECORD
# at the end of every stack step, against the container and the moment it
# started. A reader started since by anything else: a reboot, 'make up',
# 'make restart': read what its files held just before this 'up', provided
# nothing rewrote them after it started. Otherwise what it read is not known,
# and it is restarted. Each tree is named after the service that reads it.
READERS=(traefik squid vector crowdsec ntfy)
READ_RECORD="${ROOT}/config/rendered/.readers"
# Each file a service mounts from config/static, as service|path under it.
# Read at the service's start like a render, and no up restarts it for a
# changed one, since a bind mount's contents are no part of its unit:
# acquis.yaml changed by a 'git pull' reached CrowdSec only at its next
# restart, and so did the socket proxies' configurations and Unbound's. Each
# counts as part of its service's tree, which makes that service a reader
# too, Homepage of config/rendered/homepage as well as its header. validate.sh
# fails a file mounted from config/static missing here.
STATIC_READS=(
  "authentik-postgres|postgres/start.sh"
  "crowdsec|crowdsec/acquis.yaml"
  "crowdsec|crowdsec/start.sh"
  "docker-socket-proxy|socket-proxy/haproxy.cfg.template"
  "dashboard-socket-proxy|socket-proxy/dashboard.cfg"
  "dozzle-socket-proxy|socket-proxy/dozzle.cfg"
  "dozzle|dozzle/dozzle.yml"
  "homepage|homepage/purplecoral-header.jpg"
  "ntfy|ntfy/start.sh"
  "unbound|unbound/unbound.conf"
  "waker|waker/waking.html"
  "waker|waker/cgi-bin/wake"
  "waker|waker/cgi-bin/quiet"
)
# Every reader the stack step follows, the rendered trees' first, and the
# files STATIC_READS gives each, as rendered_state names them, between spaces.
TRACKED=("${READERS[@]}")
declare -A STATIC_OF=()
for entry in "${STATIC_READS[@]}"; do
  [[ " ${TRACKED[*]} " == *" ${entry%%|*} "* ]] || TRACKED+=("${entry%%|*}")
  STATIC_OF[${entry%%|*}]+=" ./${entry#*|} "
done

# One line per rendered file, its hash and path, then one per file, '@', its
# mtime in seconds and as a date to the nanosecond, and its path. Nothing when
# config-render could not be read, so the caller's check of that still holds.
rendered_state() {
  local out
  out="$(as_root "${ROOT}/../tools/stack.sh" "${ROOT}" run config-render sh -c '
    cd /out && find . -type f ! -name ".*" ! -name "*.rendering" | sort > /tmp/files &&
      xargs -r sha256sum < /tmp/files && xargs -r stat -c "@ %Y %y %n" < /tmp/files' 2>/dev/null </dev/null)"
  [[ -n "${out}" ]] || return 0
  printf '%s\n' "${out}"
  (cd "${ROOT}/config/static" && for f in "${STATIC_READS[@]#*|}"; do
     sha256sum "${f}" | sed 's|  |  ./|'; stat -Lc '@ %Y %y ./%n' "${f}"; done)
}

# A reader's tree in a rendered_state listing, without Traefik's dynamic
# routes, which it watches: its files below its own name and those
# STATIC_READS gives it, the hash of them, and its newest mtime in
# nanoseconds, nineteen digits compared as strings so awk loses none of them.
tree_hash() {
  awk -v t="./$2/" -v s="${STATIC_OF[$2]:-}" '$1 != "@" &&
      (index($2, t) == 1 && $2 !~ /^\.\/traefik\/dynamic\// || index(s, " " $2 " ")) {print $1, $2}' <<<"$1" |
    sha256sum | cut -d' ' -f1
}
tree_written() {
  awk -v t="./$2/" -v s="${STATIC_OF[$2]:-}" '$1 == "@" &&
      (index($6, t) == 1 && $6 !~ /^\.\/traefik\/dynamic\// || index(s, " " $6 " ")) {
      f = $4; sub(/^[^.]*\.?/, "", f); v = $2 substr(f "000000000", 1, 9) ""
      if (m == "" || v > m) m = v
    } END {print (m == "" ? 0 : m)}' <<<"$1"
}

# Each reader has now read this render: started by the 'up', recreated, or
# found to be on it already.
record_readers() {
  local line
  while IFS= read -r line; do
    [[ -z "${line}" ]] || printf '%s %s\n' "${line}" "$(tree_hash "$2" "${line%% *}")"
  done <<<"$1"
}

# Each reader's container and the nanosecond it started, a new one at each
# start of its unit.
reader_state() {
  local svc state
  for svc in "${TRACKED[@]}"; do
    state="$(as_root podman inspect -f '{{.Id}} {{.State.StartedAt.UnixNano}}' "gw-${svc}" 2>/dev/null)"
    [[ -n "${state}" ]] && printf '%s %s\n' "${svc}" "${state}"
  done
}

# The bridges host-prep.sh declares that the loaded table inet gateway does
# not name, one per line. Nothing when it names them all or is not loaded.
# forward drops every bridge it does not name, the traffic between containers
# on one bridge included, so containers moved onto a new network by the stack
# step would be cut off until the firewall step, further on, loaded rules that
# name it, and for good if those rules were then reverted.
bridges_unknown() {
  local loaded bridge
  loaded="$(as_root nft list table inet gateway 2>/dev/null)" || return 0
  while IFS= read -r bridge; do
    grep -qF "\"${bridge}\"" <<<"${loaded}" || echo "${bridge}"
  done < <(sed -n 's/^  "[^|]*|[^|]*|[^|]*|[^|]*|\([^"]*\)"$/\1/p' scripts/host-prep.sh)
}

step_stack() {
  local before after state_before state_after line svc seen start_ns stale=() why=() unknown rc=0
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would run: scripts/secret-files.sh, scripts/pg-upgrade.sh, scripts/wg-easy-config.sh --first-start, ../tools/stack.sh . up, then restart any of %s still running on older files, the firewall step first if the loaded ruleset does not name every bridge\n' "${TRACKED[*]}"
    return 0
  fi
  # The host step writes them too, but --only stack and --from stack leave it out.
  as_root ./scripts/secret-files.sh || return
  unknown="$(bridges_unknown | xargs)"
  if [[ -n "${unknown}" ]]; then
    echo "    the loaded ruleset does not name ${unknown}, so it would drop the traffic of their containers: the firewall step comes first"
    step_firewall || return
  fi
  before="$(rendered_state)"
  state_before="$(reader_state)"
  as_root "${ROOT}/../tools/stack.sh" "${ROOT}" pull || return
  # Traefik's and Uptime Kuma's images are made from images/: pulled from
  # the estate's registry where CI published them for exactly these files,
  # else built here (tools/images.sh). Every time, not once: a tag names the
  # upstream release, not the Dockerfile, and a pull or a build that nothing
  # changed takes seconds.
  as_root "${ROOT}/../tools/images.sh" "${ROOT}" || return
  # Authentik's database carried to the Postgres major the stack now pins,
  # when an older one holds it, before the units name the new image: it
  # refuses to start beside an older cluster (scripts/pg-upgrade.sh).
  as_root ./scripts/pg-upgrade.sh || return
  # wg-easy would exit at each start until the hooks its first one seeds are
  # emptied, and up would give it up before the vpn step came to them. It says
  # why where it cannot, and up then waits for the rest.
  as_root ./scripts/wg-easy-config.sh --first-start || rc=$?
  (( rc < 128 )) || return "${rc}"
  # The units, rendered from the stacks and .env: those of services
  # COMPOSE_PROFILES no longer enables stopped and removed, the DDNS updater
  # whose token was cleared among them, config-render run again, the rest
  # started, each restarted whose unit or environment changed, or that
  # started before Podman's settings or a secret file it binds last did, and
  # each waited for until it is healthy (../tools/stack.sh).
  as_root "${ROOT}/../tools/stack.sh" "${ROOT}" up || return
  after="$(rendered_state)"
  if [[ -z "${after}" ]]; then
    echo "    could not read what config-render wrote: sudo ../tools/stack.sh . run config-render ls -R /out" >&2
    return 1
  fi
  state_after="$(reader_state)"
  for svc in "${TRACKED[@]}"; do
    line="$(grep "^${svc} " <<<"${state_after}")"
    # Absent, or started by this 'up', after config-render had finished.
    [[ -z "${line}" || "${line}" != "$(grep "^${svc} " <<<"${state_before}")" ]] && continue
    seen="$(awk -v k="${line}" '$1 " " $2 " " $3 == k {print $4}' "${READ_RECORD}" 2>/dev/null)"
    if [[ -z "${seen}" && -n "${before}" ]]; then
      start_ns="${line##* }"
      if [[ "${start_ns}" =~ ^[0-9]{19}$ && "$(tree_written "${before}" "${svc}")" -le ${start_ns} ]]; then
        seen="$(tree_hash "${before}" "${svc}")"
      fi
    fi
    if [[ -z "${seen}" ]]; then
      stale+=("${svc}"); why+=("${svc}: started before its files were last written, and what it read then is not recorded")
    elif [[ "${seen}" != "$(tree_hash "${after}" "${svc}")" ]]; then
      stale+=("${svc}"); why+=("${svc}: its configuration changed since it started")
    fi
  done
  if [[ ${#stale[@]} -eq 0 ]]; then
    echo "    every service that reads a render or a file from config/static has read the current one"
  else
    printf '    %s\n' "${why[@]}"
    echo "    restarting ${stale[*]}"
    as_root "${ROOT}/../tools/stack.sh" "${ROOT}" restart "${stale[@]}" || return
    state_after="$(reader_state)"
  fi
  if ! { record_readers "${state_after}" "${after}" > "${READ_RECORD}.new" &&
         mv -f "${READ_RECORD}.new" "${READ_RECORD}"; } 2>/dev/null; then
    echo "    note: ${READ_RECORD} could not be written, so the next stack step may recreate a reader that is already current"
  fi
}

# Once /etc/nftables.conf holds the gateway's ruleset, which only a 'keep'
# installs, the firewall step runs only when what it would install differs from
# what is installed, or the ruleset is not loaded: in a reload, in an install
# taken again and in one whose stack step ran it already. Applying it asks for
# 'keep' within 120 seconds and reloads every rule, a cost worth paying for a
# change and not for a re-run. 'make dmz' applies it regardless. A subshell, so
# .env never reaches the environment later steps inherit.
firewall_current() {
  (
    load_env "${ROOT}/.env"
    trusted_admin_lan || exit 1
    stage="$(mktemp -d)"
    trap 'rm -rf "${stage}"' EXIT
    render_trees "${ROOT}" "${stage}" nftables network >/dev/null || exit 1
    cat "${stage}/nftables/gateway.nft" > "${stage}/candidate"
    for part in standby iot geo; do
      if [[ -f "${stage}/nftables/${part}.nft" ]]; then
        cat "${stage}/nftables/${part}.nft" >> "${stage}/candidate"
      fi
    done
    same=0
    if cmp -s "${stage}/candidate" /etc/nftables.conf; then
      same=1
    else
      echo "    /etc/nftables.conf differs from what .env renders:"
      diff -U1 /etc/nftables.conf "${stage}/candidate" 2>&1 | sed -n '1,80p' | sed 's/^/      /'
    fi
    for unit in "${stage}"/network/*; do
      installed="/etc/systemd/network/$(basename "${unit}")"
      if ! cmp -s "${unit}" "${installed}"; then
        echo "    ${installed} differs from what .env renders:"
        diff -U1 "${installed}" "${unit}" 2>&1 | sed -n '1,40p' | sed 's/^/      /'
        same=0
      fi
    done
    # Without nftables.service's own stop, an nftables upgrade flushes
    # netavark's table and every ban, so a stop that differs is applied too.
    for f in "gateway-stop.nft|/etc/nftables-gateway-stop.nft" \
             "nftables.service.d/gateway.conf|/etc/systemd/system/nftables.service.d/gateway.conf"; do
      if ! cmp -s "${ROOT}/config/static/nftables/${f%%|*}" "${f#*|}"; then
        echo "    ${f#*|} is missing or differs from config/static/nftables/${f%%|*}"
        same=0
      fi
    done
    if [[ ${same} -eq 1 ]] && ! as_root nft list table inet gateway >/dev/null 2>&1; then
      echo "    the installed ruleset matches, but table inet gateway is not loaded"
      same=0
    fi
    # A DROP Docker's engine left on iptables' FORWARD policy, which outlives it
    # until a reboot, is dmz-setup.sh's to set back.
    if [[ ${same} -eq 1 ]] && grep -qx -- '-P FORWARD DROP' <<<"$(as_root iptables -S FORWARD 2>/dev/null)"; then
      echo "    the installed ruleset is loaded, but iptables' FORWARD policy is DROP, which drops the DMZ's forwarded traffic"
      same=0
    fi
    [[ ${same} -eq 1 ]]
  )
}

# Set once dmz-setup.sh has run here. The stack step runs the firewall step
# ahead of itself when the loaded ruleset leaves out a bridge, and an install's
# own firewall step, further on, would otherwise apply the same rules again and
# ask for 'keep' a second time.
FIREWALL_RAN=0

step_firewall() {
  local compare=0
  if [[ ${RELOAD} -eq 1 || ${FIREWALL_RAN} -eq 1 ]] || grep -qs '^table inet gateway ' /etc/nftables.conf; then
    compare=1
  fi
  if [[ ${compare} -eq 1 && ${DRY_RUN} -eq 1 ]]; then
    printf '    would run, if what it installs differs from what is loaded: as_root ./scripts/dmz-setup.sh\n'
    return 0
  fi
  if [[ ${compare} -eq 1 ]] && firewall_current; then
    skip "the ruleset and the network units already match .env, and the ruleset is loaded"
    return 0
  fi
  run as_root ./scripts/dmz-setup.sh || return
  [[ ${DRY_RUN} -eq 1 ]] || FIREWALL_RAN=1
  # The DDNS updater's last cycle ran under the ruleset this one replaced: on
  # the reload that first loads gw-ddns's rules, a first cycle that reached
  # nothing, and its next is five minutes away. Restarted, it runs one now.
  if [[ ${DRY_RUN} -eq 0 && "$(systemctl is-active gw-cloudflare-ddns.service 2>/dev/null)" == active ]]; then
    echo "    restarting gw-cloudflare-ddns, so its next cycle runs under this ruleset"
    as_root "${ROOT}/../tools/stack.sh" "${ROOT}" restart cloudflare-ddns >/dev/null || return 1
  fi
}

# AdGuard's wizard, completed from the host with .env's account, and the
# settings the estate depends on. An install whose wizard was done by hand
# and whose .env never named that account is left as it is, with a note:
# the account cannot be guessed, and AdGuard locks out a host that tries.
step_adguard() {
  if [[ ! -f .env ]] || ! grep -qE '^[[:space:]]*ADGUARD_USER=.' .env ||
     ! grep -qE '^[[:space:]]*ADGUARD_PASSWORD=.' .env; then
    skip "AdGuard's account is not in .env: put the one its wizard made there as ADGUARD_USER and ADGUARD_PASSWORD, then make adguard"
    return 0
  fi
  run as_root ./scripts/adguard-setup.sh
}

# Blocklists need AdGuard's admin account, which the adguard step makes on a
# new install. This never fails the install: it either applies them or
# explains when to.
# A reload leaves the blocklists as the operator keeps them and applies only
# what follows .env: the topics' lists and rules and the blocked services, from
# ADGUARD_BLOCK (docs/decisions.md, The household's blocked topics follow
# .env), and the rules for the vacuum, the television, the Quest, the work
# network and the media VM, from IOT_VACUUM_HOST, TV_HOST, QUEST_HOST,
# WORK_SUBNET and VM_MEDIA_HOST (docs/09-iot.md §6 and §8.3,
# docs/decisions.md, The Quest is refused Meta's shared CDN,
# docs/10-work-devices.md §7, docs/decisions.md, The media VM resolves the
# names its own scripts call).
step_filters() {
  local args=() what="blocklists, topics and the rules for the vacuum, the television, the Quest, the work network and the media VM"
  [[ ${RELOAD} -eq 1 ]] && args=(--rules) what="topics and the rules for the vacuum, the television, the Quest, the work network and the media VM"
  if [[ ! -f .env ]] || ! grep -qE '^[[:space:]]*ADGUARD_USER=.' .env; then
    skip "AdGuard's account is not in .env: run 'make adguard-filters' once it is"
    return 0
  fi
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would run: ./scripts/adguard-filters.sh%s\n' "${args[*]/#/ }"
    return 0
  fi
  ./scripts/adguard-filters.sh "${args[@]}" ||
    echo "    some or all of the ${what} did not apply, for the reasons above: make adguard-filters applies them once they are put right"
  return 0
}

# Last, since nothing on the Pi waits on it: Cloudflare holds all of it. A
# refused token, or a problem it reports, fails the step. Cloudflare out of
# reach changes nothing, and the next make reload asks again. Aliases on
# another mailbox stay there until make email MOVE=1 moves them, which sets
# EMAIL_MOVE. While EMAIL_SEND_FROM is set, the members' addresses are read
# from Authentik as root and piped to the tool, which makes each a
# destination that Cloudflare sends a reset to.
step_email() {
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would keep Email Routing for EMAIL_ALIAS_DOMAIN to .env while it is set, and Email Sending while EMAIL_SEND_FROM is\n'
    return 0
  fi
  local move=()
  [[ "${EMAIL_MOVE:-}" == 1 ]] && move=(--move)
  if [[ -n "$(env_value EMAIL_ALIAS_DOMAIN)" && -n "$(env_value EMAIL_SEND_FROM)" ]]; then
    as_root ./scripts/recovery-mail.sh members | python3 -I ../tools/email-aliases.py .env setup "${move[@]}" --members -
  else
    python3 -I ../tools/email-aliases.py .env setup "${move[@]}"
  fi
  case $? in
    0) return 0 ;;
    2) echo "    The next make reload asks again." >&2; return 0 ;;
    *) return 1 ;;
  esac
}

# Offers make <target> while the check that follows says a password others
# can read opens <account>, and names make <target> as the way to close it.
# Otherwise the check's own words say what to do. They are read as one line
# and folded at 74 columns, never inside a make command they name.
account_offer() {
  local who="$1" target="$2" what="$3" said rc yes
  shift 3
  said="$(as_root "$@" 2>&1)"; rc=$?
  said="$(tr -s ' \n' ' ' <<<"${said}")"
  case "${rc}" in
    0) echo "    ${who}: no password others can read opens it."; return 0 ;;
    1) printf '%s\n' "${said% }" | sed -E 's/\bmake ([a-z][a-z0-9-]*)/make\x01\1/g' | fold -s -w 74 |
         sed 's/ *$//; s/\x01/ /g; s/^/    /' ;;
    *) skip "whether a password others can read opens ${who} could not be told. sudo make smoke says once it can"; return 0 ;;
  esac
  [[ "${said}" == *"make ${target}"* ]] || return 0
  if ! on_terminal; then
    skip "not on a terminal, which make ${target} needs. sudo make smoke fails until it has run"
    return 0
  fi
  read -r -p "    Run make ${target} now, which ${what}? [Y/n] " yes || yes=n
  if [[ "${yes,,}" == n* ]]; then
    skip "make ${target} when you choose. sudo make smoke fails until it has run"
    return 0
  fi
  as_root "./scripts/${target}.sh"
}

# The two passwords the install leaves where others can read them: wg-easy's
# admin password in .env and its container's environment, and akadmin's
# bootstrap password in .env and the worker's. Each command shows its new
# password once, so a terminal alone is offered them. Both are offered even
# when the first fails, and make wg-easy-totp and make authentik-password run
# the same later (docs/01-install.md, Post-install).
step_accounts() {
  local failed=0
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would offer wg-easy'"'"'s TOTP and akadmin'"'"'s new password while a password others can read opens either\n'
    return 0
  fi
  account_offer "wg-easy's admin" wg-easy-totp "turns TOTP on and shows a new password once" \
    ./scripts/wg-easy-config.sh --check-password || failed=1
  account_offer akadmin authentik-password "shows akadmin's new password once" \
    ./scripts/authentik-password.sh --check || failed=1
  return "${failed}"
}

# This account's key on root@host, which the script logs in with. ssh-copy-id
# adds the keys the host does not take yet, asking for root's password once,
# which a fresh Proxmox host takes until the script's policy refuses it. A host
# that takes one already is left as it is, where ssh-copy-id would only warn
# that it skipped each key.
proxmox_key() {
  local host="$1"
  ssh -n -o BatchMode=yes -o ConnectTimeout=10 root@"${host}" true 2>/dev/null && return 0
  if ! compgen -G "${HOME}/.ssh/id_*.pub" >/dev/null; then
    echo "    This account has no SSH key, so ssh-keygen makes one. Its passphrase, which Enter leaves empty, is asked at each login."
    ssh-keygen -q -t ed25519 -f "${HOME}/.ssh/id_ed25519" || return 1
  fi
  cat <<'TRUST'
    If ssh asks whether to trust the host's key, compare its fingerprint with
    what ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub prints in the web
    UI's Shell.
TRUST
  ssh-copy-id root@"${host}" && return 0
  cat >&2 <<KEY
    This account's key is not on root@${host}. Once the host refuses passwords,
    add it in the web UI's Shell (docs/failure-modes.md), then run this step
    again.
KEY
  return 1
}

# The Proxmox host's own setup, last, so a host out of reach holds up nothing
# of this Pi's. A terminal alone is offered it: the host's first login asks
# for root's password and for trust in the host's key. make proxmox-host runs
# the same later (docs/08-proxmox.md §6).
step_proxmox() {
  local host yes
  host="$(env_value PROXMOX_HOST)"
  if [[ -z "${host}" ]]; then
    skip "PROXMOX_HOST is empty. Once the host is installed, set it, then make reload and make proxmox-host (docs/08-proxmox.md §13)"
    return 0
  fi
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would offer to set up the Proxmox host at %s over SSH, as make proxmox-host does\n' "${host}"
    return 0
  fi
  if ! on_terminal; then
    skip "not on a terminal, which the host's first login needs. make proxmox-host sets it up (docs/08-proxmox.md §6)"
    return 0
  fi
  read -r -p "    Set up the Proxmox host at ${host} now, over SSH? [Y/n] " yes || yes=n
  if [[ "${yes,,}" == n* ]]; then
    skip "make proxmox-host sets it up when you choose (docs/08-proxmox.md §6)"
    return 0
  fi
  proxmox_key "${host}" || return 1
  ./scripts/proxmox-ssh.sh
}

# The LAN VMs, last, once root on the host takes this account's key, which
# the proxmox step puts there. A terminal alone is offered them: they ask for
# what only the operator knows, and which VMs it wants. make proxmox-vm runs
# the same later (docs/08-proxmox.md §10). VMS_LEFT is set where every VM taken
# is installed and its last lines name something left for one, or for this Pi's
# smoke test. This run then ends on those lines, not on its own closing list.
VMS_LEFT=""
step_vms() {
  local host rc=0
  host="$(env_value PROXMOX_HOST)"
  if [[ -z "${host}" ]]; then
    skip "PROXMOX_HOST is empty, so the VMs wait for the host. make proxmox-vm makes them once it is set up (docs/08-proxmox.md §10)"
    return 0
  fi
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would offer to make and install the LAN VMs on the Proxmox host at %s, as make proxmox-vm does\n' "${host}"
    return 0
  fi
  if ! on_terminal; then
    skip "not on a terminal, which the VMs' questions need. make proxmox-vm makes them (docs/08-proxmox.md §10)"
    return 0
  fi
  if ! ssh -n -o BatchMode=yes -o ConnectTimeout=10 root@"${host}" true 2>/dev/null; then
    skip "root@${host} takes no key of this account's yet. make proxmox-host, then make proxmox-vm (docs/08-proxmox.md §10)"
    return 0
  fi
  ./scripts/vm-install.sh || rc=$?
  if [[ ${rc} -eq 3 ]]; then
    VMS_LEFT=", but for what the lines above name"
    progress_miss
    rc=0
  fi
  return "${rc}"
}

# --- driver -----------------------------------------------------------------

SELECTED=()
started=0
[[ -z "${FROM}" ]] && started=1
for entry in "${STEPS[@]}"; do
  name="${entry%%|*}"
  [[ -n "${FROM}" && "${name}" == "${FROM}" ]] && started=1
  [[ ${started} -eq 1 ]] || continue
  [[ -z "${ONLY}" || "${ONLY}" == "${name}" ]] || continue
  [[ ${RELOAD} -eq 1 && " env registry agekey preflight accounts proxmox vms " == *" ${name} "* ]] && continue
  SELECTED+=("${entry}")
done

if [[ ${RELOAD} -eq 1 ]]; then
  echo "Applying .env to the running install. The env, registry, agekey, preflight,"
  echo "accounts, proxmox and vms steps belong to an install and are left out, and the"
  echo "filters step writes the topics and the rules alone, not the blocklists."
fi
status=0

progress_start "${#SELECTED[@]}"
for entry in "${SELECTED[@]}"; do
  IFS='|' read -r name needs_root desc <<<"${entry}"

  label="${name}"
  [[ "${needs_root}" == "yes" ]] && label+=" (needs root)"
  progress_step "${label}" "${desc}"
  "step_${name}"
  rc=$?

  if [[ ${rc} -eq 10 ]]; then
    progress_end "paused after ${name}"
    echo "Stopping here: the next step needs your input."
    exit 0
  fi
  if [[ ${rc} -ne 0 ]]; then
    progress_fail "stopped at ${name}"
    if [[ "${name}" == vms ]]; then
      echo "This Pi's own steps are done. The lines above say what each VM still needs, and make proxmox-vm goes on with them." >&2
      echo "What is left to do by hand for this Pi is in docs/01-install.md, Post-install." >&2
    else
      echo "Step '${name}' failed (exit ${rc}). Fix it, then resume with:" >&2
      echo "  $(resume_at "${name}")" >&2
    fi
    status=1
    # Ctrl-C under sudo reaches the command alone, so its status tells the
    # caller.
    [[ ${rc} -ne 130 && ${rc} -ne 131 ]] || status=${rc}
    break
  fi
done
[[ ${status} -eq 0 ]] && progress_end "done${VMS_LEFT}"

# The reload scripts/vm-install.sh owes the VMs, where one of its own failed.
[[ ${status} -ne 0 || ${RELOAD} -eq 0 || ${DRY_RUN} -eq 1 ]] || rm -f .reload-due

# With VM_INSTALL=1 scripts/vm-install.sh runs this. It gives the VMs their
# values itself, and says as it ends what is left by hand.
if [[ ${status} -eq 0 && ${RELOAD} -eq 1 && "${VM_INSTALL:-}" == 1 ]]; then
  echo "Reload complete."
elif [[ ${status} -eq 0 && ${RELOAD} -eq 1 ]]; then
  cat <<'RELOADED'

Reload complete. What .env also names, and no script here can change:

  Router      PI_LAN_IP: its reservation, the WireGuard forward, the
              advertised DNS and the static route to the DMZ. WG_PORT: the
              one UDP forward. DMZ_SUBNET: the static route (docs/05-router.md)
  Public DNS  WG_HOST: an A record at the WAN address, DNS-only, which
              gw-cloudflare-ddns keeps while CF_DDNS_API_TOKEN is set. Its
              proxy status stays as you leave it. make wan checks it.
              DOMAIN: no address records at all, publicly
  AdGuard     a WG_HOST outside DOMAIN, if peers at home should reach wg0
              directly (docs/01-install.md, Changing .env after the install).
              The *.<domain> rewrite follows DOMAIN and PI_LAN_IP by itself
  Media VM    DOMAIN, MEDIA_SSO_SEED or a JELLYFIN_, HOMARR_, QUI_, AURRAL_
              or AUDIOBOOKSHELF_OIDC_CLIENT_SECRET set by hand: the same
              value in media/.env, the seed as SSO_SEED and a secret as
              <APP>_SSO_CLIENT_SECRET, then its make reload, and its
              make sso for Jellyfin
  Personal VM DOMAIN, PERSONAL_SSO_SEED or an <APP>_OIDC_CLIENT_SECRET
              of its clients set by hand: the same value in
              personal/.env, the seed as SSO_SEED and a secret as
              <APP>_SSO_CLIENT_SECRET, then its make reload
  VMs         DOMAIN, PI_LAN_IP, ADMIN_SUBNET or a VM's address
              (VM_APPS_HOST, VM_MEDIA_HOST, VM_PERSONAL_HOST): the same value
              in each VM's .env, then its make reload. A VM's address also
              needs the router's reservation, outside its DHCP pool
  Uptime Kuma UPTIME_KUMA_PASSWORD: the admin account's password, changed
              in Kuma's settings too, or the monitors step is refused
  ntfy        NTFY_PASSWORD, which the ntfy step put in ALERT_URL and
              HOUSEHOLD_ALERT_URL: each VM's make vm-env and env-import,
              then its make reload, and make proxmox-host for the Proxmox
              host. NTFY_READER_PASSWORD: each phone's sign-in
  Backups     BACKUP_AGE_RECIPIENT, which make age-key sets: each VM's
              make vm-env and env-import, then its make reload
  Email       EMAIL_FORWARD_TO: the link Cloudflare mails it, opened before
              any alias forwards there, then make email MOVE=1 for the
              aliases made before it
  Devices     DMZ hosts after a changed DMZ_PI_IP or PI_LAN_IP. WireGuard peers
              after a changed WG_HOST, WG_PORT, PI_LAN_IP or WG_SUBNET, which the
              vpn step lists above. An administrator's own device, given an
              address inside a changed WG_ADMIN_SUBNET in wg-easy
RELOADED
elif [[ ${status} -eq 0 && -n "${VMS_LEFT}" ]]; then
  echo "The lines above name what is left for the VMs or for this Pi's smoke test, with what does it."
  echo "What is left to do by hand for this Pi is in docs/01-install.md, Post-install."
elif [[ ${status} -eq 0 && -n "${ONLY}" ]]; then
  echo "Step '${ONLY}' done."
elif [[ ${status} -eq 0 ]]; then
  cat <<'DONE'

Setup complete. AdGuard needs nothing by hand: the adguard step completed its
wizard as 'admin' with ADGUARD_PASSWORD, and set its upstream, rate limit,
cache, rewrite and look. What is not automated, because it needs a browser or
a router:

  1. Router    docs/05-router.md: the WireGuard forward and nothing else,
               DHCP DNS = <PI_LAN_IP> alone
               (<DNS_VIP> alone once failover is on), VLAN 20, static route.
               Change the DNS once make smoke's DNS lines pass
  2. WG_HOST   make wan: the WAN address, whether a forward can reach the
               Pi through it, and the A record WG_HOST needs, DNS only.
               Then a peer on a phone, tested on mobile data
               (docs/02-networking.md, The endpoint from away)
  3. wg-easy   unless the accounts step ran it, make wg-easy-totp: TOTP on
               for admin, its key shown here as a QR code, and a new
               password shown once. WG_ADMIN_PASSWORD stays in .env as it
               is. sudo make smoke and the daily run fail until it is done.
               After that no script can write to wg-easy: make reload names
               any value to set by hand (docs/01-install.md)
  4. Authentik unless the accounts step ran it, make authentik-password: a
               new password for akadmin, shown once, and a value in .env
               that opens nothing. sudo make smoke and the daily run fail
               until it is done. Then sign in at https://auth.<domain> as
               akadmin and enrol a second factor. The routes, groups and
               Jellyfin's client are already there. make invite adds
               someone to the household (docs/01-install.md)
  5. Proxmox   optional, with PROXMOX_HOST set and its step run: the host's
               upgrade and reboot, then TOTP for root@pam. Its firewall,
               which the step turns on from .env, proved from a phone
               outside ADMIN_SUBNET (docs/08-proxmox.md §6 to §8). Each VM
               the vms step installed: its address reserved on the router
               for the MAC that step printed (docs/05-router.md §1)
  6. Standby   optional, and off while DNS_VIP and STANDBY_LAN_IP are empty.
               To turn it on: set both and make reload. Then build
               standby/ on a Pi Zero 2 W, put its AdGuard
               account in .env as STANDBY_ADGUARD_USER and
               STANDBY_ADGUARD_PASSWORD, copy its tls/adguard.crt here,
               naming it in STANDBY_ADGUARD_CERT, and make reload again.
               docs/07-standby.md §8

Then confirm the parts that fail silently:

  https://status.<domain>  Uptime Kuma, as admin with UPTIME_KUMA_PASSWORD:
                        every route, service and scheduled job, alerting
                        through ALERT_URL
  make smoke            does the running deployment actually work
  make failover-status  with failover on: who holds <DNS_VIP>, and does the
                        standby answer
  make cache-report     is anything using the proxy
  make drill            does the newest backup actually restore
  systemctl list-timers 'gateway-*'
DONE
fi
exit "${status}"
