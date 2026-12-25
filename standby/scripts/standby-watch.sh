#!/usr/bin/env bash
# Says, by failing, that this standby is doing its job: holding DNS_VIP because
# the Pi 4 cannot. Run every five minutes by standby-watch.timer, which
# scripts/schedule.sh installs with OnFailure=standby-alert@%n.service, so the
# failure reaches ALERT_URL through alert.sh. It is the only thing that tells
# anyone the Pi 4 is off: the Pi cannot report its own absence.
#
# It fails, with one line saying why, when:
#   - this host holds DNS_VIP: the Pi 4 is down, unhealthy or handed over.
#     While the Pi still answers the rewrite probe at PI_LAN_IP, the line says
#     which: a split-brain confirmed by a second ARP reply for DNS_VIP, the
#     Pi's Unbound failing, or else its clock, a handover or VRRP not arriving.
#   - keepalived is not active, is in FAULT, or has dropped a track script,
#     so this standby could not take DNS_VIP when it had to.
# It exits 0, and forgets when the takeover began, otherwise.
#
# Hysteresis lives in alert.sh, not here: a first failure is held and only a
# second consecutive one is reported. A Pi 4 `make restart` or `make update`
# hands DNS_VIP here for a minute or two and is seen by at most one run, so it
# pages nobody. A takeover is reported once it has lasted five to ten minutes.
# keepalived's own fall/rise counts already damp a flapping probe.
#
# Deliberately not a keepalived notify script: keepalived kills its notify
# processes when it stops, runs them as keepalived_script, and a notification
# fired from inside it cannot leave a failed unit behind when delivery fails.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

for var in DNS_VIP LAN_IF PI_LAN_IP DOMAIN; do
  [[ -n "${!var:-}" ]] || { echo "${var} is unset in .env: nothing can be watched." >&2; exit 1; }
done
# load_env keeps a trailing space or CR, and ip matches nothing with one, nor
# on an interface that is not there: either would read as DNS_VIP not held.
[[ "${DNS_VIP}" =~ ^((0|[1-9][0-9]{0,2})\.){3}(0|[1-9][0-9]{0,2})$ ]] ||
  { echo "DNS_VIP '${DNS_VIP}' in .env is not a dotted quad: it cannot be watched." >&2; exit 1; }
ip link show "${LAN_IF}" >/dev/null 2>&1 ||
  { echo "LAN_IF '${LAN_IF}' is not an interface here: DNS_VIP on it cannot be watched." >&2; exit 1; }

STATE_DIR=/var/lib/standby-alert
SINCE="${STATE_DIR}/vip-since"
mkdir -p "${STATE_DIR}"
chmod 0700 "${STATE_DIR}"

# The installed copy is the one keepalived runs. The checkout's is identical and
# serves before failover-setup.sh has installed it.
HEALTH=/etc/keepalived/dns-health.sh
[[ -x "${HEALTH}" ]] || HEALTH="${ROOT}/config/static/keepalived/dns-health.sh"

# The lines keepalived writes when it drops part of its configuration and runs
# on without it, the same list the gateway's smoke.sh reads.
KA_DROPPED='Disabling track script|track script .* not found|SECURITY VIOLATION|Unsafe permissions'
KA_DROPPED+='|Unable to set default user|Unable to set uid|not executable for uid|Cannot find script'
KA_DROPPED+='|Permissions failure for script|Unable to access script| - removing'

reasons=()
journal="its journal clean"

if ! systemctl is-active --quiet keepalived 2>/dev/null; then
  reasons+=("keepalived is not active on this standby: it cannot take DNS_VIP if the Pi 4 fails (make failover)")
else
  # Only the running process counts: a line from before the last restart
  # describes a configuration that is no longer loaded.
  inv="$(systemctl show -p InvocationID --value keepalived 2>/dev/null)"
  ka_log=""
  [[ -n "${inv}" ]] &&
    ka_log="$(journalctl -q -o cat --no-pager "_SYSTEMD_INVOCATION_ID=${inv}" 2>/dev/null)"
  # Nor does a line from before the last reload, which keeps the invocation:
  # make failover reloads, so a complaint it has since fixed would otherwise
  # page every hour until a restart. The VRRP child logs a bare "Reloading" and
  # then reads the whole configuration again (keepalived 2.3.3
  # keepalived/vrrp/vrrp_daemon.c:824). The parent's own "Reloading ..." is no
  # boundary, since a change it refuses reaches no child. The state is kept
  # across a reload, so it is read from the whole run. The lines are kept by
  # index: appending each to one string is quadratic under mawk, Debian's awk.
  ka_loaded="${ka_log}"
  if grep -qx 'Reloading' <<<"${ka_log}"; then
    journal+=" since its last reload"
    ka_loaded="$(awk '$0 == "Reloading" { n = 0 } { kept[++n] = $0 } END { for (i = 1; i <= n; i++) print kept[i] }' <<<"${ka_log}")"
  fi
  if [[ -z "${ka_log}" ]]; then
    # journald's size cap can rotate the start-up lines away on a long run. That
    # leaves nothing to judge, which is said rather than counted as clean.
    echo "note: keepalived's journal for its current run is empty or rotated. Its start-up checks were not re-read"
    journal="its journal not re-read"
  else
    dropped="$(grep -E "${KA_DROPPED}" <<<"${ka_loaded}" | sort -u | head -n 1)"
    [[ -n "${dropped}" ]] &&
      reasons+=("keepalived is active but dropped part of its configuration and runs on without it: ${dropped}")
    state="$(grep -oE 'Entering (MASTER|BACKUP|FAULT) STATE' <<<"${ka_log}" | tail -n1 | awk '{print $2}')"
    [[ "${state}" == FAULT ]] &&
      reasons+=("keepalived is in FAULT: ${LAN_IF} is down or the instance cannot run, so this standby cannot hold DNS_VIP")
  fi
fi

if grep -qF " ${DNS_VIP}/" < <(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null); then
  now="$(date +%s)"
  first="$(cat "${SINCE}" 2>/dev/null)"
  if [[ ! "${first}" =~ ^[0-9]+$ ]]; then
    first="${now}"
    echo "${first}" > "${SINCE}"
  fi
  held="for $(( (now - first) / 60 )) min, since $(date -d "@${first}" '+%F %H:%M')"

  # The Pi's own AdGuard, asked at its own address the way keepalived there asks
  # it. Its rewrite needs no Unbound, so answering means only that the Pi and
  # its AdGuard are up: the Pi may still have yielded for its Unbound or its
  # clock, or on purpose, or VRRP may not be passing between the two. The
  # unbound probe, asked through that AdGuard, separates a failing Unbound from
  # the rest.
  if sh "${HEALTH}" adguard "${PI_LAN_IP}" "vrrp-probe.${DOMAIN}" "${PI_LAN_IP}"; then
    confirmed=0
    # iputils' arping -D exits 1 when anyone else answers ARP for the address,
    # which turns an inferred split-brain into an observed one.
    if command -v arping >/dev/null 2>&1 && grep -qi iputils < <(arping -V 2>&1); then
      dad="$(arping -D -c 2 -I "${LAN_IF}" "${DNS_VIP}" 2>&1)"
      if [[ $? -eq 1 ]]; then
        confirmed=1
        macs="$(grep -oE '\[[0-9A-Fa-f:]{17}\]' <<<"${dad}" | sort -u | tr '\n' ' ')"
      fi
    fi
    if [[ ${confirmed} -eq 1 ]]; then
      reasons+=("split-brain CONFIRMED: this standby holds DNS_VIP ${DNS_VIP} (${held}) and ${macs:-another host }also answers ARP for it")
    elif ! sh "${HEALTH}" unbound "${PI_LAN_IP}"; then
      reasons+=("standby is serving DNS: the Pi 4's AdGuard answers at ${PI_LAN_IP} but its Unbound does not (alive.gw-health), so it yielded. DNS_VIP ${DNS_VIP} held here ${held}")
    else
      reasons+=("this standby holds DNS_VIP ${DNS_VIP} (${held}) while the Pi 4 answers at ${PI_LAN_IP}: its clock probe is failing, it handed over (make handover), or VRRP is not reaching it (split-brain not confirmed)")
    fi
  else
    reasons+=("standby is serving DNS: the Pi 4 is down, unhealthy or handed over. DNS_VIP ${DNS_VIP} is held here ${held}")
  fi
else
  rm -f "${SINCE}"
fi

if [[ ${#reasons[@]} -eq 0 ]]; then
  echo "OK: DNS_VIP is not held here. keepalived is active, ${journal}, ready to take it"
  exit 0
fi
printf '%s\n' "${reasons[@]}"
exit 1
