#!/usr/bin/env bash
# Reports a failed unit to ALERT_URL (../tools/alert-vm.sh). Called by
# renovate-alert@.service, which is every scheduled unit's OnFailure= handler.
# It never carries log output: Renovate's log names every dependency and
# branch of the repository.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

# The resources check runs every five minutes, and a run of Renovate can
# cross a threshold for a moment. Every other unit reports every failure.
# shellcheck disable=SC2034  # read by ../tools/alert-vm.sh
HELD=(renovate-health) VM_TITLE="Renovate VM"

# This VM keeps no backup. In its age's place, when Renovate last ran to the
# end, or the scan for the scan's own unit, from the stamp each unit leaves
# after a run that ended well (schedule.sh).
# shellcheck disable=SC2329  # called by ../tools/alert-vm.sh
last_good() {
  local stamp=/var/lib/selfhost-renovate/last-success ran="Renovate last ran to the end" when="never on this VM"
  if [[ "$1" == renovate-scan.service ]]; then
    stamp=/var/lib/selfhost-renovate/scan/last-success ran="The image scan last ran to the end"
  fi
  [[ ! -f "${stamp}" ]] || when="$(( ($(date +%s) - $(stat -c %Y "${stamp}")) / 86400 )) days ago"
  echo "${ran}: ${when}."
}

# shellcheck source=../tools/alert-vm.sh
source "${STACK_TOOLS}/alert-vm.sh"
