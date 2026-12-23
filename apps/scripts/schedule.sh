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
  on_failure="OnFailure=apps-alert@%n.service"
  install -T -m 0644 /dev/stdin "${units}/apps-alert@.service" <<UNIT
[Unit]
Description=Report the failure of %i

[Service]
Type=oneshot
TimeoutStartSec=2min
ExecStart=${ROOT}/scripts/alert.sh %i
${SANDBOX}
UNIT
else
  rm -f "${units}/apps-alert@.service"
fi

# Type=oneshot has no start timeout by default, so a wedged container or a
# hung copy would sit in 'activating' forever and never reach 'failed', and
# so never alert. Each gets a bound.
#
# That bound starts with the unit, which first waits for the session of the
# account the stack runs as, user@PUID.service, whose Podman the smoke test
# and a restore ask. The job's own bound runs from its queueing, through the
# wait and the run (systemd.unit(5)): the unit's, and fifteen minutes for
# that wait, which systemd adds up. A job that runs out ends 'timeout' and
# triggers OnFailure= (systemd 257, job.c).
session="user@$(stack_uid).service"
service() {
  local name="$1" timeout="$2" exec="$3" description="$4" need="${5:-Requires}"
  install -T -m 0644 /dev/stdin "${units}/${name}.service" <<UNIT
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

# Wants=, not Requires=: a required unit that fails to start cancels this one
# (systemd.unit(5)), and neither the backup nor the drill asks Podman here:
# nothing on this VM is dumped through a container. After= still keeps a
# catch-up at boot behind the account's session. 03:40 is the night the
# clocks go forward, when TZ keeps daylight saving: 02:40 does not come
# then and systemd skips it, and any other night --nightly finds tonight's
# archive and does nothing.
service apps-backup 2h "${ROOT}/scripts/backup.sh --nightly" "Back up the apps stack's state" Wants
timer apps-backup "Nightly apps stack backup" \
  "OnCalendar=*-*-* 02:40 ${TZ}" "OnCalendar=*-*-* 03:40 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

service apps-drill 1h "${ROOT}/scripts/restore.sh --drill" "Prove the newest apps backup restores" Wants
timer apps-drill "Weekly apps restore drill" \
  "OnCalendar=Sun *-*-* 05:10 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

service apps-smoke 30min "${ROOT}/scripts/smoke.sh" "Prove the running apps stack works and does not leak"
timer apps-smoke "Daily apps smoke test" \
  "OnCalendar=*-*-* 06:00 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

timers=(apps-backup apps-drill apps-smoke)

# Resources every five minutes, by the estate's tools/host-health.sh: each
# filesystem's space and inodes and the memory available, against .env's
# HEALTH_* thresholds. alert.sh holds its first failure and reports the
# second, then hourly, so a moment's spike pages nobody. A success clears
# the count. It needs neither Podman nor the network.
if [[ -x "${tools}/host-health.sh" ]]; then
  install -T -m 0644 /dev/stdin "${units}/apps-health.service" <<UNIT
[Unit]
Description=Check the apps VM's disks and memory against their thresholds
JobTimeoutSec=2min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=2min
WorkingDirectory=${ROOT}
ExecStart=${tools}/host-health.sh ${ROOT}
ExecStartPost=-/bin/rm -f /var/lib/apps-alert/%n.failures /var/lib/apps-alert/%n.sent
UNIT
  timer apps-health "Every five minutes, the apps VM's disks and memory" \
    "OnBootSec=5min" "OnUnitActiveSec=5min" "AccuracySec=30s"
  timers+=(apps-health)
else
  systemctl disable --now apps-health.timer >/dev/null 2>&1 || true
  rm -f "${units}/apps-health.service" "${units}/apps-health.timer"
  echo "note: tools/ is not checked out beside this directory, so nothing watches the disks and"
  echo "      memory: git -C ${ROOT}/.. sparse-checkout add tools, then make reload."
fi

# The off-box copy, its own unit rather than a step at the end of backup.sh:
# the header of backup-push.sh says why. It needs the network, not Podman.
# 03:30 leaves the 02:40 backup and its jitter time to finish. After= orders
# the two only while both are queued at once: after a night the VM was off,
# each catch-up draws its own delay and the push may run first, which is why
# backup-push.sh sends every archive since the last it pushed, not the newest
# alone. Bounded by a home upstream rather than anything on this VM, so its
# bound is generous, and still finite. A failed copy is tried again 10
# minutes on, four tries at most, and alerts after the last alone: the
# router's Sunday reboot or the Pi's can cut one short (the estate's docs/
# decisions.md, Off-box copies tried again).
if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" && -n "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  install -T -m 0644 /dev/stdin "${units}/apps-backup-push.service" <<UNIT
[Unit]
Description=Copy each new apps backup off the VM, encrypted
Wants=network-online.target
After=network-online.target apps-backup.service
JobTimeoutSec=2h 15min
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
ExecStartPost=-/bin/rm -f /var/lib/apps-alert/%n.failures /var/lib/apps-alert/%n.sent
${SANDBOX}
UNIT
  timer apps-backup-push "Nightly off-box copy of the apps backup" \
    "OnCalendar=*-*-* 03:30 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"
  timers+=(apps-backup-push)
  # Read back on the 1st and the 15th by the estate's tools/offbox-verify.sh,
  # which reads every byte of the newest copy and checks it against its
  # marker: what the push checked as it uploaded, asked again weeks later.
  # In the day, when no backup or push runs here. Twice a month, as on the
  # Pi, where Uptime Kuma waits for its own and can wait 24 days at most.
  if [[ -x "${tools}/offbox-verify.sh" ]]; then
    install -T -m 0644 /dev/stdin "${units}/apps-offbox-verify.service" <<UNIT
[Unit]
Description=Read the newest off-box copy of the apps backup back
Wants=network-online.target
After=network-online.target apps-backup-push.service
JobTimeoutSec=1h 15min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=1h
WorkingDirectory=${ROOT}
ExecStart=${tools}/offbox-verify.sh ${ROOT}
${SANDBOX}
UNIT
    timer apps-offbox-verify "Twice-monthly read-back of the apps backup's off-box copy" \
      "OnCalendar=*-*-01,15 10:40 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"
    timers+=(apps-offbox-verify)
  else
    systemctl disable --now apps-offbox-verify.timer >/dev/null 2>&1 || true
    rm -f "${units}/apps-offbox-verify.service" "${units}/apps-offbox-verify.timer"
    echo "note: tools/ is not checked out beside this directory, so the off-box copy is never read"
    echo "      back: git -C ${ROOT}/.. sparse-checkout add tools, then make reload."
  fi
else
  # Removed rather than left behind: a timer still firing at a remote the
  # operator has since taken out of .env fails every night for a reason that
  # is nowhere in the configuration.
  systemctl disable --now apps-backup-push.timer >/dev/null 2>&1 || true
  rm -f "${units}/apps-backup-push.service" "${units}/apps-backup-push.timer"
  systemctl disable --now apps-offbox-verify.timer >/dev/null 2>&1 || true
  rm -f "${units}/apps-offbox-verify.service" "${units}/apps-offbox-verify.timer"
  if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
    echo "note: BACKUP_OFFBOX_REMOTE is set and BACKUP_AGE_RECIPIENT is not, so no off-box copy"
    echo "      is installed: backup-push.sh sends nothing off the VM in the clear."
  else
    echo "note: no off-box copy. The archives stay on this host, and outlive nothing that"
    echo "      takes it. BACKUP_OFFBOX_REMOTE and BACKUP_AGE_RECIPIENT add one (docs/01-proxmox.md, section 4)."
  fi
fi

systemctl daemon-reload
for t in "${timers[@]}"; do
  systemctl enable --now "${t}.timer" >/dev/null
done
echo "Times are ${TZ}'s, named in each timer. list-timers shows them in this host's zone:"
systemctl list-timers 'apps-*' --no-pager
