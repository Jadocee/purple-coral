#!/usr/bin/env bash
# Restores CONFIG_ROOT from a backup.sh archive, or proves one would restore.
#
#   --drill [ARCHIVE]   non-destructive: unpack the newest archive (or the one
#                       named) into a scratch directory, check every checksum,
#                       open every SQLite database and read every Postgres
#                       dump to its end. Run weekly by personal-drill.timer.
#   ARCHIVE             stop the stack, move CONFIG_ROOT aside, unpack the
#                       archive in its place with the owners it recorded,
#                       load the database dumps into fresh servers, and start
#                       the stack again.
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

restoring=false
held=()
# The household's timers, if the restore stopped them, are started again on
# every way out but one that leaves CONFIG_ROOT half a restore: before the
# tree is moved (a refusal, a down that failed) nothing they read has
# changed, and after the restore finishes it is whole. Half a restore keeps
# them stopped until a run of this finishes it.
finish() {
  rm -rf "${scratch}"
  if ! ${restoring}; then
    (( ${#held[@]} == 0 )) || systemctl start "${held[@]/%/.timer}"
    return 0
  fi
  echo "The restore did not finish: ${CONFIG_ROOT} is part of one, which backup.sh refuses to" >&2
  echo "archive, and the tree it replaced is at ${aside}. Run this again to finish it." >&2
  if (( ${#held[@]} == 1 )); then
    echo "${held[0]}.timer stays stopped until then." >&2
  elif (( ${#held[@]} > 1 )); then
    echo "${held[0]}.timer and ${held[1]}.timer stay stopped until then." >&2
  fi
}
trap finish EXIT

# Every snapshot opens and has an owner to go back to, and every owner names a
# snapshot.
"${SQLITE[@]}" check --owners "${scratch}/OWNERS" "${scratch}/sqlite"
restore_dumps
restore_proven

# ------------------------------------------------------------------ restore
restore_confirm
cd "${ROOT}"
# The household mirror's timer would fail every fifteen minutes with Actual
# down, and its job would write a budget the moment Actual came back, before
# the restore had finished. The rent book's writes the same budget and
# rent.json, and the bills' bills.json and their calendar. Each is stopped
# here and started again by finish. Enabled, not active, says whether one
# runs: a restore that failed stopped it, and the one that finishes after it
# starts it again.
for timer in personal-household personal-rent personal-bills; do
  if [[ "$(systemctl is-enabled "${timer}.timer" 2>/dev/null)" == enabled ]]; then
    held+=("${timer}")
    systemctl stop "${timer}.timer" "${timer}.service"
  fi
done
# A run of a job (make mirror, make settle) is no unit's container, and down
# leaves it running with its mount of the tree.
runs="$(pm ps --filter 'name=^personal-.*-run-[0-9a-f]+$' --format '{{.Names}}' | paste -sd ' ' -)"
if [[ -n "${runs}" ]]; then
  echo "A run of the stack's jobs is in progress: ${runs}. Nothing was changed. Run this again once it ends." >&2
  exit 1
fi
# Every unit's container, so none keeps a mount of the tree being moved.
"${ROOT}/../tools/stack.sh" "${ROOT}" down
still="$(pm ps --filter 'name=^personal-' --format '{{.Names}}' | paste -sd ' ' -)"
if [[ -n "${still}" ]]; then
  echo "FAIL containers of the stack are still running, so nothing was moved: ${still}" >&2
  echo "     The rest of the stack was stopped. make up starts it again." >&2
  exit 1
fi
restoring=true
restore_aside "${PUID}:${PGID}"
# Each file and directory with the owner and mode it had, by number, as
# backup.sh recorded them: linkding's 33 and Wallos's 82, as the VM numbers
# them, the stack's for the rest. A blanket chown would lock out whichever
# container writes as another.
tar -C "${CONFIG_ROOT}" --numeric-owner --same-owner --same-permissions -xf "${scratch}/config.tar"
"${SQLITE[@]}" place --owners "${scratch}/OWNERS" "${scratch}/sqlite" "${CONFIG_ROOT}"
recorded="$(stat -c %u:%g "${CONFIG_ROOT}")"
if [[ "${recorded}" != "${PUID}:${PGID}" ]]; then
  echo "note: the archive's CONFIG_ROOT belonged to ${recorded}, and PUID:PGID is ${PUID}:${PGID} now."
  echo "      Its files keep the owners they had. host-prep.sh puts each tree's top back below."
fi
./scripts/host-prep.sh >/dev/null
echo "Previous tree kept at ${aside}."

# The database data directories were never archived: a tar of a live one is
# torn. Each server starts empty and takes its dump once it has settled. The
# image's first start answers on its socket from a temporary server it then
# stops (docker-entrypoint.sh, docker_temp_server_start), which listens on no
# TCP address, so each probe asks over TCP. Only the database's own unit is
# started, so its app reads nothing until the load is done.
restore_db() {
  local container="$1" engine="$2" user="$3" db="$4" name="$5" profile="$6"
  local service="${container#personal-}" dump probe tries=0
  case "${engine}" in
    postgres) dump="${scratch}/postgres/${name}.dump"
              probe=(pg_isready -q -h 127.0.0.1 -U "${user}" -d "${db}") ;;
  esac
  [[ -f "${dump}" ]] || return 0
  # Its unit is installed only while its profile is on. One that is off is
  # run once instead, as its unit would run it, and removed after the load.
  if [[ -e "$(stack_unit_dir)/${container}.container" ]]; then
    stack_up "${container}"
  else
    # The host step makes no directory for a profile that is off.
    as_account install -d -m 0750 "${CONFIG_ROOT}/${service}"
    STACK_RUN_AS="${container}" stack_run -d -- "${service}" >/dev/null
  fi
  until pm exec "${container}" "${probe[@]}" >/dev/null 2>&1; do
    (( ++tries < 60 )) || { echo "FAIL ${container} never settled: ${probe[*]}" >&2; exit 1; }
    sleep 5
  done
  case "${engine}" in
    # One transaction, so a load that fails commits nothing.
    postgres)
      pm exec -i "${container}" pg_restore --clean --if-exists --single-transaction -U "${user}" -d "${db}" < "${dump}" ||
        { echo "FAIL $(basename "${dump}") did not load, and none of it was committed" >&2; exit 1; } ;;
  esac
  echo "${engine}: $(basename "${dump}") restored"
  # A database whose profile is off is loaded all the same, ready for the
  # day it is on, and not left running.
  if [[ -n "${profile}" ]] && ! profile_on "${profile}"; then
    pm rm -f "${container}" >/dev/null
  fi
}
for row in "${PERSONAL_DATABASES[@]}"; do
  IFS='|' read -r container engine user db name profile <<<"${row}"
  restore_db "${container}" "${engine}" "${user}" "${db}" "${name}" "${profile}"
done

restore_up
# finish starts the household's timers again, as they were.
restoring=false
if [[ -n "${earlier}" ]]; then
  echo "An earlier restore that did not finish set aside the tree before it, which holds the stack"
  echo "as it was before either: ${earlier//$'\n'/; }"
fi
exit "${up}"
