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
  on_failure="OnFailure=media-alert@%n.service"
  install -T -m 0644 /dev/stdin "${units}/media-alert@.service" <<UNIT
[Unit]
Description=Report the failure of %i

[Service]
Type=oneshot
TimeoutStartSec=2min
ExecStart=${ROOT}/scripts/alert.sh %i
${SANDBOX}
UNIT
else
  rm -f "${units}/media-alert@.service"
fi

# Type=oneshot has no start timeout by default, so a wedged podman or a hung
# dump would sit in 'activating' forever and never reach 'failed', and so
# never alert. Each gets a bound, TimeoutStartSec= from the unit's start, and
# JobTimeoutSec= from its queueing, through any wait for the stack's target
# at boot (systemd.unit(5)). A job that runs out ends 'timeout' and triggers
# OnFailure= (systemd 257, job.c).
#
# After the stack's target, which none pulls in: Podman has no daemon to
# require, and Requires= of the target would start a stack the operator
# stopped. A unit queued with the target at boot waits for it, so the smoke
# test fails saying what is down rather than racing the start.
service() {
  local name="$1" timeout="$2" exec="$3" description="$4"
  install -T -m 0644 /dev/stdin "${units}/${name}.service" <<UNIT
[Unit]
Description=${description}
After=${STACK_PROJECT}.target
JobTimeoutSec=${timeout} 15min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=${timeout}
WorkingDirectory=${ROOT}
ExecStart=${exec}
ExecStartPost=-/bin/rm -f /var/lib/media-alert/%n.failures /var/lib/media-alert/%n.sent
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

service media-heal 5min "${ROOT}/scripts/heal.sh" "Rejoin gluetun's namespace members to its current namespace"
timer media-heal "Every two minutes, rejoin stale namespace members" \
  "OnBootSec=3min" "OnUnitActiveSec=2min" "AccuracySec=15s"

# backup.sh asks Podman only for the Postgres dumps, and needs no container
# of the stack's running for the rest.
service media-backup 2h "${ROOT}/scripts/backup.sh" "Back up the media stack's configuration and databases"
timer media-backup "Nightly media stack backup" \
  "OnCalendar=*-*-* 03:15 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

service media-drill 1h "${ROOT}/scripts/restore.sh --drill" "Prove the newest media backup restores"
timer media-drill "Weekly media restore drill" \
  "OnCalendar=Sun *-*-* 04:40 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

# Longer than the fifteen minutes jellyfin-transcode.sh gives the card's
# probe, which the smoke test reaches only after its own probes have waited
# out theirs: a card that hangs then fails by name, and the host checks after
# it still run.
service media-smoke 30min "${ROOT}/scripts/smoke.sh" "Prove the running media stack works and does not leak"
timer media-smoke "Daily media smoke test" \
  "OnCalendar=*-*-* 05:30 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

timers=(media-heal media-backup media-drill media-smoke)

# Resources every five minutes, by the estate's tools/host-health.sh: each
# filesystem's space and inodes and the memory available, against .env's
# HEALTH_* thresholds. alert.sh holds its first failure and reports the
# second, then hourly, so a moment's spike pages nobody. A success clears
# the count. It needs neither the stack nor the network.
if [[ -x "${tools}/host-health.sh" ]]; then
  install -T -m 0644 /dev/stdin "${units}/media-health.service" <<UNIT
[Unit]
Description=Check the media VM's disks and memory against their thresholds
JobTimeoutSec=2min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=2min
WorkingDirectory=${ROOT}
ExecStart=${tools}/host-health.sh ${ROOT}
ExecStartPost=-/bin/rm -f /var/lib/media-alert/%n.failures /var/lib/media-alert/%n.sent
UNIT
  timer media-health "Every five minutes, the media VM's disks and memory" \
    "OnBootSec=5min" "OnUnitActiveSec=5min" "AccuracySec=30s"
  timers+=(media-health)
else
  systemctl disable --now media-health.timer >/dev/null 2>&1 || true
  rm -f "${units}/media-health.service" "${units}/media-health.timer"
  echo "note: tools/ is not checked out beside this directory, so nothing watches the disks and"
  echo "      memory: git -C ${ROOT}/.. sparse-checkout add tools, then make reload."
fi

# Each account the SSO plugin makes is given a random password within
# fifteen minutes, as make sso gives it (jellyfin-sso.sh --seal). A run while
# make update restarts Jellyfin fails, so alert.sh holds the first failure,
# and a success clears the count. From the end of the last run, so one that
# waits on Jellyfin is never overlapped by the next.
if [[ -n "${JELLYFIN_SSO_CLIENT_SECRET:-}" && -n "${JELLYFIN_API_KEY:-}" ]]; then
  install -T -m 0644 /dev/stdin "${units}/media-sso.service" <<UNIT
[Unit]
Description=Give each account Jellyfin's SSO plugin made a random password
After=${STACK_PROJECT}.target
JobTimeoutSec=10min 15min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=10min
WorkingDirectory=${ROOT}
ExecStart=${ROOT}/scripts/jellyfin-sso.sh --seal
ExecStartPost=-/bin/rm -f /var/lib/media-alert/%n.failures /var/lib/media-alert/%n.sent
UNIT
  timer media-sso "Every fifteen minutes, seal the accounts Jellyfin's SSO plugin made" \
    "OnBootSec=10min" "OnUnitInactiveSec=15min" "AccuracySec=1min"
  timers+=(media-sso)
else
  systemctl disable --now media-sso.timer >/dev/null 2>&1 || true
  rm -f "${units}/media-sso.service" "${units}/media-sso.timer"
fi

# The off-box copy, its own unit rather than a step at the end of backup.sh:
# the header of backup-push.sh says why. It needs the network, not the stack.
# 04:15 leaves the 03:15 backup and its jitter time to finish, and starts
# after the personal VM's push, 03:50 to 04:10, which shares the uplink.
# After= orders the two only while both are queued at once, which is why
# backup-push.sh sends every archive since the last it pushed. A failed copy
# is tried again 10 minutes on, four tries at most, and alerts after the last
# alone: the router's Sunday reboot or the Pi's can cut one short (the
# estate's docs/decisions.md, Off-box copies tried again).
if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" && -n "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  install -T -m 0644 /dev/stdin "${units}/media-backup-push.service" <<UNIT
[Unit]
Description=Copy each new media backup off the VM, encrypted
Wants=network-online.target
After=network-online.target media-backup.service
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
ExecStartPost=-/bin/rm -f /var/lib/media-alert/%n.failures /var/lib/media-alert/%n.sent
${SANDBOX}
UNIT
  timer media-backup-push "Nightly off-box copy of the media backup" \
    "OnCalendar=*-*-* 04:15 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"
  timers+=(media-backup-push)
  # Read back on the 1st and the 15th by the estate's tools/offbox-verify.sh,
  # which reads every byte of the newest copy and checks it against its
  # marker: what the push checked as it uploaded, asked again weeks later.
  # In the day, when no backup or push runs here. Twice a month, as on the
  # Pi, where Uptime Kuma waits for its own and can wait 24 days at most.
  if [[ -x "${tools}/offbox-verify.sh" ]]; then
    install -T -m 0644 /dev/stdin "${units}/media-offbox-verify.service" <<UNIT
[Unit]
Description=Read the newest off-box copy of the media backup back
Wants=network-online.target
After=network-online.target media-backup-push.service
JobTimeoutSec=1h 15min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=1h
WorkingDirectory=${ROOT}
ExecStart=${tools}/offbox-verify.sh ${ROOT}
${SANDBOX}
UNIT
    timer media-offbox-verify "Twice-monthly read-back of the media backup's off-box copy" \
      "OnCalendar=*-*-01,15 11:20 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"
    timers+=(media-offbox-verify)
  else
    systemctl disable --now media-offbox-verify.timer >/dev/null 2>&1 || true
    rm -f "${units}/media-offbox-verify.service" "${units}/media-offbox-verify.timer"
    echo "note: tools/ is not checked out beside this directory, so the off-box copy is never read"
    echo "      back: git -C ${ROOT}/.. sparse-checkout add tools, then make reload."
  fi
else
  # Removed rather than left behind: a timer still firing at a remote the
  # operator has since taken out of .env fails every night for a reason that
  # is nowhere in the configuration.
  systemctl disable --now media-backup-push.timer >/dev/null 2>&1 || true
  rm -f "${units}/media-backup-push.service" "${units}/media-backup-push.timer"
  systemctl disable --now media-offbox-verify.timer >/dev/null 2>&1 || true
  rm -f "${units}/media-offbox-verify.service" "${units}/media-offbox-verify.timer"
  if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
    echo "note: BACKUP_OFFBOX_REMOTE is set and BACKUP_AGE_RECIPIENT is not, so no off-box copy"
    echo "      is installed: backup-push.sh sends nothing off the VM in the clear."
  else
    echo "note: no off-box copy. The archives share the Proxmox host's HDD, and outlive nothing that"
    echo "      takes the host. BACKUP_OFFBOX_REMOTE and BACKUP_AGE_RECIPIENT add one (docs/01-proxmox.md, section 4)."
  fi
fi

systemctl daemon-reload
for t in "${timers[@]}"; do
  systemctl enable --now "${t}.timer" >/dev/null
done
echo "Times are ${TZ}'s, named in each timer. list-timers shows them in this host's zone:"
systemctl list-timers 'media-*' --no-pager
