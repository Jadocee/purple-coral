#!/usr/bin/env bash
# Reports a failed standby unit to ALERT_URL. Invoked by systemd, never by hand:
# scripts/schedule.sh writes standby-alert@.service and puts
# OnFailure=standby-alert@%n.service on standby-watch.service,
# standby-smoke.service, standby-health.service and, when HEARTBEAT_URL is set,
# standby-heartbeat.service. Adapted from the gateway's alert.sh.
#
# Guarded, as on the gateway: with ALERT_URL unset, schedule.sh installs neither
# the template unit nor the OnFailure lines, and removes both if they are
# already there. This script still refuses to run silently in that case, because
# an alerting path that exits 0 having sent nothing is indistinguishable from
# one that works.
#
# Give this standby its own ntfy topic rather than the gateway's. The alert is
# the only word the operator gets that the Pi 4 is down, and it is sent from the
# one host still up.
#
# It deliberately does NOT send the failed unit's log output: the alert says
# what failed and how to look, and you look on the standby.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

UNIT="${1:?usage: alert.sh <failed-unit-name>}"
STATE_DIR=/var/lib/standby-alert

if [[ -z "${ALERT_URL:-}" ]]; then
  logger -t standby-alert "unit ${UNIT} failed but ALERT_URL is unset: nothing sent"
  echo "ALERT_URL is unset, so nobody was told that ${UNIT} failed." >&2
  exit 1
fi

# systemd sets these on an OnFailure= handler, but only when a main process
# actually ran: a start-limit or condition failure leaves them absent, so they
# are read defensively rather than required.
result="${MONITOR_SERVICE_RESULT:-$(systemctl show -p Result --value "${UNIT}" 2>/dev/null)}"
status="${MONITOR_EXIT_STATUS:-$(systemctl show -p ExecMainStatus --value "${UNIT}" 2>/dev/null)}"

# standby-watch runs every five minutes, and a Pi 4 `make restart` or
# `make update` hands DNS_VIP here for a minute or two. One failure is that. Two
# in a row is a takeover that lasted five to ten minutes, which is worth waking
# someone for. Once reported, a takeover that goes on is re-reported hourly
# rather than every five minutes. A delivery that failed is retried on the next
# run, so a WAN blip delays the alert rather than losing it.
# The smoke test runs daily and legitimately fails once after a reboot or an
# image bump, so a second consecutive day is what gets reported. A container
# restart is the exception: the next day's run compares with the count this one
# recorded and passes, so it would never reach a second day. smoke.sh leaves a
# marker for it, and the first failure is reported.
threshold=1
repeat_secs=0
meaning="a standby unit failed"
priority=default
restart_marker=""
case "${UNIT}" in
  standby-watch.service)
    threshold=2
    repeat_secs=3600
    priority=high
    meaning="this standby holds DNS_VIP (the Pi 4 is down, unhealthy or handed over), holds it while the Pi still answers (a split-brain, the Pi's Unbound or clock failing, or a handover: the watch's journal says which), or its keepalived is not running cleanly"
    ;;
  # The heartbeat fails only when HEARTBEAT_URL could not be told, every five
  # minutes. One miss is a blip on the way out. Two in a row is a ping that is
  # not arriving, which a deleted or mistyped check never pages for.
  standby-heartbeat.service)
    threshold=2
    repeat_secs=3600
    meaning="this standby could not tell HEARTBEAT_URL whether it is healthy, so the check off-site hears nothing from it"
    ;;
  # Every five minutes as well, and a filter rebuild can cross a threshold
  # for a moment: held once, then hourly, naming what it crossed.
  standby-health.service)
    threshold=2
    repeat_secs=3600
    meaning="crossed a threshold: $(paste -sd '|' /run/selfhost-health/standby.breaches 2>/dev/null | sed 's/|/. /g')"
    ;;
  standby-smoke.service)
    threshold=2
    meaning="the standby's daily smoke test failed: it may not be able to take DNS over from the Pi 4"
    if [[ -e "${STATE_DIR}/smoke-restart" ]]; then
      restart_marker="${STATE_DIR}/smoke-restart"
      threshold=1
      meaning="the standby's daily smoke test failed, and a container restarted since the last run, most likely sb-adguardhome at its memory limit"
    fi
    ;;
esac

# In memory where /var/lib takes no write, as on a disk that is full or that
# the kernel has made read-only: the count would stay at one, and the alert be
# held for good.
{ mkdir -p "${STATE_DIR}" && echo >"${STATE_DIR}/.write"; } 2>/dev/null || STATE_DIR=/run/standby-alert
mkdir -p "${STATE_DIR}" 2>/dev/null || true
counter="${STATE_DIR}/${UNIT}.failures"
sent="${STATE_DIR}/${UNIT}.sent"
count=$(( $(cat "${counter}" 2>/dev/null || echo 0) + 1 ))
echo "${count}" > "${counter}" 2>/dev/null || true

if [[ "${count}" -lt "${threshold}" ]]; then
  logger -t standby-alert "${UNIT} failed (${count}/${threshold}): holding"
  exit 0
fi

now="$(date +%s)"
if [[ "${repeat_secs}" -gt 0 ]]; then
  last="$(cat "${sent}" 2>/dev/null || echo 0)"
  [[ "${last}" =~ ^[0-9]+$ ]] || last=0
  if (( now - last < repeat_secs )); then
    logger -t standby-alert "${UNIT} still failing (${count} in a row): reported at $(date -d "@${last}" +%H:%M), reminding hourly"
    exit 0
  fi
fi

# How long this standby has been serving, from standby-watch's own record, so
# the reader can tell the first report from a reminder.
since=""
if [[ "${UNIT}" == standby-watch.service && -r "/var/lib/standby-alert/vip-since" ]]; then
  first="$(cat "/var/lib/standby-alert/vip-since" 2>/dev/null)"
  [[ "${first}" =~ ^[0-9]+$ ]] &&
    since="$(printf '\nholding DNS_VIP since: %s (%s min)' "$(date -d "@${first}" '+%F %H:%M')" "$(( (now - first) / 60 ))")"
fi

body="$(printf '%s failed on standby %s\nresult: %s (exit %s)\nfailures in a row: %s\nmeaning: %s%s\n\nLook with: journalctl -u %s -n 40' \
  "${UNIT}" "$(hostname)" "${result:-unknown}" "${status:-unknown}" "${count}" \
  "${meaning}" "${since}" "${UNIT}")"

# The URL goes in on stdin rather than argv: a topic or token in a URL is
# readable from /proc/<pid>/cmdline by any local user while curl runs. Only a
# 2xx is a delivery: --fail lets a redirect pass, which nothing here follows.
if code="$(printf 'url = "%s"\n' "${ALERT_URL}" |
  curl -K - --silent --show-error --fail -o /dev/null -w '%{http_code}' \
       --max-time 20 --retry 3 --retry-connrefused \
       -H "Title: standby: ${UNIT} failed" \
       -H "Priority: ${priority}" \
       -H "Tags: warning" \
       -d "${body}")" && [[ "${code}" == 2?? ]]; then
  echo "${now}" > "${sent}" 2>/dev/null || true
  # Only once it is delivered: a failed send leaves it for the next run.
  [[ -n "${restart_marker}" ]] && rm -f "${restart_marker}"
  logger -t standby-alert "reported ${UNIT} failure to ALERT_URL"
else
  # Nothing watches the watcher: putting OnFailure= on this unit would recurse.
  # Exiting non-zero at least leaves standby-alert@<unit>.service in the failed
  # state, so `systemctl list-units --failed 'standby-*'` shows the alert path
  # broke rather than showing nothing at all.
  logger -t standby-alert "FAILED to report ${UNIT} failure: check ALERT_URL"
  echo "ALERT_URL answered ${code:-000}, so the alert that ${UNIT} failed was not delivered." >&2
  exit 1
fi
