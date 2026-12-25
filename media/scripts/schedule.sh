#!/usr/bin/env bash
# Installs the host timers. They run outside the stack on purpose: the
# namespace repair acts on containers, the backup must not depend on the
# stack it backs up, and an alert raised from inside the stack would be down
# in the failures worth hearing about.
#
#   media-heal.timer    every 2 minutes  scripts/heal.sh
#   media-backup.timer  nightly          scripts/backup.sh
#   media-drill.timer   weekly           scripts/restore.sh --drill
#   media-smoke.timer   daily            scripts/smoke.sh
#   media-backup-push.timer  nightly, after  scripts/backup-push.sh
#   media-offbox-verify.timer  1st and 15th  ../tools/offbox-verify.sh
#   media-health.timer  every 5 minutes  ../tools/host-health.sh
#   media-sso.timer     every 15 minutes scripts/jellyfin-sso.sh --seal
#
# The push and its read-back are installed only with BACKUP_OFFBOX_REMOTE
# and BACKUP_AGE_RECIPIENT both set, and removed when either is not. The
# seal only with JELLYFIN_SSO_CLIENT_SECRET and JELLYFIN_API_KEY both set.
#
# With ALERT_URL set, each service names media-alert@%n.service in OnFailure=,
# and with it unset, the handler is removed and no unit refers to it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/schedule-vm.sh
source "${STACK_TOOLS}/schedule-vm.sh"

schedule_begin "${ROOT}/scripts/alert.sh"

# After the stack's target, which none pulls in: Podman has no daemon to
# require, and Requires= of the target would start a stack the operator
# stopped. A unit queued with the target at boot waits for it, so the smoke
# test fails saying what is down rather than racing the start.
stack="After=${STACK_PROJECT}.target"

service media-heal 5min "${ROOT}/scripts/heal.sh" "Rejoin gluetun's namespace members to its current namespace" \
  "${stack}" "$(clears_alert)"
timer media-heal "Every two minutes, rejoin stale namespace members" \
  "OnBootSec=3min" "OnUnitActiveSec=2min" "AccuracySec=15s"

# backup.sh asks Podman only for the Postgres dumps, and needs no container
# of the stack's running for the rest.
service media-backup 2h "${ROOT}/scripts/backup.sh" "Back up the media stack's configuration and databases" \
  "${stack}"
timer media-backup "Nightly media stack backup" \
  "OnCalendar=*-*-* 03:15 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

service media-drill 1h "${ROOT}/scripts/restore.sh --drill" "Prove the newest media backup restores" \
  "${stack}"
timer media-drill "Weekly media restore drill" \
  "OnCalendar=Sun *-*-* 04:40 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

# Longer than the fifteen minutes jellyfin-transcode.sh gives the card's
# probe, which the smoke test reaches only after its own probes have waited
# out theirs: a card that hangs then fails by name, and the host checks after
# it still run.
service media-smoke 30min "${ROOT}/scripts/smoke.sh" "Prove the running media stack works and does not leak" \
  "${stack}"
timer media-smoke "Daily media smoke test" \
  "OnCalendar=*-*-* 05:30 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

health_timer "the media VM"

# Each account the SSO plugin makes is given a random password within
# fifteen minutes, as make sso gives it (jellyfin-sso.sh --seal). A run while
# make update restarts Jellyfin fails, so alert.sh holds the first failure,
# and a success clears the count. From the end of the last run, so one that
# waits on Jellyfin is never overlapped by the next.
if [[ -n "${JELLYFIN_SSO_CLIENT_SECRET:-}" && -n "${JELLYFIN_API_KEY:-}" ]]; then
  service media-sso 10min "${ROOT}/scripts/jellyfin-sso.sh --seal" \
    "Give each account Jellyfin's SSO plugin made a random password" "${stack}" "$(clears_alert)"
  timer media-sso "Every fifteen minutes, seal the accounts Jellyfin's SSO plugin made" \
    "OnBootSec=10min" "OnUnitInactiveSec=15min" "AccuracySec=1min"
else
  retire media-sso
fi

# 04:15 leaves the 03:15 backup and its jitter time to finish, and starts
# after the personal VM's push, 03:50 to 04:10, which shares the uplink. After
# a night the VM was off the push may run ahead of the backup, which is why
# backup-push.sh sends every archive since the last it pushed. The read-back
# is in the day, when no backup or push runs here, twice a month as on the
# Pi, where Uptime Kuma waits for its own and can wait 24 days at most.
offbox_timers "${ROOT}/scripts/backup-push.sh" "OnCalendar=*-*-* 04:15 ${TZ}" "OnCalendar=*-*-01,15 11:20 ${TZ}"

schedule_end
