#!/usr/bin/env bash
# Copies each new backup off the Pi, encrypted.
#
#   ./scripts/backup-push.sh            push every backup since the last pushed
#   ./scripts/backup-push.sh --force    push the newest again even if it went
#
# ../tools/offbox-push.sh does it, and says why it is a unit of its own.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"
BACKUP_DEST="${BACKUP_DEST:-/srv/backup/gateway}"

# Everything in a backup is a credential: acme.json holds the wildcard's private
# key, gw_wg_easy holds every WireGuard peer key, gw_crowdsec_config holds the
# LAPI credentials and gw_adguard_conf holds the admin password hash. Invariant
# 7 refuses to write .env into the backup directory in plaintext for a weaker
# reason than this.
# shellcheck disable=SC2034  # read by ../tools/offbox-push.sh
HOLDS=("A backup is entirely credentials: the wildcard private key, the"
       "WireGuard peer keys, the LAPI credentials and AdGuard's admin hash.")
# shellcheck disable=SC2034  # read by ../tools/offbox-push.sh
KEY_PAGE="docs/01-install.md, Copying it off the device"
# shellcheck disable=SC2034  # read by ../tools/offbox-push.sh
LOCK_DIR=/run/gateway

# backup.sh's definition of a generation. See there.
# shellcheck disable=SC2329  # called by ../tools/offbox-push.sh
backups() {
  find "${DEST}" -mindepth 1 -maxdepth 1 -type d \
    -name '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]' \
    -exec test -f '{}/MANIFEST' ';' -print0 | sort -rz
}
# shellcheck source=../tools/offbox-push.sh
source "${STACK_TOOLS}/offbox-push.sh"
