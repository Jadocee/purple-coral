#!/usr/bin/env bash
# Moves DNS_VIP to the standby for planned work on this Pi, gives it back, and
# says who holds it.
#
#   ./scripts/failover-ctl.sh handover   the standby takes DNS_VIP (FORCE=1 skips its health check)
#   ./scripts/failover-ctl.sh reclaim    this Pi takes it back, after preempt_delay
#   ./scripts/failover-ctl.sh status     keepalived's state, the holder, the flag, the probes
#
# Handover never stops keepalived. It writes 1 to the track file, which takes
# this Pi from 150 to 50: a healthy standby (100) takes over without a gap, and
# with no healthy standby this Pi simply keeps DNS_VIP, because nothing else is
# advertising. Checking the standby first turns that quiet non-event into a
# refusal, so `make restart` and restore.sh know whether the LAN is covered.
# A keepalived restart or a reboot resets the flag to 0. docs/07-standby.md.
#
# On a Pi where failover-setup.sh has not run, or where failover is off
# (DNS_VIP and STANDBY_LAN_IP empty), every action says so and exits 0, so the
# Makefile's wrappers work without a standby.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() { sed -n '2,18p' "$0" | sed 's/^# \?//'; }

ACTION="${1:-}"
case "${ACTION}" in
  handover|reclaim|status) ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
[[ "${ACTION}" == status ]] || require_root
load_env "${ROOT}/.env"

if [[ -z "${DNS_VIP:-}" && -z "${STANDBY_LAN_IP:-}" ]]; then
  case "${ACTION}" in
    handover) echo "Failover is off, so nothing takes DNS meanwhile: LAN lookups wait for this Pi's AdGuard." ;;
    reclaim)  echo "Failover is off. There is nothing to reclaim." ;;
    status)   echo "failover:    off (DNS_VIP and STANDBY_LAN_IP are empty in .env). The LAN resolves through ${PI_LAN_IP:-PI_LAN_IP} alone" ;;
  esac
  exit 0
fi

for var in DNS_VIP STANDBY_LAN_IP LAN_IF PI_LAN_IP DOMAIN; do
  [[ -n "${!var:-}" ]] || { echo "${var} is unset in .env." >&2; exit 1; }
done

FLAG=/etc/keepalived/handover
# The installed copy is the one keepalived runs. The checkout's is identical,
# and serves before failover-setup.sh has installed it.
HEALTH=/etc/keepalived/dns-health.sh
[[ -x "${HEALTH}" ]] || HEALTH="${ROOT}/config/static/keepalived/dns-health.sh"
PROBE="vrrp-probe.${DOMAIN}"
WAIT=15

keepalived_up() {
  command -v keepalived >/dev/null 2>&1 && systemctl is-active --quiet keepalived 2>/dev/null
}

holds_vip() {
  grep -qF " ${DNS_VIP}/" < <(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null)
}

neigh_mac() {
  ip neigh show "$1" dev "${LAN_IF}" 2>/dev/null |
    awk '{ for (i = 1; i < NF; i++) if ($i == "lladdr") { print $(i + 1); exit } }'
}

# Not held here, so the only other node that should hold it is the standby. A
# query to DNS_VIP fills the neighbour table, and a MAC matching the standby's
# confirms the inference rather than assuming it.
vip_holder() {
  if holds_vip; then
    echo "this Pi (${PI_LAN_IP})"
    return
  fi
  dig +tcp +time=2 +tries=1 +short "${PROBE}" "@${DNS_VIP}" >/dev/null 2>&1 || true
  local vip_mac standby_mac
  vip_mac="$(neigh_mac "${DNS_VIP}")"
  standby_mac="$(neigh_mac "${STANDBY_LAN_IP}")"
  if [[ -z "${vip_mac}" ]]; then
    echo "nobody: no host on ${LAN_IF} answers ARP for ${DNS_VIP}"
  elif [[ -z "${standby_mac}" ]]; then
    echo "the standby, by inference: ${vip_mac} answers, which is not this Pi, and ${STANDBY_LAN_IP}'s MAC is not known here to confirm it"
  elif [[ "${vip_mac}" == "${standby_mac}" ]]; then
    echo "the standby (${STANDBY_LAN_IP}, ${vip_mac})"
  else
    echo "an UNEXPECTED host, ${vip_mac}: neither this Pi nor the standby (${standby_mac})"
  fi
}

# Unbound on the standby is not reachable from the LAN, so its own probe cannot
# run from here. alive.gw-health asked through the standby's AdGuard crosses the
# same path a client's query does, and a TTL-0 answer is never served from
# AdGuard's cache, so it proves the standby's Unbound is answering.
standby_probes() {
  if ! command -v dig >/dev/null 2>&1; then
    echo "  not checked  dig is not installed (apt install bind9-dnsutils)"
    return 1
  fi
  local rc=0
  if sh "${HEALTH}" adguard "${STANDBY_LAN_IP}" "${PROBE}" "${PI_LAN_IP}"; then
    echo "  PASS  AdGuard at ${STANDBY_LAN_IP} answers ${PROBE} with ${PI_LAN_IP}"
  else
    echo "  FAIL  AdGuard at ${STANDBY_LAN_IP} does not answer ${PROBE} with ${PI_LAN_IP}"
    rc=1
  fi
  if sh "${HEALTH}" unbound "${STANDBY_LAN_IP}"; then
    echo "  PASS  alive.gw-health through ${STANDBY_LAN_IP} answers 127.0.0.53 (its Unbound is up)"
  else
    echo "  FAIL  alive.gw-health through ${STANDBY_LAN_IP} does not answer 127.0.0.53"
    rc=1
  fi
  return "${rc}"
}

do_handover() {
  if ! keepalived_up; then
    echo "keepalived is not running on this Pi, so there is no DNS_VIP to hand over."
    echo "Nothing covers the LAN's DNS while this Pi's AdGuard is down. (make failover installs it.)"
    return 0
  fi

  echo "Checking the standby before handing DNS_VIP to it:"
  local answering=1
  if ! standby_probes; then
    answering=0
    if [[ "${FORCE:-}" != 1 ]]; then
      cat >&2 <<REFUSE

Refusing: the standby is not answering as it must, so DNS_VIP would either stay
here or move to a resolver that cannot serve the LAN. Fix the standby, or
override with FORCE=1 if you have checked it another way.
REFUSE
      return 1
    fi
    cat >&2 <<'FORCED'

******************************************************************************
  FORCE=1: handing over to a standby that FAILED its probes. If it takes
  DNS_VIP, LAN clients may get no answers, or wrong ones, until 'make reclaim'.
******************************************************************************
FORCED
  fi

  # Interrupted before the standby has taken over: a Ctrl-C, or a dropped SSH
  # session: the flag would stay at 1 and hand DNS_VIP over later, unasked.
  # The handler ignores further signals, so a second Ctrl-C cannot cut it short.
  trap 'trap "" INT TERM HUP PIPE
        printf "0\n" >"${FLAG}"
        echo "Interrupted: the handover flag is back at 0, so this Pi keeps DNS_VIP." >&2
        exit 130' INT TERM HUP
  printf '1\n' >"${FLAG}"
  local waited=0
  while holds_vip && [[ ${waited} -lt ${WAIT} ]]; do
    sleep 1
    waited=$((waited + 1))
  done
  if holds_vip; then
    # Left at 1 the flag would hand over to whatever appears next, unasked.
    printf '0\n' >"${FLAG}"
    echo "DNS_VIP is still on this Pi after ${WAIT} s: the standby did not take it." >&2
    if [[ ${answering} -eq 1 ]]; then
      echo "Its DNS answers, so look at its keepalived, and at whether its firewall" >&2
      echo "admits VRRP from ${PI_LAN_IP}." >&2
    else
      echo "It failed its probes too, so it is most likely down." >&2
    fi
    echo "The handover flag is back at 0. This Pi keeps DNS_VIP." >&2
    trap - INT TERM HUP
    return 1
  fi
  trap - INT TERM HUP
  echo
  echo "Handed over after ${waited} s. DNS_VIP is held by $(vip_holder)."
  echo "When the work is done: make reclaim"
}

do_reclaim() {
  if ! keepalived_up; then
    echo "keepalived is not running on this Pi. There is nothing to reclaim."
    return 0
  fi
  printf '0\n' >"${FLAG}"
  if holds_vip; then
    echo "Handover flag cleared. This Pi holds DNS_VIP."
  else
    echo "Handover flag cleared. This Pi takes DNS_VIP back once its probes pass"
    echo "and preempt_delay (30 s) has run. Until then it is held by $(vip_holder)."
  fi
}

do_status() {
  if ! command -v keepalived >/dev/null 2>&1; then
    echo "keepalived:  not installed. Failover is not set up (make failover)"
  elif ! systemctl is-active --quiet keepalived 2>/dev/null; then
    echo "keepalived:  installed but NOT running. Nothing holds DNS_VIP from this Pi"
  else
    local last
    last="$(journalctl -u keepalived -b --no-pager 2>/dev/null |
            grep -E 'Entering .* STATE' | tail -n1)" || last=""
    echo "keepalived:  running. Last transition this boot: ${last:-none readable (try with sudo)}"
  fi

  echo "DNS_VIP:     ${DNS_VIP}, held by $(vip_holder)"

  local flag=""
  [[ -r "${FLAG}" ]] && flag="$(tr -d '[:space:]' <"${FLAG}")"
  case "${flag}" in
    0) echo "handover:    0 (normal: this Pi leads while healthy)" ;;
    1) echo "handover:    1 (handed over: this Pi yields to a healthy standby, make reclaim)" ;;
    "") echo "handover:    no flag at ${FLAG}" ;;
    *) echo "handover:    '${flag}' (unexpected)" ;;
  esac

  echo "standby:     ${STANDBY_LAN_IP}"
  standby_probes || true

  echo "this Pi:"
  if command -v dig >/dev/null 2>&1; then
    local name
    local -a args
    for name in adguard unbound clock; do
      case "${name}" in
        adguard) args=("${PI_LAN_IP}" "${PROBE}" "${PI_LAN_IP}") ;;
        unbound) args=(172.28.1.53) ;;
        clock)   args=() ;;
      esac
      if sh "${HEALTH}" "${name}" "${args[@]}"; then
        echo "  PASS  ${name}"
      else
        echo "  FAIL  ${name} (costs this Pi its weight, docs/07-standby.md)"
      fi
    done
  else
    echo "  not checked  dig is not installed"
  fi
}

"do_${ACTION}"
