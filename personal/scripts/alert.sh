#!/usr/bin/env bash
# Reports a failed unit to ALERT_URL (../tools/alert-vm.sh). Called by
# personal-alert@.service, which is every scheduled unit's OnFailure=
# handler: a notifier that ran inside the stack would be down in exactly the
# failures worth hearing about. It never carries log output: the logs hold
# session tokens, addresses and the household's payees.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

# The household mirror runs every fifteen minutes. One failure is most often
# the server being recreated under it by make update. Two in a row is the
# mirror stopped, and a mirror that stays stopped, the two IOU accounts
# disagreeing until someone looks, would otherwise report nearly a hundred
# times a day. The resources check, every five minutes, crosses a threshold
# for a moment while a scan or an import runs. The off-box push is bounded by
# the home's upstream: one failed night is most often a blip, two in a row a
# copy off the VM that stopped. Ghostfolio's converge, every five minutes,
# fails while make update recreates its database (wealth.sh). Every other unit
# runs daily or weekly and reports every failure.
# shellcheck disable=SC2034  # read by ../tools/alert-vm.sh
HELD=(personal-household personal-health personal-backup-push personal-wealth)

# shellcheck source=../tools/alert-vm.sh
source "${STACK_TOOLS}/alert-vm.sh"
