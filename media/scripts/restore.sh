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
# shellcheck disable=SC2154  # archive, scratch and aside are set by ../tools/archive-vm.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/archive-vm.sh
source "${STACK_TOOLS}/archive-vm.sh"

restore_begin "$@"
"${SQLITE[@]}" check "${scratch}/sqlite"
restore_dumps
restore_proven

# ------------------------------------------------------------------ restore
restore_confirm
cd "${ROOT}"
"${ROOT}/../tools/stack.sh" "${ROOT}" down
restore_aside "root:${PGID}"
tar -C "${CONFIG_ROOT}" -xf "${scratch}/config.tar"
"${SQLITE[@]}" place "${scratch}/sqlite" "${CONFIG_ROOT}"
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
STACK_WITHOUT="${without}" restore_up
exit "${up}"
