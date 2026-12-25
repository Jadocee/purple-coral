#!/usr/bin/env bash
# Reports a failed gateway unit to ALERT_URL. Invoked by systemd, never by hand:
# scripts/schedule.sh writes gateway-alert@.service and puts
# OnFailure=gateway-alert@%n.service on the units worth hearing about.
#
# Guarded, per AGENTS.md §6: with ALERT_URL unset, schedule.sh installs neither
# the template unit nor the OnFailure lines, and removes both if they are
# already there. This script still refuses to run silently in that case: an
# alerting path that exits 0 having sent nothing is indistinguishable from one
# that works, which is the failure §6 now names explicitly.
#
# It deliberately does NOT send the failed unit's log output. Traefik,
# Authentik and CrowdSec logs carry tokens, hostnames and addresses, and a
# third-party notification service is a weaker place to keep those than the
# gateway: the same argument invariant 7 makes about .env in a backup
# directory. The alert says what failed and how to look. You look on the Pi.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/alert-url.sh
source "${ROOT}/scripts/alert-url.sh"
load_env "${ROOT}/.env"

UNIT="${1:?usage: alert.sh <failed-unit-name>}"
STATE_DIR=/var/lib/gateway-alert

if [[ -z "${ALERT_URL:-}" ]]; then
  logger -t gateway-alert "unit ${UNIT} failed but ALERT_URL is unset: nothing sent"
  echo "ALERT_URL is unset, so nobody was told that ${UNIT} failed." >&2
  exit 1
fi
alert_url_direct || true

# systemd sets these on an OnFailure= handler, but only when a main process
# actually ran: a start-limit or condition failure leaves them absent, so they
# are read defensively rather than required.
result="${MONITOR_SERVICE_RESULT:-$(systemctl show -p Result --value "${UNIT}" 2>/dev/null)}"
status="${MONITOR_EXIT_STATUS:-$(systemctl show -p ExecMainStatus --value "${UNIT}" 2>/dev/null)}"

# The smoke test runs daily and legitimately fails until the post-install
# wizards are done, so a first failure is noted and a second consecutive one is
# reported. Everything else alerts immediately: the drill is weekly, so the
# next signal would otherwise be seven days away.
# The off-box push is bounded by a home upstream rather than by anything on the
# Pi, so one failed night is a network blip. Two in a row is the off-box copy
# having stopped, which is worth waking up for.
# CrowdSec's daily upkeep asks its hub and the Central API, so one failed
# morning is theirs. Two in a row is CrowdSec standing still.
# The standby sync runs every 15 minutes against a second box: one miss is that
# box rebooting or a `make restart` here, two in a row is a mirror that stopped.
# After that it reminds hourly, not at every run: a standby that is off for a
# day would otherwise send nearly a hundred alerts.
# The heartbeat runs every five minutes and fails only when HEARTBEAT_URL could
# not be told. One miss is a blip on the way out. Two in a row is a ping that
# is not arriving, and a check that was deleted or mistyped never pages for
# it, so the same hold and hourly reminder apply.
# Each held unit's Uptime Kuma push monitor waits out the same hold
# (config/templates/uptime-kuma), or Kuma pages for the failure held here.
threshold=1
repeat_secs=0
[[ "${UNIT}" == gateway-smoke.service ]] && threshold=2
[[ "${UNIT}" == gateway-backup-push.service ]] && threshold=2
[[ "${UNIT}" == gateway-crowdsec-hub.service ]] && threshold=2
# The resources check runs every five minutes too, and a scan or a filter
# rebuild can cross a threshold for a moment, so it is held the same way.
if [[ "${UNIT}" == gateway-standby-sync.service || "${UNIT}" == gateway-heartbeat.service ||
      "${UNIT}" == gateway-health.service ]]; then
  threshold=2
  repeat_secs=3600
fi

# In memory where /var/lib takes no write, as on a disk that is full or that
# the kernel has made read-only: the count would stay at one, and the alert be
# held for good.
{ mkdir -p "${STATE_DIR}" && echo >"${STATE_DIR}/.write"; } 2>/dev/null || STATE_DIR=/run/gateway-alert
mkdir -p "${STATE_DIR}" 2>/dev/null || true
counter="${STATE_DIR}/${UNIT}.failures"
count=$(( $(cat "${counter}" 2>/dev/null || echo 0) + 1 ))
echo "${count}" > "${counter}" 2>/dev/null || true

if [[ "${count}" -lt "${threshold}" ]]; then
  logger -t gateway-alert "${UNIT} failed (${count}/${threshold}): holding"
  exit 0
fi

# The time of the last alert that reached ALERT_URL. schedule.sh's CLEARCOUNT
# removes it with the counter on the next success.
sent="${STATE_DIR}/${UNIT}.sent"
now="$(date +%s)"
if (( repeat_secs > 0 )); then
  last="$(cat "${sent}" 2>/dev/null || echo 0)"
  [[ "${last}" =~ ^[0-9]+$ ]] || last=0
  if (( now - last < repeat_secs )); then
    logger -t gateway-alert "${UNIT} still failing (${count} in a row), reminding hourly"
    exit 0
  fi
fi

# How stale the backups are is the number that decides how alarming a backup or
# drill failure is: last night's failure with a good archive behind it is a
# smaller thing than four days of silence.
# A generation is a stamp-named directory with a MANIFEST, as backup.sh defines
# it. '20*' let a stray folder of the operator's pass for the newest backup.
age="unknown"
generation='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]'
mapfile -d '' generations < <(find "${BACKUP_DEST:-/srv/backup/gateway}" -mindepth 1 -maxdepth 1 -type d \
                                -name "${generation}" -exec test -f '{}/MANIFEST' ';' -print0 2>/dev/null | sort -rz)
newest="${generations[0]:-}"
if [[ -n "${newest}" ]]; then
  secs=$(( $(date +%s) - $(stat -c %Y "${newest}" 2>/dev/null || echo 0) ))
  age="$(( secs / 3600 ))h"
fi

priority=default
[[ "${UNIT}" == gateway-restore-drill.service ]] && priority=high
[[ -z "${newest}" ]] && priority=high
# Its age only: the path names this host's layout to the notification service.
backup_field=NONE
[[ -n "${newest}" ]] && backup_field="${age} old"

# What the resources check crossed, from the list host-health.sh leaves:
# sizes, per cents and the names of mounts, containers and the system's own
# files, never of what the apps hold.
crossed=""
if [[ "${UNIT}" == gateway-health.service && -s /run/selfhost-health/gateway.breaches ]]; then
  crossed="$(printf '\ncrossed: %s' "$(paste -sd '|' /run/selfhost-health/gateway.breaches | sed 's/|/. /g')")"
fi

body="$(printf '%s failed on %s\nresult: %s (exit %s)\nfailures in a row: %s\nnewest backup: %s%s\n\nLook with: journalctl -u %s -n 40' \
  "${UNIT}" "$(hostname)" "${result:-unknown}" "${status:-unknown}" "${count}" \
  "${backup_field}" "${crossed}" "${UNIT}")"

# The URL goes in on stdin rather than argv: a topic or token in a URL is
# readable from /proc/<pid>/cmdline by any local user while curl runs. Only a
# 2xx is a delivery: --fail lets a redirect pass, which nothing here follows.
if code="$(printf 'url = "%s"\n' "${ALERT_URL}" |
  curl -K - --silent --show-error --fail -o /dev/null -w '%{http_code}' \
       --max-time 20 --retry 3 --retry-connrefused \
       -H "Title: gateway: ${UNIT} failed" \
       -H "Priority: ${priority}" \
       -H "Tags: warning" \
       -d "${body}")" && [[ "${code}" == 2?? ]]; then
  logger -t gateway-alert "reported ${UNIT} failure to ALERT_URL"
  # Recorded only once delivered, so a failed send is retried at the next run.
  if (( repeat_secs > 0 )); then
    echo "${now}" > "${sent}" 2>/dev/null || true
  fi
else
  # Nothing watches the watcher: putting OnFailure= on this unit would recurse.
  # Exiting non-zero at least leaves gateway-alert@<unit>.service in the failed
  # state, so `systemctl list-units --failed 'gateway-*'` shows the alert path
  # broke rather than showing nothing at all.
  logger -t gateway-alert "FAILED to report ${UNIT} failure: check ALERT_URL"
  echo "ALERT_URL answered ${code:-000}, so the alert that ${UNIT} failed was not delivered." >&2
  exit 1
fi
