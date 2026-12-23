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

require_root
load_env "${ROOT}/.env"

# Every OnCalendar= below names TZ's zone, so each time is TZ's whatever zone
# the VM was installed with: nothing here sets the host's own. systemd refuses
# a timer whose zone it cannot read, so one is refused here, before any unit.
systemd-analyze calendar "daily ${TZ:?TZ must be set in .env}" >/dev/null 2>&1 ||
  { echo "TZ=${TZ} in .env is not a zone systemd reads, and every timer names it: pick one from timedatectl list-timezones" >&2; exit 1; }

# Each unit is installed 0644, as root runs what it names: written by a
# redirection, it would take the caller's umask, or keep an earlier file's mode.
units=/etc/systemd/system
tools="$(cd "${ROOT}/.." && pwd)/tools"
# The sandbox of each unit here that runs no container
# (../tools/unit-sandbox.conf), its directives alone.
SANDBOX="$(sed '/^#/d;/^$/d' "${tools}/unit-sandbox.conf")"
on_failure=""
if [[ -n "${ALERT_URL:-}" ]]; then
  on_failure="OnFailure=personal-alert@%n.service"
  install -T -m 0644 /dev/stdin "${units}/personal-alert@.service" <<UNIT
[Unit]
Description=Report the failure of %i

[Service]
Type=oneshot
TimeoutStartSec=2min
ExecStart=${ROOT}/scripts/alert.sh %i
${SANDBOX}
UNIT
else
  rm -f "${units}/personal-alert@.service"
fi

# Type=oneshot has no start timeout by default, so a wedged container or a
# hung dump would sit in 'activating' forever and never reach 'failed', and
# so never alert. Each gets a bound.
#
# That bound starts with the unit, which first waits for the session of the
# account the stack runs as, user@PUID.service, whose Podman the dumps, the
# job and the smoke test ask. The job's own bound runs from its queueing,
# through the wait and the run (systemd.unit(5)): the unit's, and fifteen
# minutes for that wait, which systemd adds up. A job that runs out ends
# 'timeout' and triggers OnFailure= (systemd 257, job.c).
#   service NAME TIMEOUT EXEC DESCRIPTION [Requires|Wants [SERVICE-LINE...]]
session="user@$(stack_uid).service"
service() {
  local name="$1" timeout="$2" exec="$3" description="$4" need="${5:-Requires}"
  shift 5 2>/dev/null || shift $#
  {
    cat <<UNIT
[Unit]
Description=${description}
After=${session}
${need}=${session}
JobTimeoutSec=${timeout} 15min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=${timeout}
WorkingDirectory=${ROOT}
ExecStart=${exec}
UNIT
    (( $# == 0 )) || printf '%s\n' "$@"
  } | install -T -m 0644 /dev/stdin "${units}/${name}.service"
}

timer() {
  local name="$1" description="$2"
  shift 2
  {
    printf '[Unit]\nDescription=%s\n\n[Timer]\n' "${description}"
    printf '%s\n' "$@"
    printf '\n[Install]\nWantedBy=timers.target\n'
  } | install -T -m 0644 /dev/stdin "${units}/${name}.timer"
}

# A timer that is off for this .env: stopped, disabled and removed with its
# service, so none keeps firing on a setting that is gone.
retire() {
  systemctl disable --now "$1.timer" >/dev/null 2>&1 || true
  rm -f "${units}/$1.timer" "${units}/$1.service"
}

# Wants=, not Requires=: a required unit that fails to start cancels this one
# (systemd.unit(5)), and backup.sh needs Podman only for the database dumps.
# Ahead of the apps VM's 02:40 and the media VM's 03:15 on the same
# Proxmox host, whose SSD two backups at once would read twice over:
# with its twenty minutes' delay, this one starts by 02:20. 03:00 is the
# night the clocks go forward, when TZ keeps daylight saving: 02:00 does not
# come then and systemd skips it, and any other night --nightly finds
# tonight's archive and does nothing.
service personal-backup 2h "${ROOT}/scripts/backup.sh --nightly" "Back up the personal stack's state and databases" Wants
timer personal-backup "Nightly personal stack backup" \
  "OnCalendar=*-*-* 02:00 ${TZ}" "OnCalendar=*-*-* 03:00 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

timers=(personal-backup personal-drill personal-smoke)

# Resources every five minutes, by the estate's tools/host-health.sh: each
# filesystem's space and inodes and the memory available, against .env's
# HEALTH_* thresholds. alert.sh holds its first failure and reports the
# second, then hourly, so a moment's spike pages nobody. A success clears
# the count. It needs neither Podman nor the network.
if [[ -x "${tools}/host-health.sh" ]]; then
  install -T -m 0644 /dev/stdin "${units}/personal-health.service" <<UNIT
[Unit]
Description=Check the personal VM's disks and memory against their thresholds
JobTimeoutSec=2min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=2min
WorkingDirectory=${ROOT}
ExecStart=${tools}/host-health.sh ${ROOT}
ExecStartPost=-/bin/rm -f /var/lib/personal-alert/%n.failures /var/lib/personal-alert/%n.sent
UNIT
  timer personal-health "Every five minutes, the personal VM's disks and memory" \
    "OnBootSec=5min" "OnUnitActiveSec=5min" "AccuracySec=30s"
  timers+=(personal-health)
else
  systemctl disable --now personal-health.timer >/dev/null 2>&1 || true
  rm -f "${units}/personal-health.service" "${units}/personal-health.timer"
  echo "note: tools/ is not checked out beside this directory, so nothing watches the disks and"
  echo "      memory: git -C ${ROOT}/.. sparse-checkout add tools, then make reload."
fi
# Its own unit, never a step at the end of backup.sh: a failed upload must not
# read as a failed backup, nor take the night's archive or its prune with it
# (scripts/backup-push.sh). It needs no Podman, only the network. At 03:50,
# with its twenty minutes' delay, it starts after the apps VM's push (03:30
# to 03:50), which shares the house's uplink, and the media VM's backup
# (03:15 to 03:35), which reads the same Proxmox disk, have each started. It
# waits for this VM's backup if that is still running, and takes the newest
# archive the backup has finished. A failed copy is tried again 10 minutes
# on, four tries at most, and alerts after the last alone: the router's
# Sunday reboot or the Pi's can cut one short (the estate's docs/
# decisions.md, Off-box copies tried again).
if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" && -n "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  install -T -m 0644 /dev/stdin "${units}/personal-backup-push.service" <<UNIT
[Unit]
Description=Copy the newest personal backup off the VM, encrypted
Wants=network-online.target
After=network-online.target personal-backup.service
StartLimitIntervalSec=3h
StartLimitBurst=4
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=2h
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/backup-push.sh
Restart=on-failure
RestartSec=10min
RestartMode=direct
ExecStartPost=-/bin/rm -f /var/lib/personal-alert/%n.failures /var/lib/personal-alert/%n.sent
${SANDBOX}
UNIT
  timer personal-backup-push "Nightly off-VM copy of the personal backup" \
    "OnCalendar=*-*-* 03:50 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"
  timers+=(personal-backup-push)
  # Read back on the 1st and the 15th by the estate's tools/offbox-verify.sh,
  # which reads every byte of the newest copy and checks it against its
  # marker: what the push checked as it uploaded, asked again weeks later.
  # In the day, when no backup or push runs here. Twice a month, as on the
  # Pi, where Uptime Kuma waits for its own and can wait 24 days at most.
  if [[ -x "${tools}/offbox-verify.sh" ]]; then
    install -T -m 0644 /dev/stdin "${units}/personal-offbox-verify.service" <<UNIT
[Unit]
Description=Read the newest off-box copy of the personal backup back
Wants=network-online.target
After=network-online.target personal-backup-push.service
JobTimeoutSec=1h 15min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=1h
WorkingDirectory=${ROOT}
ExecStart=${tools}/offbox-verify.sh ${ROOT}
${SANDBOX}
UNIT
    timer personal-offbox-verify "Twice-monthly read-back of the personal backup's off-box copy" \
      "OnCalendar=*-*-01,15 11:00 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"
    timers+=(personal-offbox-verify)
  else
    retire personal-offbox-verify
    echo "note: tools/ is not checked out beside this directory, so the off-box copy is never read"
    echo "      back: git -C ${ROOT}/.. sparse-checkout add tools, then make reload."
  fi
else
  retire personal-backup-push
  retire personal-offbox-verify
  if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
    echo "note: BACKUP_OFFBOX_REMOTE is set and BACKUP_AGE_RECIPIENT is not, so nothing is copied off the VM."
  else
    echo "note: BACKUP_OFFBOX_REMOTE is empty, so nothing is copied off the VM (docs/05-operations.md, Backups)."
  fi
fi

service personal-drill 1h "${ROOT}/scripts/restore.sh --drill" "Prove the newest personal backup restores"
timer personal-drill "Weekly personal restore drill" \
  "OnCalendar=Sun *-*-* 04:10 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

service personal-smoke 30min "${ROOT}/scripts/smoke.sh" "Prove the running personal stack works and does not leak"
timer personal-smoke "Daily personal smoke test" \
  "OnCalendar=*-*-* 05:00 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

# The household mirror. A run against a server being recreated fails, so
# alert.sh holds the first failure and reports the second in a row, then
# reminds hourly rather than at every run while it goes on failing. A success
# clears the count. Every fifteen minutes from the end of the last run, so a
# slow one is never overlapped by the next.
if [[ "${HOUSEHOLD_MIRROR:-false}" == true ]]; then
  service personal-household 10min "${ROOT}/scripts/household.sh mirror" \
    "Mirror each partner's shared purchases into the other's IOU account" Requires \
    "ExecStartPost=-/bin/rm -f /var/lib/personal-alert/%n.failures /var/lib/personal-alert/%n.sent"
  timer personal-household "Every fifteen minutes, mirror the household ledger" \
    "OnBootSec=5min" "OnUnitInactiveSec=15min" "AccuracySec=1min"
  timers+=(personal-household)
else
  retire personal-household
fi

# The rent book each morning (scripts/rent.sh): the job keeps the schedule
# and the page in Actual, then today's notices go to ALERT_URL, each once. By
# half past eight in TZ, so a payment due today is known in time to make it.
# Daily, so alert.sh reports every failure.
if [[ "${HOUSEHOLD_RENT:-false}" == true ]]; then
  service personal-rent 15min "${ROOT}/scripts/rent.sh" "Keep the rent book in Actual and send its notices"
  timer personal-rent "Each morning, the rent book and its notices" \
    "OnCalendar=*-*-* 08:15 ${TZ}" "RandomizedDelaySec=15min" "Persistent=true"
  timers+=(personal-rent)
else
  retire personal-rent
fi

# The bills each morning (scripts/bills.sh): the job reads every bill
# scheduled in Actual and writes the calendar, then today's notices go to
# ALERT_URL, each once. By eight in TZ, ahead of the rent book's run, which
# waits on the same lock, and in time to move money before a debit is taken.
# Daily, so alert.sh reports every failure.
if [[ "${HOUSEHOLD_BILLS:-false}" == true ]]; then
  service personal-bills 15min "${ROOT}/scripts/bills.sh" "Read the bills scheduled in Actual and send their notices"
  timer personal-bills "Each morning, the bills, their calendar and their notices" \
    "OnCalendar=*-*-* 07:45 ${TZ}" "RandomizedDelaySec=15min" "Persistent=true"
  timers+=(personal-bills)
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
  "Keep Ghostfolio's sign-up and currency, and give each new account CURRENCY" Requires \
  "ExecStartPost=-/bin/rm -f /var/lib/personal-alert/%n.failures /var/lib/personal-alert/%n.sent"
timer personal-wealth "Every five minutes, Ghostfolio's settings and new accounts" \
  "OnBootSec=5min" "OnUnitInactiveSec=5min" "AccuracySec=30s"
timers+=(personal-wealth)

# Nametag's two daily calls, its reminders and the purge of its trash, made
# inside its container (scripts/circle.sh). The reminders go out at about
# eight in TZ's morning: Nametag has no zone of its own for each person, and
# reads the day in its container's, which is TZ.
if profile_on circle; then
  service personal-circle 15min "${ROOT}/scripts/circle.sh --run" \
    "Send Nametag's reminders and empty what has been in its trash for 30 days"
  timer personal-circle "Daily, Nametag's reminders and the purge of its trash" \
    "OnCalendar=*-*-* 07:45 ${TZ}" "RandomizedDelaySec=15min" "Persistent=true"
  timers+=(personal-circle)
else
  retire personal-circle
fi

systemctl daemon-reload
for t in "${timers[@]}"; do
  systemctl enable --now "${t}.timer" >/dev/null
done
echo "Times are ${TZ}'s, named in each timer. list-timers shows them in this host's zone:"
systemctl list-timers 'personal-*' --no-pager
