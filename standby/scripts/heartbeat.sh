#!/usr/bin/env bash
# Tells HEARTBEAT_URL every five minutes that this standby is healthy, or what
# is wrong with it. Run by standby-heartbeat.timer, which scripts/schedule.sh
# installs only while HEARTBEAT_URL is set. Adapted from the gateway's
# heartbeat.sh.
#
# standby-watch reports the Pi 4 going away, and alert.sh a unit that ran and
# failed. Neither can report this host being off, a power cut or a WAN outage:
# those are silence, which looks like everything working. HEARTBEAT_URL is a
# check on healthchecks.io, or on an instance of it outside the house, which
# expects a ping every five minutes and alerts once one is later than its
# grace time. It is this host's own check, never the gateway's: one check
# pinged by both stays up while either lives, and hides the other's silence.
#
# The success ping is sent only while this standby could take DNS over, each
# probe bounded and none needing the WAN:
#   - its AdGuard answers the *.DOMAIN rewrite on STANDBY_LAN_IP:53, and its
#     Unbound alive.gw-health behind it, asked with keepalived's probe script
#     and names, which adguard-setup.sh keeps out of the query log.
#   - NTP has set its clock since it booted, asked with the same script, as
#     Unbound refuses signed names against a clock that is wrong.
#   - keepalived is active.
# Holding DNS_VIP is not a fault here: it is this host doing its job, and
# standby-watch reports it. Otherwise the reasons go to HEARTBEAT_URL/fail,
# which alerts at once. A first failed run goes to /log instead, which
# healthchecks records without changing the check's state (healthchecks v4.4
# hc/api/models.py L517-L539): a sync that rebuilds AdGuard's filters, or a
# `make restart`, fails one run and should page nobody.
#
# It exits non-zero only when HEARTBEAT_URL could not be told, and OnFailure=
# reports that through ALERT_URL. The body is the reasons alone: names, never
# an address or a log line, and far below healthchecks' default 10,000-byte
# PING_BODY_LIMIT (hc/settings.py L272).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

if [[ -z "${HEARTBEAT_URL:-}" ]]; then
  echo "HEARTBEAT_URL is unset. Nothing was sent, and nothing off this host expects it." >&2
  exit 1
fi

STATE_DIR=/var/lib/standby-heartbeat
mkdir -p "${STATE_DIR}"
chmod 0700 "${STATE_DIR}"
counter="${STATE_DIR}/failures"

# The installed copy is the one keepalived runs. The checkout's is identical and
# serves before failover-setup.sh has installed it.
HEALTH=/etc/keepalived/dns-health.sh
[[ -x "${HEALTH}" ]] || HEALTH="${ROOT}/config/static/keepalived/dns-health.sh"

reasons=()

if ! command -v dig >/dev/null 2>&1; then
  reasons+=("dig is not installed, so this AdGuard could not be asked (make packages installs it)")
elif ! timeout 10 sh "${HEALTH}" adguard "${STANDBY_LAN_IP}" "vrrp-probe.${DOMAIN}" "${PI_LAN_IP}"; then
  reasons+=("this AdGuard does not answer the *.DOMAIN rewrite on STANDBY_LAN_IP:53")
elif ! timeout 10 sh "${HEALTH}" unbound "${STANDBY_LAN_IP}"; then
  reasons+=("this Unbound does not answer alive.gw-health behind AdGuard on STANDBY_LAN_IP:53")
fi

timeout 10 sh "${HEALTH}" clock ||
  reasons+=("NTP has not set this standby's clock since it booted, so its Unbound may refuse signed names, and it bids 60 lower")

systemctl is-active --quiet keepalived 2>/dev/null ||
  reasons+=("keepalived is not active, so this standby cannot take DNS_VIP if the Pi 4 fails")

# The URL goes in on stdin rather than argv, as alert.sh sends ALERT_URL: the
# check's UUID is all anyone needs to report this host healthy. Each attempt is
# bounded, and --retry repeats only what curl counts as transient, so a check
# that no longer exists (404) fails at once. POST, because a check can be set to
# ignore every other method (hc/api/views.py L216-L217).
send() {  # send ENDPOINT BODY
  printf 'url = "%s%s"\n' "${HEARTBEAT_URL%/}" "$1" |
    curl -K - --silent --show-error --fail --max-time 10 --retry 3 --retry-connrefused \
         --data-binary "$2" -o /dev/null
}

if [[ ${#reasons[@]} -eq 0 ]]; then
  rm -f "${counter}"
  if send "" ""; then
    echo "OK: AdGuard and Unbound answer, the clock is set and keepalived is active. HEARTBEAT_URL told"
    exit 0
  fi
  echo "healthy, but HEARTBEAT_URL could not be told" >&2
  exit 1
fi

count="$(cat "${counter}" 2>/dev/null)"
[[ "${count}" =~ ^[0-9]+$ ]] || count=0
count=$((count + 1))
echo "${count}" >"${counter}"
endpoint=/fail
(( count < 2 )) && endpoint=/log
printf '%s\n' "${reasons[@]}"
if send "${endpoint}" "$(printf '%s\n' "${reasons[@]}")"; then
  if [[ "${endpoint}" == /log ]]; then
    echo "unhealthy for the first run in a row: logged at HEARTBEAT_URL, alerting at the next"
  else
    echo "unhealthy for ${count} runs in a row: HEARTBEAT_URL told it failed"
  fi
  exit 0
fi
echo "unhealthy, and HEARTBEAT_URL could not be told" >&2
exit 1
