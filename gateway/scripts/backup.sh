#!/usr/bin/env bash
# Snapshots the state that cannot be rebuilt from this repository.
#
# Losing gw_authentik_db means recreating every provider, application and flow
# by hand, so the Postgres dump is the artefact that matters most. Everything
# written here is verified by scripts/restore.sh --drill.
# -E: the ERR trap below must fire inside sqlite_snapshot() too, or a failed
# snapshot leaves a .partial directory. Every volume, the wildcard key
# included. That no prune ever matches.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

DEST="${1:-${BACKUP_DEST:-/srv/backup/gateway}}"
[[ "${DEST}" == /* ]] || { echo "Destination must be an absolute path." >&2; exit 1; }

# Checked before anything is written. The SQLite snapshots below need it, and
# discovering a missing interpreter after ten minutes of tarring means the ERR
# trap deletes the whole run for a reason that was knowable at the start.
python3 -c 'import sqlite3' 2>/dev/null || {
  echo "python3 with the sqlite3 module is required: apt install python3" >&2
  echo "It takes the CrowdSec and wg-easy database snapshots. A tar of either is not restorable." >&2
  exit 1
}

# One backup or real restore at a time. restore.sh takes the same lock. A dump
# taken while a restore replays its own is a generation that passes the drill
# and holds none of the restored data. The drill and the off-box push read only
# finished generations and lock separately, so a long upload never fails a
# backup. Under /run, where only root can create it: in the world-writable
# /run/lock any account could make the file first and hold it.
LOCK_DIR=/run/gateway
install -d -m 0700 "${LOCK_DIR}" 2>/dev/null ||
  { echo "Cannot create ${LOCK_DIR} as $(id -un): run with sudo (make backup does)." >&2; exit 1; }
exec 8>"${LOCK_DIR}/backup.lock"
flock -n 8 || { echo "A backup or a restore is already running. Try again once it has finished." >&2; exit 1; }

# restore.sh writes this when it sets the live database aside and removes it
# once the gateway is back up. In between, a failed replay may have left an
# empty database, whose dump would become the newest generation.
RESTORE_STATE=/var/lib/gateway-restore/unfinished
if [[ -f "${RESTORE_STATE}" ]]; then
  echo "A restore has not finished ($(tr '\n' ' ' < "${RESTORE_STATE}")). Refusing to back up what it left." >&2
  echo "Run it again to finish it. If the gateway is known good without that, remove ${RESTORE_STATE}." >&2
  exit 1
fi

# A generation is a directory named like a stamp and holding a MANIFEST, here
# and in restore.sh, backup-push.sh and alert.sh: '20*' also matched folders of
# the operator's own, and a stray 2099-notes became the newest backup.
GENERATION='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]'

mkdir -p "${DEST}"
chmod 700 "${DEST}"
# Only the lock holder writes a staging directory, so one that exists now was
# left by a run killed outright: systemd's SIGKILL at TimeoutStartSec runs no
# trap, and is a plaintext copy of every volume that no prune matches.
find "${DEST}" -mindepth 1 -maxdepth 1 -type d -name '.partial-*' -exec rm -rf -- {} +

STAMP="$(date +%Y%m%d-%H%M%S)"
# Staged under a name the generation pattern cannot match, and renamed into
# place only once the manifest and checksums are written. An interrupted run
# used to leave a half-finished directory that looked like the newest backup.
OUT="${DEST}/.partial-${STAMP}"
FINAL="${DEST}/${STAMP}"
mkdir -p "${OUT}"
chmod 700 "${OUT}"
# A signal ends the run as well as cleaning up. A trap that only removed OUT let
# the loop carry on: the next bind made the directory again, and the run was
# promoted without every archive written before the signal.
trap 'rm -rf "${OUT}"' ERR
trap 'rm -rf "${OUT}"; exit 129' HUP
trap 'rm -rf "${OUT}"; exit 130' INT
trap 'rm -rf "${OUT}"; exit 143' TERM
# --mount rather than -v: it refuses a source that is missing instead of
# creating it, and the quoted field carries a comma in BACKUP_DEST.
OUT_MOUNT="type=bind,\"src=${OUT//\"/\"\"}\",dst=/backup"

# gw_authentik_db is deliberately absent: tarring a live Postgres data directory
# produces a torn copy that is worse than useless, because it looks restorable.
# The pg_dump below is the artefact that matters. A real restore moves the
# volume's contents aside and replays the dump into a cluster the image has
# just initialised, which is the path the drill takes too.
#
# gw_uptime_kuma is absent too, and nothing replaces it: every monitor is
# declared in config/templates/uptime-kuma, and on an empty volume the monitors
# step of make reload makes the admin account and every monitor again. What
# is lost is their history, and any monitor made by hand in Kuma's UI.
#
# So is gw_ntfy: its two accounts are made again from .env at its start, and
# what is lost is the last 72 hours of messages, already on the phones.
VOLUMES=(
  gw_traefik_acme
  gw_adguard_conf
  gw_adguard_work
  gw_authentik_media
  gw_authentik_templates
  gw_crowdsec_config
  gw_crowdsec_data
  gw_wg_easy
)

# What tar must not pick up, per volume. gw_crowdsec_data holds a live SQLite
# database. See the snapshot below for why copying it here is worse than not
# copying it at all. The pattern is unanchored so both busybox tar (which walks
# every path component) and GNU tar match it, and the '*' covers the journal and
# any -wal/-shm alongside it: restoring a journal without its database, or a
# database without its journal, is its own corruption.
declare -A VOL_EXCLUDE=(
  [gw_crowdsec_data]='crowdsec.db*'
  [gw_wg_easy]='wg-easy.db*'
)

for vol in "${VOLUMES[@]}"; do
  exclude=()
  [[ -n "${VOL_EXCLUDE[${vol}]:-}" ]] && exclude=( --exclude="${VOL_EXCLUDE[${vol}]}" )
  pm run --rm --network none \
    -v "${vol}:/data:ro" \
    --mount "${OUT_MOUNT}" \
    "${HELPER_IMAGE}" \
    tar czf "/backup/${vol}.tar.gz" -C /data "${exclude[@]}" .
done

# CrowdSec's SQLite database is the first of two artefacts here that a tar cannot copy
# safely, and the reason is specific to how it is configured: the agent IMAGE's
# own config file (upstream build/docker/config.yaml, use_wal: false, not the
# software default, which turns WAL on for a local filesystem) puts the
# database in rollback-journal mode, that line is copied into
# gw_crowdsec_config on first start and never overwritten after, and so the
# writer edits the main file in place. A tar reading it while the LAPI writes
# catches pages from two different transactions. That was measured rather than
# assumed: five of six hot copies of a live database were unopenable, while
# every online-backup snapshot was clean.
#
# The failure this closes is not "the database is lost", it is worse: a torn
# copy is a file that exists, has the right size, and restores. AGENTS.md §5.
#
# There is no sqlite3 binary in the CrowdSec image and cscli has no export, so
# this runs on the host against the volume's real path. The agent's DSN carries
# _busy_timeout=100000, so a writer arriving mid-copy waits rather than erroring.
#
# Both databases are taken through SQLite's online backup API, from the host
# against the volume's real path, neither image carries a sqlite3 binary. Each
# app writes its volume, and could put a link to another app's database where
# its own should be, for the backup to archive under its name and a restore to
# hand over. So each is opened as ../tools/nofollow.py opens a container's
# file, and a link, or anything but a regular file, fails the backup.
sqlite_snapshot() {  # sqlite_snapshot FOLDER NAME DEST
  python3 -I -B - "${ROOT}/../tools" "$1" "$2" "$3" <<'SNAPSHOT'
import sqlite3, sys

tools, folder, name, dst_path = sys.argv[1:5]
sys.path.insert(0, tools)
import nofollow

# mode=rw, not sqlite3.connect(path). The plain form CREATES a missing file, so
# a wrong path would produce a valid, empty database that passes every check the
# drill makes: the exact class of silent pass this snapshot exists to remove.
# rw rather than ro because only a writable open may replay a hot journal.
try:
    src = nofollow.sqlite(folder, name, mode="rw", timeout=180)
except OSError as exc:
    sys.exit(f"{exc.filename}: {exc.strerror}. Nothing was copied from it.")
dst = sqlite3.connect(dst_path)

# pages=-1 copies the whole database under a single read lock. Copying it in
# increments releases the lock between steps and any write in the gap restarts
# the copy from the beginning, which on a busy LAPI can loop until the timeout.
src.backup(dst, pages=-1)

verdict = dst.execute("PRAGMA integrity_check").fetchone()[0]
src.close()
dst.close()
if verdict != "ok":
    sys.exit(f"the snapshot failed integrity_check: {verdict}")
SNAPSHOT
  chmod 600 "$3"
}

EXTRA_ARTEFACTS=()
CROWDSEC_DB_STATE='absent: no database in gw_crowdsec_data at backup time'
CROWDSEC_DATA="$(volume_path gw_crowdsec_data)"
if [[ -e "${CROWDSEC_DATA}/crowdsec.db" || -L "${CROWDSEC_DATA}/crowdsec.db" ]]; then
  sqlite_snapshot "${CROWDSEC_DATA}" crowdsec.db "${OUT}/crowdsec.db"
  CROWDSEC_DB_STATE='crowdsec.db (SQLite online backup, integrity_check ok)'
  EXTRA_ARTEFACTS+=(./crowdsec.db)
fi

# wg-easy 15 keeps the server's private key, every peer key and its own
# configuration in one SQLite database, and it runs in rollback-journal mode
# (observed at 15.4.0), so the CrowdSec argument above applies unchanged: a tar
# passing through it while wg-easy writes collects pages from two transactions.
# The tag is recorded because its schema migrates forward only.
WG_EASY_DB_STATE='absent: no database in gw_wg_easy at backup time'
WG_EASY_TAG="$(sed -n 's/^[[:space:]]*image:[[:space:]]*ghcr\.io\/wg-easy\/wg-easy:\([^@[:space:]]*\)\(@sha256:[0-9a-f]\{64\}\)\{0,1\}$/\1/p' \
               "${ROOT}/stacks/access.yaml" | head -n1)"
WG_EASY_DATA="$(volume_path gw_wg_easy)"
if [[ -e "${WG_EASY_DATA}/wg-easy.db" || -L "${WG_EASY_DATA}/wg-easy.db" ]]; then
  sqlite_snapshot "${WG_EASY_DATA}" wg-easy.db "${OUT}/wg-easy.db"
  WG_EASY_DB_STATE='wg-easy.db (SQLite online backup, integrity_check ok)'
  EXTRA_ARTEFACTS+=(./wg-easy.db)
fi

# --clean --if-exists: restore.sh replays into an empty cluster, where the drops
# are no-ops, but a dump replayed by hand over a populated database replaces
# the objects it names rather than failing at the first CREATE.
pm exec gw-authentik-postgres \
  pg_dump --clean --if-exists -U authentik -d authentik | gzip > "${OUT}/authentik.sql.gz"

# The major that wrote the dump. pg_dump output replays forward, never back:
# 18's sets transaction_timeout, which 16 rejects, so restore.sh can refuse a
# dump from a newer major before it stops anything.
pg_version="$(pm exec gw-authentik-postgres psql -tAX -U authentik -d authentik -c 'show server_version_num')"
if [[ ! "${pg_version}" =~ ^[0-9]+$ ]]; then
  echo "Could not read the Postgres version from gw-authentik-postgres: '${pg_version}'" >&2
  false
fi
pg_major=$(( pg_version / 10000 ))

# .env is never archived in plaintext: it holds the Cloudflare token, the
# Postgres password and the Authentik secret key, and a backup directory is a
# far weaker place to keep them than the gateway itself.
if [[ -n "${BACKUP_AGE_RECIPIENT:-}" ]] && command -v age >/dev/null; then
  age -r "${BACKUP_AGE_RECIPIENT}" -o "${OUT}/env.age" "${ROOT}/.env"
  chmod 600 "${OUT}/env.age"
  env_state="encrypted to ${BACKUP_AGE_RECIPIENT}"
  # Checksummed with the rest: the private key is not on the Pi, so the drill
  # cannot decrypt it, and damage to it would otherwise surface only on the
  # day it is needed.
  EXTRA_ARTEFACTS+=(./env.age)
else
  sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' "${ROOT}/.env" > "${OUT}/env.variables"
  EXTRA_ARTEFACTS+=(./env.variables)
  env_state="omitted: only variable names recorded"
  echo "WARNING: .env was not archived. To include it encrypted, set" >&2
  echo "         BACKUP_AGE_RECIPIENT with make age-key and build age with make" >&2
  echo "         packages. Otherwise keep .env safe somewhere deliberately." >&2
fi

# The router's configuration lives on the router, and only its own UI exports
# it: by hand, into ${DEST}/router/, encrypted there with the same recipient
# (docs/05-router.md §11). The export holds the router's admin credentials and
# the WAN login, so a plaintext one is refused, and the newest encrypted one
# rides along with every backup and so leaves the device with it.
ROUTER_STATE='none: export it by hand (docs/05-router.md §11)'
newest=""
plain=""
for f in "${DEST}/router"/*; do
  [[ -f "${f}" ]] || continue
  if [[ "${f}" != *.age ]]; then
    plain+="${f##*/} "
  elif [[ -z "${newest}" || "${f}" -nt "${newest}" ]]; then
    newest="${f}"
  fi
done
if [[ -n "${plain}" ]]; then
  echo "WARNING: ${DEST}/router holds an unencrypted router export: ${plain}" >&2
  echo "         Encrypt it with age -r \"\${BACKUP_AGE_RECIPIENT}\", then delete it." >&2
fi
if [[ -n "${newest}" ]]; then
  cp "${newest}" "${OUT}/router.age"
  chmod 600 "${OUT}/router.age"
  EXTRA_ARTEFACTS+=(./router.age)
  ROUTER_STATE="router.age, from ${newest##*/}, exported $(date -r "${newest}" +%Y-%m-%d)"
fi

cat > "${OUT}/MANIFEST" <<MANIFEST
created=${STAMP}
host=$(hostname)
domain=${DOMAIN}
authentik_tag=$(sed -nE 's#^[[:space:]]+image:[[:space:]]+ghcr\.io/goauthentik/server:([^@[:space:]]+).*#\1#p' "${ROOT}/stacks/identity.yaml" | head -n1)
volumes=${VOLUMES[*]}
postgres_dump=authentik.sql.gz
postgres_major=${pg_major}
crowdsec_db=${CROWDSEC_DB_STATE}
wg_easy_db=${WG_EASY_DB_STATE}
wg_easy_tag=${WG_EASY_TAG}
env=${env_state}
router_config=${ROUTER_STATE}
MANIFEST

# Checksums cover the manifest too: a truncated volume list would otherwise let
# the drill verify fewer archives than the backup actually contains and still
# report a pass.
( cd "${OUT}" && sha256sum ./*.tar.gz ./authentik.sql.gz "${EXTRA_ARTEFACTS[@]}" MANIFEST > SHA256SUMS )

# Only now does it become a backup, as far as the drill is concerned.
mv "${OUT}" "${FINAL}"
OUT="${FINAL}"
trap - ERR HUP INT TERM

# Keep 15: tail -n +N starts printing at the Nth line, so deleting from +16
# leaves fifteen. The documented count and this number must agree. Only a
# generation is a candidate, and the names travel NUL-separated: xargs split a
# BACKUP_DEST with a space in it, so nothing was ever pruned and the disk filled.
find "${DEST}" -mindepth 1 -maxdepth 1 -type d -name "${GENERATION}" -exec test -f '{}/MANIFEST' ';' -print0 |
  sort -rz | tail -zn +16 | xargs -0r rm -rf --

echo "Backup written to ${OUT}"
echo "Verify it with: ./scripts/restore.sh --drill --from ${OUT}"
