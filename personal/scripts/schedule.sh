#!/usr/bin/env bash
# Installs the host timers. They run outside the containers on purpose: the
# backup must not depend on the stack it backs up, and an alert raised from
# inside the stack would be down in the failures worth hearing about.
#
#   personal-backup.timer        nightly           scripts/backup.sh
#   personal-backup-push.timer   nightly, after it scripts/backup-push.sh
#   personal-offbox-verify.timer 1st and 15th      ../tools/offbox-verify.sh
#   personal-health.timer        every 5 minutes   ../tools/host-health.sh
#   personal-drill.timer         weekly            scripts/restore.sh --drill
#   personal-smoke.timer         daily             scripts/smoke.sh
#   personal-household.timer     every 15 minutes  scripts/household.sh mirror
#   personal-rent.timer          daily             scripts/rent.sh
#   personal-bills.timer         daily             scripts/bills.sh
#   personal-wealth.timer        every 5 minutes   scripts/wealth.sh
#   personal-circle.timer        daily             scripts/circle.sh --run
#
# The push is installed only with BACKUP_OFFBOX_REMOTE and BACKUP_AGE_RECIPIENT
# both set, the household mirror only with HOUSEHOLD_MIRROR=true, the rent
# book only with HOUSEHOLD_RENT=true, the bills only with HOUSEHOLD_BILLS=true
# and Nametag's calls only with the profile circle on. With its setting off, each is removed, so no timer fails
# nightly for a reason that is nowhere in .env. With ALERT_URL set, each
# service names personal-alert@%n.service in OnFailure=; with it unset, the
# handler is removed and no unit refers to it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/schedule-vm.sh
source "${STACK_TOOLS}/schedule-vm.sh"

schedule_begin "${ROOT}/scripts/alert.sh"

# Each unit waits for the session of the account the stack runs as, whose
# Podman the dumps, the job and the smoke test ask, and which service's job
# bound allows fifteen minutes for.
session="user@$(stack_uid).service"
needs=("After=${session}" "Requires=${session}")

# Wants=, not Requires=: a required unit that fails to start cancels this one
# (systemd.unit(5)), and backup.sh needs Podman only for the database dumps.
# Ahead of the apps VM's 02:40 and the media VM's 03:15 on the same
# Proxmox host, whose SSD two backups at once would read twice over:
# with its twenty minutes' delay, this one starts by 02:20. 03:00 is the
# night the clocks go forward, when TZ keeps daylight saving: 02:00 does not
# come then and systemd skips it, and any other night --nightly finds
# tonight's archive and does nothing.
service personal-backup 2h "${ROOT}/scripts/backup.sh --nightly" "Back up the personal stack's state and databases" \
  "After=${session}" "Wants=${session}"
timer personal-backup "Nightly personal stack backup" \
  "OnCalendar=*-*-* 02:00 ${TZ}" "OnCalendar=*-*-* 03:00 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

health_timer "the personal VM"

# At 03:50, with its twenty minutes' delay, the push starts after the apps
# VM's (03:30 to 03:50), which shares the house's uplink, and the media VM's
# backup (03:15 to 03:35), which reads the same Proxmox disk, have each
# started. It waits for this VM's backup if that is still running, and sends
# each archive since the last it pushed. The read-back is in the day, when no
# backup or push runs here, twice a month as on the Pi, where Uptime Kuma
# waits for its own and can wait 24 days at most.
offbox_timers "${ROOT}/scripts/backup-push.sh" "OnCalendar=*-*-* 03:50 ${TZ}" "OnCalendar=*-*-01,15 11:00 ${TZ}"

service personal-drill 1h "${ROOT}/scripts/restore.sh --drill" "Prove the newest personal backup restores" \
  "${needs[@]}"
timer personal-drill "Weekly personal restore drill" \
  "OnCalendar=Sun *-*-* 04:10 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

service personal-smoke 30min "${ROOT}/scripts/smoke.sh" "Prove the running personal stack works and does not leak" \
  "${needs[@]}"
timer personal-smoke "Daily personal smoke test" \
  "OnCalendar=*-*-* 05:00 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

# The household mirror. A run against a server being recreated fails, so
# alert.sh holds the first failure and reports the second in a row, then
# reminds hourly rather than at every run while it goes on failing. A success
# clears the count. Every fifteen minutes from the end of the last run, so a
# slow one is never overlapped by the next.
if [[ "${HOUSEHOLD_MIRROR:-false}" == true ]]; then
  service personal-household 10min "${ROOT}/scripts/household.sh mirror" \
    "Mirror each partner's shared purchases into the other's IOU account" "${needs[@]}" "$(clears_alert)"
  timer personal-household "Every fifteen minutes, mirror the household ledger" \
    "OnBootSec=5min" "OnUnitInactiveSec=15min" "AccuracySec=1min"
else
  retire personal-household
fi

# The rent book each morning (scripts/rent.sh): the job keeps the schedule
# and the page in Actual, then today's notices go to ALERT_URL, each once. By
# half past eight in TZ, so a payment due today is known in time to make it.
# Daily, so alert.sh reports every failure.
if [[ "${HOUSEHOLD_RENT:-false}" == true ]]; then
  service personal-rent 15min "${ROOT}/scripts/rent.sh" "Keep the rent book in Actual and send its notices" \
    "${needs[@]}"
  timer personal-rent "Each morning, the rent book and its notices" \
    "OnCalendar=*-*-* 08:15 ${TZ}" "RandomizedDelaySec=15min" "Persistent=true"
else
  retire personal-rent
fi

# The bills each morning (scripts/bills.sh): the job reads every bill
# scheduled in Actual and writes the calendar, then today's notices go to
# ALERT_URL, each once. By eight in TZ, ahead of the rent book's run, which
# waits on the same lock, and in time to move money before a debit is taken.
# Daily, so alert.sh reports every failure.
if [[ "${HOUSEHOLD_BILLS:-false}" == true ]]; then
  service personal-bills 15min "${ROOT}/scripts/bills.sh" "Read the bills scheduled in Actual and send their notices" \
    "${needs[@]}"
  timer personal-bills "Each morning, the bills, their calendar and their notices" \
    "OnCalendar=*-*-* 07:45 ${TZ}" "RandomizedDelaySec=15min" "Persistent=true"
else
  retire personal-bills
fi

# Ghostfolio's settings and each new account's currency (scripts/wealth.sh),
# so a partner's first sign-in is in CURRENCY within minutes. It changes
# nothing that is already so. A run while make update recreates Ghostfolio's
# database fails, so alert.sh holds the first failure, as for the mirror,
# and a success clears the count. Every five minutes from the end of the
# last run, so a restart it makes is never overlapped by the next.
service personal-wealth 5min "${ROOT}/scripts/wealth.sh" \
  "Keep Ghostfolio's sign-up and currency, and give each new account CURRENCY" "${needs[@]}" "$(clears_alert)"
timer personal-wealth "Every five minutes, Ghostfolio's settings and new accounts" \
  "OnBootSec=5min" "OnUnitInactiveSec=5min" "AccuracySec=30s"

# Nametag's two daily calls, its reminders and the purge of its trash, made
# inside its container (scripts/circle.sh). The reminders go out at about
# eight in TZ's morning: Nametag has no zone of its own for each person, and
# reads the day in its container's, which is TZ.
if profile_on circle; then
  service personal-circle 15min "${ROOT}/scripts/circle.sh --run" \
    "Send Nametag's reminders and empty what has been in its trash for 30 days" "${needs[@]}"
  timer personal-circle "Daily, Nametag's reminders and the purge of its trash" \
    "OnCalendar=*-*-* 07:45 ${TZ}" "RandomizedDelaySec=15min" "Persistent=true"
else
  retire personal-circle
fi

schedule_end
