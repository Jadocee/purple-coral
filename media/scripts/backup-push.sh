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
HOLDS=("An archive holds every *arr's database and API key, Jellyfin's users and their"
       "history, Seerr's requests and qBittorrent's settings.")
# shellcheck disable=SC2034  # read by ../tools/offbox-push.sh
KEY_PAGE="docs/01-proxmox.md, section 4"
# shellcheck source=../tools/offbox-push.sh
source "${STACK_TOOLS}/offbox-push.sh"
