#!/usr/bin/env bash
# The standby's install order, in one place.
#
# Bringing the standby up means running the steps below in an order that
# matters: Podman and the rest of the packages come first, at their floors.
# Podman's settings and the sb_dns bridge must exist before the firewall names
# the bridge. The firewall comes BEFORE the stack, the reverse of the gateway's
# order, so that AdGuard's first-run setup wizard, which hands the resolver to
# whoever completes it, with no login, is never reachable from the LAN. The
# adguard step completes it host-locally straight after. keepalived must not
# advertise for DNS_VIP until this AdGuard carries the rewrite and upstream it
# will serve, and the schedule watches all of it.
#
# Every step is idempotent and re-runnable. Run the whole thing, or one step:
#
#   ./scripts/setup.sh                 all steps, in order
#   ./scripts/setup.sh --list          what the steps are
#   ./scripts/setup.sh --only stack    just one
#   ./scripts/setup.sh --from adguard  that step and everything after it
#   ./scripts/setup.sh --dry-run       print what would run, change nothing
#
# Steps needing root call sudo themselves, so run this as the user who owns
# the checkout rather than as root.
#
# A step that fails stops the run, which exits 1. What a server outside the
# house did not give, a blocklist or the heartbeat's check, stops nothing: the
# run takes the rest, exits 3 and ends with what tries each again.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/progress.sh
source "${ROOT}/../tools/progress.sh" ||
  { echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2; exit 1; }

# name|needs root|description
STEPS=(
  "packages|yes|Podman and Debian's other packages at their floors (../tools/host-packages.sh)"
  "env|no|Create .env from the example and generate the AdGuard password"
  "preflight|no|Check for podman, python3, curl and openssl, and warn if nft or dig is missing"
  "validate|no|Check .env and what it makes, printing only what fails (scripts/validate.sh --install)"
  "host|yes|Podman's settings, sysctls, memory cgroup, radios, resolver, sb_dns, the OS baseline (scripts/host-prep.sh)"
  "firewall|yes|Static address and default-drop policy, auto-reverting (scripts/firewall-setup.sh)"
  "stack|yes|Pull the images, then start the units over the loaded firewall (../tools/stack.sh)"
  "adguard|no|Close AdGuard's setup wizard and apply the standby's settings and certificate (scripts/adguard-setup.sh)"
  "failover|yes|keepalived: take DNS_VIP whenever the Pi 4 cannot hold it (scripts/failover-setup.sh)"
  "heartbeat|no|The heartbeat's check on healthchecks.io, made from HEALTHCHECKS_API_KEY while HEARTBEAT_URL is empty (../tools/healthchecks.py)"
  "schedule|yes|Five-minute takeover watch and resource check, daily smoke test, alerts, heartbeat (scripts/schedule.sh)"
)

DRY_RUN=0
ONLY=""
FROM=""

usage() { sed -n '2,22p' "$0" | sed 's/^# \?//'; }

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
    --only) ONLY="${2:?--only needs a step name}"; shift ;;
    --from) FROM="${2:?--from needs a step name}"; shift ;;
    --list) list_steps; exit 0 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 1 ;;
  esac
  shift
done

# A loop, not a pipe into 'grep -q': under pipefail grep's early exit could
# fail the writer with SIGPIPE, rejecting a real step now and then.
is_step() { local e; for e in "${STEPS[@]}"; do [[ "${e%%|*}" == "$1" ]] && return 0; done; return 1; }
if [[ -n "${ONLY}" ]] && ! is_step "${ONLY}"; then
  echo "No such step: ${ONLY}" >&2; list_steps >&2; exit 1
fi
if [[ -n "${FROM}" ]] && ! is_step "${FROM}"; then
  echo "No such step: ${FROM}" >&2; list_steps >&2; exit 1
fi

skip() { printf '    skipped: %s\n' "$1"; }

# Root steps escalate individually rather than the whole script running as
# root, so .env and the checkout stay the user's who owns them.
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

# First: every later step runs something this installs. A changed pin moves
# at the next make setup (../tools/host-packages.txt).
step_packages() {
  local tool
  tool="$(cd "${ROOT}/.." && pwd)/tools/host-packages.sh"
  if [[ ! -x "${tool}" ]]; then
    echo "    tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2
    return 1
  fi
  run as_root "${tool}" "${ROOT}"
}

step_env() {
  if [[ -f .env ]]; then
    skip ".env already exists, not touching it"
    return 0
  fi
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would create .env from .env.example and generate ADGUARD_PASSWORD\n'
    return 0
  fi

  # base64's alphabet has no '$', which the gateway's stacks would interpolate
  # when it sends this password in the sync, and 18 bytes give 24 characters,
  # well over AdGuard's minimum of 8.
  local password
  password="$(openssl rand -base64 18 | tr -d '\n')" || password=""
  if [[ ${#password} -lt 24 ]]; then
    echo "    could not generate a password with openssl; .env not created" >&2
    return 1
  fi

  cp .env.example .env
  chmod 600 .env
  # The password travels in the environment, which only this user and root can
  # read, never on a command line, which every local user can.
  NEW_ADGUARD_PASSWORD="${password}" python3 - <<'PY' || { rm -f .env; return 1; }
import os, re, pathlib
p = pathlib.Path(".env"); s = p.read_text()
s = re.sub(r"(?m)^ADGUARD_PASSWORD=.*$", "ADGUARD_PASSWORD=" + os.environ["NEW_ADGUARD_PASSWORD"], s)
s = re.sub(r"(?m)^ADGUARD_USER=[ \t]*$", "ADGUARD_USER=admin", s)
if not re.search(r"(?m)^ADGUARD_PASSWORD=.", s):
    raise SystemExit(".env.example has no ADGUARD_PASSWORD= line")
p.write_text(s)
PY

  cat <<'NEXT'
    .env created at mode 600, with ADGUARD_PASSWORD generated and ADGUARD_USER
    set to 'admin' unless the example named someone else. adguard-setup.sh
    creates AdGuard's account from these two.

    Still to do by hand, because only you know them, and they must match the
    gateway's .env exactly where the names are shared:
      LAN_IF              this Zero's USB Ethernet adapter (ip -br link)
      LAN_SUBNET, ROUTER_IP, PI_LAN_IP, ADMIN_SUBNET, DOMAIN
      STANDBY_LAN_IP      this Zero's own address
      DNS_VIP             the floating address the router's DHCP advertises
      IOT_SUBNET          the gateway's when it has an IoT network, else empty
      WORK_SUBNET         the gateway's when it has a work network, else empty
      ALERT_URL           optional: its own ntfy topic, not the gateway's
      HEARTBEAT_URL       optional: its own healthchecks check, not the gateway's,
      HEALTHCHECKS_API_KEY  or a project's key, from which setup makes that check

    Then, on the Pi 4, copy this file's ADGUARD_USER and ADGUARD_PASSWORD into
    the gateway's .env as STANDBY_ADGUARD_USER and STANDBY_ADGUARD_PASSWORD.

    Then re-run: ./scripts/setup.sh --from preflight
NEXT
  return 10   # stop the run: the operator has to edit .env before anything else
}

step_preflight() {
  local missing=0 tool
  for tool in podman python3 curl openssl; do
    command -v "${tool}" >/dev/null || { echo "    missing: ${tool}"; missing=1; }
  done
  # Needed by later steps rather than this one, so they are reported now
  # instead of failing halfway through a firewall change.
  command -v nft >/dev/null ||
    echo "    WARNING: nft absent. The firewall step needs it: sudo apt install nftables"
  command -v dig >/dev/null ||
    echo "    WARNING: dig absent. keepalived's probes need it (the failover step installs bind9-dnsutils)"
  if [[ ${missing} -ne 0 ]]; then
    echo "    Install the missing tools and re-run: ./scripts/setup.sh --only packages installs them." >&2
    return 1
  fi
  echo "    prerequisites present"
}

step_validate() { run ./scripts/validate.sh --install; }
step_host()     { run as_root ./scripts/host-prep.sh; }

# Once /etc/nftables.conf holds this host's table, which only a 'keep' installs,
# the step runs only where firewall-setup.sh --check says that the host has
# anything else. Applying it asks twice, the second time for 'keep' within 120
# seconds, which ends a run nobody is watching, a reinstall's among them.
# 'make firewall' applies it regardless.
step_firewall() {
  local out
  if [[ ${DRY_RUN} -eq 0 ]] && grep -qs '^table inet standby ' /etc/nftables.conf; then
    if out="$(as_root ./scripts/firewall-setup.sh --check 2>&1)"; then
      skip "${out}"
      return 0
    fi
    sed 's/^/    /' <<<"${out}"
  fi
  run as_root ./scripts/firewall-setup.sh
}

# The firewall-first order holds for --only stack and --from stack too: without
# table inet standby, AdGuard's first start serves its unauthenticated setup
# wizard to the whole LAN.
step_stack() {
  if [[ ${DRY_RUN} -eq 0 ]] && ! as_root nft list table inet standby >/dev/null 2>&1; then
    echo "    table inet standby is not loaded, or could not be read as root: AdGuard's setup" >&2
    echo "    wizard would be open to the LAN. Run the firewall step first (--from firewall)." >&2
    return 1
  fi
  run as_root "${ROOT}/../tools/stack.sh" "${ROOT}" pull &&
    run as_root "${ROOT}/../tools/stack.sh" "${ROOT}" up
}

# What the run goes on without: what tries it again, and what it is.
missed=()
miss() { missed+=("$(printf '%s\n      %s' "$1" "$2")"); progress_miss; }

step_adguard() {
  run ./scripts/adguard-setup.sh
  case $? in
    0) ;;
    3) miss "make adguard" "each blocklist the adguard step could not add" ;;
    *) return 1 ;;
  esac
}
step_failover() { run as_root ./scripts/failover-setup.sh; }
step_schedule() { run as_root ./scripts/schedule.sh; }

# Before the schedule step, which installs the timer that pings what this
# stores. A refused key fails the step. healthchecks.io out of reach leaves .env
# as it was, for this step to ask again.
step_heartbeat() {
  if [[ ${DRY_RUN} -eq 1 ]]; then
    printf '    would make the heartbeat check from HEALTHCHECKS_API_KEY while HEARTBEAT_URL is empty\n'
    return 0
  fi
  python3 -I ../tools/healthchecks.py .env standby
  case $? in
    0) ;;
    2) miss "./scripts/setup.sh --from heartbeat" "the heartbeat's check, and its timer" ;;
    *) return 1 ;;
  esac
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
  SELECTED+=("${entry}")
done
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
    echo "Step '${name}' failed (exit ${rc}). Fix it, then resume with:" >&2
    echo "  ./scripts/setup.sh $([[ -n "${ONLY}" ]] && echo --only || echo --from) ${name}" >&2
    status=1
    break
  fi
done
if [[ ${status} -eq 0 ]]; then
  if (( ${#missed[@]} )); then
    progress_end "done, but for ${#missed[@]} of its steps"
  else
    progress_end "done"
  fi
  cat <<'DONE'

What is left happens on the gateway and the router:

  1. Gateway   in gateway/.env, set STANDBY_ADGUARD_USER and
               STANDBY_ADGUARD_PASSWORD to this standby's ADGUARD_USER and
               ADGUARD_PASSWORD, copy tls/adguard.crt (never a key) to the
               Pi 4 and name it there as STANDBY_ADGUARD_CERT, then on the Pi 4:
                 sudo ./scripts/schedule.sh   (installs the 15-minute sync)
                 make standby-sync            (the first push, verified)
               From then on, edit AdGuard on the Pi, never here: the next
               sync overwrites this standby's rewrites, rules and clients.
  2. Router    DHCP DNS = <DNS_VIP> and nothing else; <STANDBY_LAN_IP> and
               <DNS_VIP> outside the pool, <STANDBY_LAN_IP> reserved to this
               Zero's adapter (docs/05-router.md in the gateway repository)
  3. Reboot    only if the controller check below says so: host-prep.sh
               stops the run for its own reboot, so this is a leftover

Then confirm the parts that fail silently:

  make smoke            can this standby take over right now
  make status           keepalived's state and who holds <DNS_VIP>
  make failover-status  on the Pi 4: the holder, and whether this standby answers
  systemctl list-timers 'standby-*'
DONE
  if [[ ${DRY_RUN} -eq 0 && -r /sys/fs/cgroup/cgroup.controllers ]] &&
     ! grep -qw memory /sys/fs/cgroup/cgroup.controllers; then
    echo
    echo "REBOOT NEEDED: the memory cgroup controller is not active yet (sudo reboot)."
  fi
fi
if (( ${#missed[@]} )); then
  (( status )) || status=3
  {
    echo
    echo "The run went on without these, for want of an answer from outside the house. What"
    echo "tries each again:"
    printf '  %s\n' "${missed[@]}"
  } >&2
fi
exit "${status}"
