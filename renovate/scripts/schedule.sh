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
# shellcheck source=../tools/schedule-vm.sh
source "${STACK_TOOLS}/schedule-vm.sh"

schedule_begin "${ROOT}/scripts/alert.sh"

# The account renovate's own systemd, which its Podman needs for each run: a
# session that lingers, so it is there at boot without a login.
session="user@$(stack_uid).service"

# The weekly run. The workflow allowed a run 45 minutes, and so does this. The
# job's bound, from its queueing, adds fifteen for what the run waits on
# first, the network and the account's session (the apps VM's schedule.sh says
# why the job has a bound of its own). The network must be up: Renovate does
# nothing but ask GitHub and the registries. A run that ended well leaves a
# stamp, which smoke.sh and alert.sh read for how long ago Renovate last ran
# to the end. Persistent= runs a week the VM slept through at its next boot.
# Outside Monday's first six hours that run proposes everything but the week's
# digests, which wait for the next Monday.
#
# ExecStopPost= refreshes what the run proposed, for the gateway's dashboard,
# whether it ended well or not. A refresh that fails changes nothing about
# the run's result.
service renovate-run 45min "${ROOT}/scripts/run.sh" "Run Renovate against the repository" \
  "Wants=network-online.target" "After=network-online.target ${session}" "Requires=${session}" \
  "StateDirectory=selfhost-renovate" \
  "ExecStartPost=/usr/bin/touch /var/lib/selfhost-renovate/last-success" \
  "ExecStopPost=-${ROOT}/scripts/status.sh --refresh"
timer renovate-run "Weekly Renovate run, Monday morning in Sydney" \
  "OnCalendar=${RENOVATE_RUN_AT}" "Persistent=true" "AccuracySec=1min"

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
service renovate-scan 3h "${ROOT}/scripts/scan.sh" "Scan the estate's images for vulnerabilities a newer package fixes" \
  "Wants=network-online.target" "After=network-online.target ${session} renovate-run.service" "Requires=${session}" \
  "JobTimeoutSec=4h 15min" "StateDirectory=selfhost-renovate" \
  "ExecStartPost=/usr/bin/touch /var/lib/selfhost-renovate/scan/last-success" \
  "ExecStopPost=-${ROOT}/scripts/scan.sh --clean" \
  "ExecStopPost=-/usr/bin/systemctl --no-block start fstrim.service"
timer renovate-scan "Weekly scan of the estate's images, an hour after Renovate's run" \
  "OnCalendar=${RENOVATE_SCAN_AT}" "Persistent=true" "AccuracySec=1min"

# What Renovate proposes, refreshed from GitHub every six hours for the
# gateway's dashboard, which reads it as often (status.sh). It holds no
# secret and alerts on nothing: the daily smoke test is what tells of a
# token GitHub refuses, and the dashboard shows the refresh's own error.
service renovate-status 3min "${ROOT}/scripts/status.sh --refresh" \
  "Refresh what Renovate proposes, for the gateway's dashboard" \
  "Wants=network-online.target" "After=network-online.target" "OnFailure=" "StateDirectory=selfhost-renovate"
timer renovate-status "Every six hours, what Renovate proposes, for the gateway's dashboard" \
  "OnBootSec=10min" "OnUnitActiveSec=6h" "AccuracySec=5min"

# Daily, at an hour no run of Renovate holds: what keeps the weekly run from
# failing unseen is this, which asks GitHub whether the token still works
# and how long it has left.
service renovate-smoke 15min "${ROOT}/scripts/smoke.sh" "Prove the Renovate VM is ready for its next run" \
  "After=${session}" "Wants=${session}"
timer renovate-smoke "Daily Renovate VM smoke test" \
  "OnCalendar=*-*-* 06:15 ${TZ}" "RandomizedDelaySec=20min" "Persistent=true"

health_timer "the Renovate VM"

schedule_end "the run's Sydney's"
