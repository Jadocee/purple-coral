#!/usr/bin/env bash
# Installs the host timers. They run outside the containers on purpose: the
# backup must not depend on the stack it backs up, and an alert raised from
# inside the stack would be down in the failures worth hearing about.
#
#   apps-backup.timer       nightly          scripts/backup.sh
#   apps-backup-push.timer  nightly, after   scripts/backup-push.sh
#   apps-offbox-verify.timer  1st and 15th   ../tools/offbox-verify.sh
#   apps-health.timer       every 5 minutes  ../tools/host-health.sh
#   apps-drill.timer        weekly           scripts/restore.sh --drill
#   apps-smoke.timer        daily            scripts/smoke.sh
#
# The push is installed only with BACKUP_OFFBOX_REMOTE and
# BACKUP_AGE_RECIPIENT both set, and removed when either is not. With
# ALERT_URL set, each service names apps-alert@%n.service in OnFailure=, and
# with it unset, the handler is removed and no unit refers to it.
#
# The media VM's schedule less its namespace repair, which no container
# here needs, and with the gateway's off-box push. The times sit apart from
# the media VM's (backup 03:15, drill Sunday 04:40, smoke 05:30): every VM's
# OS disk is on the Proxmox host's one SSD (local-lvm).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/schedule-vm.sh
source "${STACK_TOOLS}/schedule-vm.sh"

schedule_begin "${ROOT}/scripts/alert.sh"

# Each unit waits for the session of the account the stack runs as, whose
# Podman the smoke test and a restore ask, and which service's job bound
# allows fifteen minutes for.
session="user@$(stack_uid).service"

# Wants=, not Requires=: a required unit that fails to start cancels this one
# (systemd.unit(5)), and neither the backup nor the drill asks Podman here:
# nothing on this VM is dumped through a container. After= still keeps a
# catch-up at boot behind the account's session. 03:40 is the night the
# clocks go forward, when TZ keeps daylight saving: 02:40 does not come
# then and systemd skips it, and any other night --nightly finds tonight's
# archive and does nothing.
service apps-backup 2h "${ROOT}/scripts/backup.sh --nightly" "Back up the apps stack's state" \
  "After=${session}" "Wants=${session}"
timer apps-backup "Nightly apps stack backup" \
  "OnCalendar=*-*-* 02:40 ${TZ}" "OnCalendar=*-*-* 03:40 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

service apps-drill 1h "${ROOT}/scripts/restore.sh --drill" "Prove the newest apps backup restores" \
  "After=${session}" "Wants=${session}"
timer apps-drill "Weekly apps restore drill" \
  "OnCalendar=Sun *-*-* 05:10 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

service apps-smoke 30min "${ROOT}/scripts/smoke.sh" "Prove the running apps stack works and does not leak" \
  "After=${session}" "Requires=${session}"
timer apps-smoke "Daily apps smoke test" \
  "OnCalendar=*-*-* 06:00 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

health_timer "the apps VM"

# 03:30 leaves the 02:40 backup and its jitter time to finish. After a night
# the VM was off, each catch-up draws its own delay and the push may run
# first, which is why backup-push.sh sends every archive since the last it
# pushed, not the newest alone. The read-back is in the day, when no backup or
# push runs here, twice a month as on the Pi, where Uptime Kuma waits for its
# own and can wait 24 days at most.
offbox_timers "${ROOT}/scripts/backup-push.sh" "OnCalendar=*-*-* 03:30 ${TZ}" "OnCalendar=*-*-01,15 10:40 ${TZ}"

schedule_end
