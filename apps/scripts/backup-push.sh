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

# An archive holds the household's pastes, ConvertX's accounts and the files
# of the last day's jobs, and changedetection.io's watches, whose notification
# URLs carry the credentials of wherever they notify.
# shellcheck disable=SC2034  # read by ../tools/offbox-push.sh
HOLDS=("An archive holds the household's pastes, ConvertX's accounts and files, and"
       "changedetection.io's watches with the credentials in their notification URLs.")
# shellcheck disable=SC2034  # read by ../tools/offbox-push.sh
KEY_PAGE="docs/01-proxmox.md, section 4"
# shellcheck source=../tools/offbox-push.sh
source "${STACK_TOOLS}/offbox-push.sh"
