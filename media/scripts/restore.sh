#!/usr/bin/env bash
# Restores CONFIG_ROOT from a backup.sh archive, or proves one would restore.
#
#   --drill [ARCHIVE]   non-destructive: unpack the newest archive (or the one
#                       named) into a scratch directory, check every checksum,
#                       open every database, and read every Postgres dump to
#                       its end. Run weekly by media-drill.timer.
#   ARCHIVE             stop the stack, move CONFIG_ROOT aside, unpack the
#                       archive in its place, reload the Postgres dumps into
#                       fresh servers, and start the stack again.
#
# An untested backup is a belief: the drill is what turns the nightly archive
# into evidence, and it runs unattended because it touches nothing live.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"
require_backup_dest

mode=restore
minutes=0
if [[ "${1:-}" == "--drill" ]]; then
  mode=drill
  minutes=30
  shift
fi
# Before the archive is chosen. The timers can overlap, and a drill refused
# would fail for nothing, so it waits, half its unit's TimeoutStartSec, and
# then takes the archive a backup it waited for has written. A restore is a
# person's to run again, and refuses: one queued behind another is never
# wanted.
backup_lock "${minutes}"
# Made here as backup.sh makes it, since only a backup makes it otherwise: on
# a VM rebuilt from nothing, a restore or a drill of an archive fetched back
# from elsewhere comes before any backup, and unpacks in here.
install -d -m 0700 "${BACKUP_DEST}"
archive="${1:-}"
if [[ -z "${archive}" ]]; then
  archive="$(find "${BACKUP_DEST}" -maxdepth 1 -name 'media-*.tar.gz' | sort | tail -n1)"
  [[ -n "${archive}" ]] || { echo "No backup found in ${BACKUP_DEST}." >&2; exit 1; }
  [[ "${mode}" == "drill" ]] || { echo "Name the archive to restore. The newest is ${archive}." >&2; exit 2; }
fi
[[ -f "${archive}" ]] || { echo "${archive} does not exist." >&2; exit 1; }

# Unpacked beside the archives, where backup.sh stages: on Debian 13 /tmp is a
# tmpfs of half the VM's memory (systemd's tmp.mount), smaller than an archive
# can grow, and held in RAM beside the running stack.
scratch="$(mktemp -d "${BACKUP_DEST}/.unpack-XXXXXX")"
trap 'rm -rf "${scratch}"' EXIT
tar -C "${scratch}" -xzf "${archive}"
(cd "${scratch}" && sha256sum --quiet -c MANIFEST) || { echo "FAIL checksums in ${archive}" >&2; exit 1; }

python3 - "${scratch}/sqlite" <<'CHECK'
import os, sqlite3, sys, urllib.parse
root, bad, count = sys.argv[1], 0, 0
for dirpath, _, files in os.walk(root):
    for name in files:
        path = os.path.join(dirpath, name)
        try:
            # Quoted as backup.sh quotes it: a ? or # would end the path.
            db = sqlite3.connect(f"file:{urllib.parse.quote(path)}?mode=ro", uri=True)
            verdict = db.execute("PRAGMA integrity_check").fetchone()[0]
            tables = db.execute("SELECT count(*) FROM sqlite_master WHERE type='table'").fetchone()[0]
            db.close()
            if verdict != "ok" or tables == 0:
                raise sqlite3.DatabaseError(f"{verdict}, {tables} tables")
            count += 1
        except sqlite3.Error as exc:
            print(f"FAIL {os.path.relpath(path, root)}: {exc}", file=sys.stderr)
            bad += 1
print(f"sqlite: {count} databases open and pass integrity_check")
sys.exit(1 if bad or count == 0 else 0)
CHECK

# The image the stacks pin, so each dump is read by the release that wrote it.
# Pinned apart, the drill lags the stack, and an older pg_restore refuses an
# archive format newer than it knows.
pg_image="$(grep -hoE '^[[:space:]]+image:[[:space:]]*docker\.io/library/postgres:[^[:space:]#]+' "${ROOT}"/stacks/*.yaml |
            sed -E 's/^[[:space:]]+image:[[:space:]]*//' | sort -u || true)"
if [[ -z "${pg_image}" || "${pg_image}" == *$'\n'* ]]; then
  echo "FAIL the stacks pin docker.io/library/postgres $(grep -c . <<<"${pg_image}") times, not once: the dumps are unchecked" >&2
  exit 1
fi
for dump in "${scratch}"/postgres/*.dump; do
  [[ -e "${dump}" ]] || continue
  # Writing the script it would run, pg_restore reads every block of the dump
  # without a server. --list reads only the table of contents, which a dump
  # cut short still has. Its refusal, exit 1, leaves the container with 3, a
  # status Podman never gives its own failures, which are 125 to 127
  # (podman-run(1), Exit Status). Any other status, pg_restore missing or
  # killed among them, leaves the dump unread.
  rc=0
  pm run --rm --cap-drop ALL -v "${dump}:/dump:ro" --network none "${pg_image}" \
    sh -c 'pg_restore --file=/dev/null /dump; s=$?; [ "$s" -eq 1 ] && s=3; exit "$s"' || rc=$?
  case "${rc}" in
    0) echo "postgres: $(basename "${dump}") parses" ;;
    3) echo "FAIL $(basename "${dump}") does not parse" >&2; exit 1 ;;
    *) echo "FAIL podman could not run pg_restore (exit ${rc}): $(basename "${dump}") is unchecked" >&2; exit 1 ;;
  esac
done
tar -tf "${scratch}/config.tar" >/dev/null || { echo "FAIL config.tar does not list" >&2; exit 1; }

if [[ "${mode}" == "drill" ]]; then
  echo "drill passed: $(basename "${archive}")"
  exit 0
fi

# ------------------------------------------------------------------ restore
# A trailing slash would put the aside inside the tree it moves, and mv would
# refuse it with the stack already down.
CONFIG_ROOT="$(realpath -ms "${CONFIG_ROOT}")"
echo "Restoring $(basename "${archive}") over ${CONFIG_ROOT}."
read -r -p "Type 'restore' to stop the stack and replace CONFIG_ROOT: " answer
[[ "${answer}" == "restore" ]] || { echo "Not restored."; exit 1; }

cd "${ROOT}"
"${ROOT}/../tools/stack.sh" "${ROOT}" down
aside="${CONFIG_ROOT}.pre-restore-$(date +%Y%m%d-%H%M%S)"
# The line a failed restore left stays: the tree it set aside held the
# stack as it was before any restore, and this one sets aside only what
# that one left.
install -d -m 0700 "${MEDIA_RESTORE_STATE%/*}"
earlier="$(cat "${MEDIA_RESTORE_STATE}" 2>/dev/null || true)"
{
  printf 'archive %s, previous tree at %s, started %s\n' "${archive}" "${aside}" "$(date -Is)"
  [[ -z "${earlier}" ]] || printf '%s\n' "${earlier}"
} > "${MEDIA_RESTORE_STATE}.new"
mv "${MEDIA_RESTORE_STATE}.new" "${MEDIA_RESTORE_STATE}"
mv "${CONFIG_ROOT}" "${aside}"
install -d -o root -g "${PGID}" -m 0750 "${CONFIG_ROOT}"
tar -C "${CONFIG_ROOT}" -xf "${scratch}/config.tar"
# The snapshots, each where its live database was, into the tree just
# unpacked. It is as the containers left it, links included, so it is walked
# by descriptor and never through a link. Each, and any folder config.tar
# lacks, is made with the umask's mode, as anything new is: a snapshot's own
# is backup.sh's, not the live file's.
python3 -I - "${CONFIG_ROOT}" "${scratch}/sqlite" <<'PLACE'
import os, shutil, sys
root, snaps = sys.argv[1:]
top = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
placed = 0
for dirpath, _, files in os.walk(snaps):
    for name in sorted(files):
        parts = os.path.relpath(os.path.join(dirpath, name), snaps).split(os.sep)
        fd = os.dup(top)
        try:
            for part in parts[:-1]:
                try:
                    os.mkdir(part, 0o777, dir_fd=fd)
                except FileExistsError:
                    pass
                below = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                os.close(fd)
                fd = below
            # config.tar left out the live file and its journals, so nothing
            # is there. Something that is was not put there by this restore.
            out = os.open(parts[-1], os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o666, dir_fd=fd)
        except OSError as exc:
            sys.exit(f"FAIL {'/'.join(parts)}: {exc.strerror}, so its snapshot was not put back")
        finally:
            os.close(fd)
        with open(os.path.join(dirpath, name), "rb") as src, os.fdopen(out, "wb") as dst:
            shutil.copyfileobj(src, dst)
        placed += 1
print(f"sqlite: {placed} databases put back")
PLACE
# host-prep.sh then gives CONFIG_ROOT, and each folder above an app's, back
# to root, before anything runs as the stack's account.
chown -R "${PUID}:${PGID}" "${CONFIG_ROOT}"
./scripts/host-prep.sh >/dev/null
echo "Previous tree kept at ${aside}."

# The Postgres data directories were never archived: a tar of a live one is
# torn. So dispatcharr-db is made here, empty, as scripts/dispatcharr-db.sh
# makes it on a new install. Each server starts alone, its app down with the
# rest of the stack, and takes its dump once it has settled, which pg_isready
# on the socket does not say: the image's initdb answers there from a
# temporary server it then stops (docker-entrypoint.sh,
# docker_temp_server_start), and only the real server listens on TCP. One
# transaction, the schema emptied first, so a load that fails commits
# nothing and leaves the database as initdb made it. A unit is installed
# only while its profile is on: one that is off is run once instead, as its
# unit would run it, and removed after the load, which leaves the database
# ready for the day it is on.
restore_pg() {
  local service="$1" container="$2" dump="$3" probe tries=0 unit=false
  read -ra probe <<< "$4"
  shift 4
  [[ -f "${dump}" ]] || return 0
  if [[ -e "$(stack_unit_dir)/${container}.container" ]]; then
    unit=true
    stack_up "${service}"
  else
    STACK_RUN_AS="${container}" stack_run -d -- "${service}" >/dev/null
  fi
  until pm exec "${container}" "${probe[@]}" >/dev/null 2>&1; do
    (( ++tries < 60 )) || { echo "FAIL ${container} never settled: ${probe[*]}" >&2; exit 1; }
    sleep 5
  done
  # Into an emptied schema, in one transaction with the emptying: --clean
  # drops only what the dump names, so a table a newer release added that
  # refers to one the dump makes again stops the load, as 0.33.0's
  # accounts_userappdata (migration 0008) did a 0.32.0 dump's accounts_user.
  # Emptied, the schema takes the dump whole, and the app's next start
  # migrates it forward. A lock the running app holds fails the load in two
  # minutes rather than holding it. The dump is made SQL in full before psql
  # reads a line, so a dump pg_restore cannot read whole loads nothing.
  # shellcheck disable=SC2016  # the container's shell expands "$@"
  pm exec -i "${container}" sh -c 'f="$(mktemp)" || exit 1
    if pg_restore --clean --if-exists -f "$f"; then
      { printf "SET client_min_messages = warning;\nSET lock_timeout = '"'"'2min'"'"';\nDROP SCHEMA public CASCADE;\nCREATE SCHEMA public;\n"; cat "$f"; } |
        psql -X -q -v ON_ERROR_STOP=1 --single-transaction "$@" >/dev/null
      rc=$?
    else
      rc=1
    fi
    rm -f "$f"
    exit "$rc"' sh "$@" < "${dump}" ||
    { echo "FAIL $(basename "${dump}") did not load, and none of it was committed" >&2; exit 1; }
  if ${unit}; then stack_restart "${service}"; else pm rm -f "${container}" >/dev/null; fi
  echo "postgres: $(basename "${dump}") restored"
}
install -d -o "${PUID}" -g "${PGID}" -m 0750 "${CONFIG_ROOT}/dispatcharr-db"
restore_pg jellystat-db media-jellystat-db "${scratch}/postgres/jellystat.dump" \
  "pg_isready -q -h 127.0.0.1 -U jfstat -d jfstat" -U jfstat -d jfstat
restore_pg dispatcharr-db media-dispatcharr-db "${scratch}/postgres/dispatcharr.dump" \
  "pg_isready -q -h 127.0.0.1 -U dispatch -d dispatcharr" -U dispatch -d dispatcharr

# A database restored from before the homarr profile was on has no account,
# and Homarr would offer its onboarding to the first person through Authentik.
# Where that fails, as with its image not here, it costs Homarr alone.
without=""
"${ROOT}/scripts/homarr.sh" --bootstrap || without=media-homarr
# Every app's data is back by now, so a service that up names as not up leaves
# the restore finished all the same.
up=0
STACK_WITHOUT="${without}" "${ROOT}/../tools/stack.sh" "${ROOT}" up || up=$?
(( up == 0 || up == 3 )) || exit "${up}"
rm -f "${MEDIA_RESTORE_STATE}"
echo "Restored. Check the apps, then remove ${aside} once satisfied."
exit "${up}"
