#!/usr/bin/env bash
# Reports a failed unit to ALERT_URL (../tools/alert-vm.sh). Called by
# apps-alert@.service, which is every scheduled unit's OnFailure= handler: a
# notifier that ran inside the stack would be down in exactly the failures
# worth hearing about. It never carries log output: the logs hold addresses,
# the pages watched and the names of files converted.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

# The resources check runs every five minutes, and a scan, an import or a
# transcode can cross a threshold for a moment. The off-box push is bounded by
# the home's upstream: one failed night is most often a blip, two in a row a
# copy off the VM that stopped, and the next night's push sends what one left
# (backup-push.sh). Every other unit runs daily or weekly and reports every
# failure.
# shellcheck disable=SC2034  # read by ../tools/alert-vm.sh
HELD=(apps-health apps-backup-push)

# shellcheck source=../tools/alert-vm.sh
source "${STACK_TOOLS}/alert-vm.sh"
