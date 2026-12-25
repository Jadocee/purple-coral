#!/usr/bin/env bash
# Backs up CONFIG_ROOT to BACKUP_DEST, without stopping anything:
#   every SQLite database through SQLite's online backup API: Actual's
#   accounts and budgets, Wallos's and linkding's.
#   every Postgres database through pg_dump, each read in one transaction
#   (scripts/lib.sh, PERSONAL_DATABASES).
#   The rest of the tree as files, each with the owner it had,
#   .env, encrypted to BACKUP_AGE_RECIPIENT.
#
# The archive stays on this host, on the data disk from its HDD where the VM
# has one, for undoing a mistake made in an app. backup-push.sh copies it off
# the VM, which is what survives the host (docs/05-operations.md, Backups).
# shellcheck disable=SC2034,SC2154  # EXCLUDES is read, and stage set, by ../tools/archive-vm.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/archive-vm.sh
source "${STACK_TOOLS}/archive-vm.sh"

backup_begin "$@"

# Directories whose contents are caches, logs or made again on demand:
# household/budgets is the household job's copy of the two budgets, which it
# downloads again from Actual, whose own copy is archived. household/feeds
# holds Up transactions waiting to be imported, which the next fetch reads
# from Up again. dawarich/tmp holds what Dawarich compiles and unpacks on its
# way, and dawarich-cache its cache and its waiting jobs, which must start
# empty beside a restored database. The database data directories are here
# because they are dumped instead. A bare name is left out at any depth. One
# with a / only where it stands under CONFIG_ROOT.
EXCLUDES=(cache Cache logs log ghostfolio-db inbox-zero-db nametag-db opennutrition-db dawarich-db dawarich-cache
  dawarich/tmp household/budgets household/feeds)

# Each snapshot's owner and mode go into OWNERS, so a restore gives it back the
# account its container writes as: linkding's 33 and Wallos's 82, as the VM
# numbers them (scripts/lib.sh, PERSONAL_IMAGE_OWNED), the stack's for the rest.
backup_sqlite --owners "${stage}/OWNERS"
for row in "${PERSONAL_DATABASES[@]}"; do
  IFS='|' read -r container engine user db name profile <<<"${row}"
  [[ "${engine}" == postgres ]] ||
    { echo "FAIL ${container}: no way to dump a database of engine '${engine}' (scripts/lib.sh)" >&2; exit 1; }
  backup_postgres "${container}" "${user}" "${db}" "${name}" "${profile}"
done

# One file here is a budget's snapshot, Actual's file-*.blob, which it rewrites
# in place, though only when a budget is made, reset or uploaded whole, never
# as it syncs, and a pass that read one mid-rewrite holds it torn. So a pass
# that saw a change is read again, twice at most, long after such a rewrite
# ends. Owners by number: they are the containers' accounts as the VM numbers
# them, the account's subordinate IDs among them, which no name gives.
backup_files 3 --numeric-owner

# validate.sh fails an empty recipient, or one age would refuse: .env holds
# the single sign-on secrets and the key that opens Ghostfolio's data.
backup_env required
backup_end
