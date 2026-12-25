#!/usr/bin/env bash
# Backs up the stack's state to BACKUP_DEST, without stopping anything:
#   every SQLite database in CONFIG_ROOT through SQLite's online backup API,
#   the rest of CONFIG_ROOT as files,
#   the settings the apps read from config/static,
#   and .env, encrypted, or else the names of its variables.
#
# The state is small: PrivateBin's pastes, ConvertX's accounts and jobs,
# changedetection.io's watches and their history, and the Omada controller's
# own backups of its configuration, each with its profile.
# SearXNG and the static tools keep none. With no optional profile on, an
# archive holds the empty trees, the settings and .env, and is still one the
# drill passes.
# shellcheck disable=SC2034,SC2154  # EXCLUDES is read, and stage set, by ../tools/archive-vm.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/archive-vm.sh
source "${STACK_TOOLS}/archive-vm.sh"

# Setup's run, --first, comes before the Omada controller can have made a
# backup of its own.
first=0
case "${1:-}" in
  "" | --nightly) ;;
  --first) first=1; set -- ;;
  *) echo "usage: $0 [--nightly | --first]" >&2; exit 2 ;;
esac
backup_begin "$@"

# Transient, and the bulk of the tree: ConvertX's uploads and its results,
# videos among them, which it deletes with their job after
# AUTO_DELETE_EVERY_N_HOURS (stacks/extras.yaml). It makes both directories
# again as a job needs them (src/pages/upload.tsx and src/pages/convert.tsx
# at v0.20.0), so a restore without them works, and lists the jobs of the
# last day with nothing left to download.
EXCLUDES=(convertx/uploads convertx/output)

# The Omada controller's MongoDB, live while it runs, which no tar of its files
# can copy whole, and its logs. What stands for it is the controller's own
# backups beside it in omada/data/autobackup, each written whole, which its
# wizard restores from (docs/03-services.md). None there while the profile is
# on is a failed backup, at the end, not a quiet one.
EXCLUDES+=(omada/data/db omada/logs)

# In the trees of the apps that keep one alone: a page changedetection.io
# fetches could begin like a database and is none.
trees=()
for row in "${APPS_DATABASES[@]}"; do
  db="${row#*|}"
  trees+=(--tree "${db%%/*}")
done
backup_sqlite "${trees[@]}"

# A database the walk did not find leaves its app in no form in the archive,
# as its live file is never tarred either: with its profile on, that is a
# failed backup, not a quiet one. Found by its header, so a profile turned off
# since keeps its database in every archive all the same.
for row in "${APPS_DATABASES[@]}"; do
  profile="${row%%|*}" db="${row#*|}"
  if profile_on "${profile}" && [[ ! -f "${stage}/sqlite/${db}" ]]; then
    echo "FAIL the ${profile} profile is on, and ${CONFIG_ROOT}/${db} holds no SQLite database to snapshot." >&2
    echo "     Its app has never started, or keeps its database elsewhere now: make up, then run this again." >&2
    lacks+=("${db}")
  fi
done

# PrivateBin writes each paste once, and changedetection.io replaces each of
# its JSON files by renaming a whole new file over it (save_json_atomic,
# store/file_saving_datastore.py, and login_sessions.py at 0.71.5), so
# neither is read half-written.
backup_files 1

# What the drill holds the archive to. The profiles say which databases it
# must contain. The owners, that restore.sh's chown of every tree to PUID:PGID
# gives each tree back the owner it had, as every container with state runs
# as that account.
printf 'COMPOSE_PROFILES=%s\n' "${COMPOSE_PROFILES:-}" > "${stage}/PROFILES"
{
  printf 'account %s:%s\n' "${PUID}" "${PGID}"
  find "${CONFIG_ROOT}/" -mindepth 0 -maxdepth 1 -printf '%U:%G %m ./%P\n' | sort -k3
} > "${stage}/OWNERS"

# The settings SearXNG and PrivateBin read from the checkout. git holds what
# was committed. This is what ran, an edit never committed included.
cp -R --preserve=mode,timestamps "${ROOT}/config/static" "${stage}/static"

backup_env optional
backup_end

# Last, so that a controller with no backup of its own, for as long as nobody
# has finished its wizard, costs no other app its archive.
if profile_on omada && ! compgen -G "${CONFIG_ROOT}/omada/data/autobackup/*" >/dev/null; then
  if (( first )); then
    echo "note: the archive holds nothing of the Omada controller yet. It makes backups of its own once its wizard is finished and its Backup Schedule is on (docs/03-services.md)."
    exit 0
  fi
  echo "FAIL the omada profile is on, and ${CONFIG_ROOT}/omada/data/autobackup holds no backup of the controller, which the archive lacks." >&2
  echo "     Turn on its Backup Schedule (docs/03-services.md), then run this again." >&2
  exit 1
fi
