#!/usr/bin/env bash
# Installs the host timers, the apps VM's way: each unit 0644, each oneshot
# bounded, and each naming renovate-alert@%n.service in OnFailure= while
# ALERT_URL is set.
#
#   renovate-run.timer     Monday 04:47 in Sydney  scripts/run.sh
#   renovate-scan.timer    Monday 05:47 in Sydney  scripts/scan.sh
#   renovate-status.timer  every 6 hours           scripts/status.sh --refresh
#   renovate-health.timer  every 5 minutes         ../tools/host-health.sh
#   renovate-smoke.timer   daily                   scripts/smoke.sh
#
# Renovate's time is lib.sh's RENOVATE_RUN_AT, written in Sydney's zone
# whatever TZ says, since renovate.json5 reads its own schedule there, and
# the scan's, RENOVATE_SCAN_AT, an hour later in the same zone. The smoke
# test's is in TZ's. A zone in OnCalendar= has been systemd's since 235.
# Nothing here is backed up (docs/01-proxmox.md, section 3), so there is no
# backup, push or drill.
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

units=/etc/systemd/system
tools="$(cd "${ROOT}/.." && pwd)/tools"
# The sandbox of each unit here that runs no container
# (../tools/unit-sandbox.conf), its directives alone.
SANDBOX="$(sed '/^#/d;/^$/d' "${tools}/unit-sandbox.conf")"
# The account renovate's own systemd, which its Podman needs for each run:
# a session that lingers, so it is there at boot without a login.
uid="$(stack_uid)"
on_failure=""
if [[ -n "${ALERT_URL:-}" ]]; then
  on_failure="OnFailure=renovate-alert@%n.service"
  install -T -m 0644 /dev/stdin "${units}/renovate-alert@.service" <<UNIT
[Unit]
Description=Report the failure of %i

[Service]
Type=oneshot
TimeoutStartSec=2min
ExecStart=${ROOT}/scripts/alert.sh %i
${SANDBOX}
UNIT
else
  rm -f "${units}/renovate-alert@.service"
fi

timer() {
  local name="$1" description="$2"
  shift 2
  {
    printf '[Unit]\nDescription=%s\n\n[Timer]\n' "${description}"
    printf '%s\n' "$@"
    printf '\n[Install]\nWantedBy=timers.target\n'
  } | install -T -m 0644 /dev/stdin "${units}/${name}.timer"
}

# The weekly run. The workflow allowed a run 45 minutes, and so does this. The
# job's bound, from its queueing, adds fifteen for what the run waits on
# first, the network and the account's session (the apps VM's schedule.sh says
# why the job has a bound of its own). The network must be up: Renovate does
# nothing but ask GitHub and the registries. A run that ended well leaves a
# stamp, which smoke.sh and alert.sh read for how long ago Renovate last ran
# to the end. Persistent= runs a week the VM slept through at its next boot.
# Outside Monday's first six hours that run proposes everything but the week's
# digests, which wait for the next Monday.
install -T -m 0644 /dev/stdin "${units}/renovate-run.service" <<UNIT
[Unit]
Description=Run Renovate against the repository
Wants=network-online.target
After=network-online.target user@${uid}.service
Requires=user@${uid}.service
JobTimeoutSec=45min 15min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=45min
WorkingDirectory=${ROOT}
StateDirectory=selfhost-renovate
ExecStart=${ROOT}/scripts/run.sh
ExecStartPost=/usr/bin/touch /var/lib/selfhost-renovate/last-success
# What the run proposed, for the gateway's dashboard, whether it ended well
# or not. A refresh that fails changes nothing about the run's result.
ExecStopPost=-${ROOT}/scripts/status.sh --refresh
UNIT
timer renovate-run "Weekly Renovate run, Monday morning in Sydney" \
  "OnCalendar=${RENOVATE_RUN_AT}" "Persistent=true" "AccuracySec=1min"
timers=(renovate-run)

# The weekly scan of the estate's images. An hour after the run, and ordered
# after it as well: a run that starts late, or the week a VM that slept
# through Monday runs at its next boot, where Persistent= starts both at
# once, keeps the scan waiting until the run ends, since the two together
# would want more memory than the VM has (docs/decisions.md). The order is
# one way alone, as a cycle of the two would have systemd drop a job: make
# run refuses while a scan runs instead. The job's bound covers the hour the
# run may hold it, the scan's own three hours and the fifteen minutes it may
# wait for what it needs first. Trivy's databases go however the scan ends,
# and fstrim then hands the blocks they held back to Proxmox's thin pool,
# which this VM's disk, with Discard on, passes them to (docs/01-proxmox.md,
# section 1). A scan that ended well leaves a stamp, which smoke.sh and
# alert.sh read.
install -T -m 0644 /dev/stdin "${units}/renovate-scan.service" <<UNIT
[Unit]
Description=Scan the estate's images for vulnerabilities a newer package fixes
Wants=network-online.target
After=network-online.target user@${uid}.service renovate-run.service
Requires=user@${uid}.service
JobTimeoutSec=4h 15min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=3h
WorkingDirectory=${ROOT}
StateDirectory=selfhost-renovate
ExecStart=${ROOT}/scripts/scan.sh
ExecStartPost=/usr/bin/touch /var/lib/selfhost-renovate/scan/last-success
ExecStopPost=-${ROOT}/scripts/scan.sh --clean
ExecStopPost=-/usr/bin/systemctl --no-block start fstrim.service
UNIT
timer renovate-scan "Weekly scan of the estate's images, an hour after Renovate's run" \
  "OnCalendar=${RENOVATE_SCAN_AT}" "Persistent=true" "AccuracySec=1min"
timers+=(renovate-scan)

# What Renovate proposes, refreshed from GitHub every six hours for the
# gateway's dashboard, which reads it as often (status.sh). It holds no
# secret and alerts on nothing: the daily smoke test is what tells of a
# token GitHub refuses, and the dashboard shows the refresh's own error.
install -T -m 0644 /dev/stdin "${units}/renovate-status.service" <<UNIT
[Unit]
Description=Refresh what Renovate proposes, for the gateway's dashboard
Wants=network-online.target
After=network-online.target
JobTimeoutSec=3min 15min

[Service]
Type=oneshot
TimeoutStartSec=3min
WorkingDirectory=${ROOT}
StateDirectory=selfhost-renovate
ExecStart=${ROOT}/scripts/status.sh --refresh
UNIT
timer renovate-status "Every six hours, what Renovate proposes, for the gateway's dashboard" \
  "OnBootSec=10min" "OnUnitActiveSec=6h" "AccuracySec=5min"
timers+=(renovate-status)

service() {
  local name="$1" timeout="$2" exec="$3" description="$4"
  install -T -m 0644 /dev/stdin "${units}/${name}.service" <<UNIT
[Unit]
Description=${description}
After=user@${uid}.service
Wants=user@${uid}.service
JobTimeoutSec=${timeout} 15min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=${timeout}
WorkingDirectory=${ROOT}
ExecStart=${exec}
UNIT
}

# Daily, at an hour no run of Renovate holds: what keeps the weekly run from
# failing unseen is this, which asks GitHub whether the token still works
# and how long it has left.
service renovate-smoke 15min "${ROOT}/scripts/smoke.sh" "Prove the Renovate VM is ready for its next run"
timer renovate-smoke "Daily Renovate VM smoke test" \
  "OnCalendar=*-*-* 06:15 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"
timers+=(renovate-smoke)

# Resources every five minutes, by the estate's tools/host-health.sh, as on
# every host. alert.sh holds its first failure and reports the second.
if [[ -x "${tools}/host-health.sh" ]]; then
  install -T -m 0644 /dev/stdin "${units}/renovate-health.service" <<UNIT
[Unit]
Description=Check the Renovate VM's disks and memory against their thresholds
JobTimeoutSec=2min
${on_failure}

[Service]
Type=oneshot
TimeoutStartSec=2min
WorkingDirectory=${ROOT}
ExecStart=${tools}/host-health.sh ${ROOT}
ExecStartPost=-/bin/rm -f /var/lib/renovate-alert/%n.failures /var/lib/renovate-alert/%n.sent
UNIT
  timer renovate-health "Every five minutes, the Renovate VM's disks and memory" \
    "OnBootSec=5min" "OnUnitActiveSec=5min" "AccuracySec=30s"
  timers+=(renovate-health)
else
  systemctl disable --now renovate-health.timer >/dev/null 2>&1 || true
  rm -f "${units}/renovate-health.service" "${units}/renovate-health.timer"
  echo "note: tools/ is not checked out beside this directory, so nothing watches the disks and"
  echo "      memory: git -C ${ROOT}/.. sparse-checkout add tools, then make reload."
fi

systemctl daemon-reload
for t in "${timers[@]}"; do
  systemctl enable --now "${t}.timer" >/dev/null
done
echo "Times are ${TZ}'s, the run's Sydney's, each named in its timer. list-timers shows them in this host's zone:"
systemctl list-timers 'renovate-*' --no-pager
