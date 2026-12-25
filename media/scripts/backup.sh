#!/usr/bin/env bash
# Backs up CONFIG_ROOT to BACKUP_DEST, without stopping anything:
#   every SQLite database through SQLite's online backup API,
#   each Postgres database through pg_dump,
#   the rest of the tree as files.
#
# Never the library. It is re-obtainable, and too large to copy nightly beside
# the rest. Nothing else copies it either: the host's weekly dump leaves its
# disk out (docs/01-proxmox.md section 4).
# shellcheck disable=SC2034,SC2154  # EXCLUDES is read, and stage set, by ../tools/archive-vm.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/archive-vm.sh
source "${STACK_TOOLS}/archive-vm.sh"

backup_begin "$@"

# Directories whose contents are caches, logs or regenerated on demand, as
# Homarr's Valkey dump is: widget caches, log history and sessions with the
# integrations (packages/redis at v2.17.1). The Postgres data directories are
# here because they are dumped instead, the all-in-one image's cluster that
# Dispatcharr's carry keeps among them, and rendered/ because every `up`
# writes it again from .env. Dispatcharr's DVR writes to /data/recordings,
# fixed at v0.35.1 (apps/channels/tasks.py): media, like the library, and
# growing while a recording runs. DATA_ROOT/recordings is mounted there, so
# on this side of the mount dispatcharr/recordings is an empty mount point.
# Ollama's models are gigabytes the ollama step pulls again, at their pinned
# digest. Audiobookshelf's streams are the segments of each transcode while
# it plays, removed when it stops.
EXCLUDES=(cache Cache logs log transcodes MediaCover ipc-socket rendered jellystat-db dispatcharr-db
          dispatcharr/db dispatcharr/recordings homarr/redis ollama/models audiobookshelf/metadata/streams)

# The *arrs' log databases are large and worthless after a restore.
backup_sqlite --skip logs.db
backup_postgres media-jellystat-db jfstat jfstat jellystat stats
backup_postgres media-dispatcharr-db dispatch dispatcharr dispatcharr iptv
backup_files 1
backup_env optional
backup_end
