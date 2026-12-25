#!/usr/bin/env bash
# Copies each new backup off the VM, encrypted.
#
#   ./scripts/backup-push.sh            push every archive since the last pushed
#   ./scripts/backup-push.sh --force    push the newest again even if it went
#
# ../tools/offbox-push.sh does it, and says why it is a unit of its own.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

# shellcheck disable=SC2034  # read by ../tools/offbox-push.sh
HOLDS=("An archive holds the budgets, the portfolio and the address book in the clear.")
# shellcheck disable=SC2034  # read by ../tools/offbox-push.sh
KEY_PAGE="docs/05-operations.md, Backups"
# shellcheck source=../tools/offbox-push.sh
source "${STACK_TOOLS}/offbox-push.sh"
