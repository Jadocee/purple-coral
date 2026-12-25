# shellcheck shell=bash
# The archive a VM's scripts/backup.sh makes and its scripts/restore.sh proves
# and unpacks: <project>-<date>-<time>.tar.gz under BACKUP_DEST, holding
#
#   config.tar          CONFIG_ROOT, less EXCLUDES and every live database
#   sqlite/             a copy of each SQLite database, at its path
#   postgres/*.dump     a pg_dump of each Postgres database
#   env.age, env.names  .env encrypted, or else its variables' names
#   MANIFEST            the checksum of each of these, and of whatever else the
#                       directory's own backup.sh adds
#
# Sourced, never executed, once the caller has sourced its lib.sh. Each
# function stops the caller, through set -e or by itself, on what fails.
#
# backup.sh calls, in this order:
#   backup_begin [--nightly]    sets stage and archive
#   backup_sqlite [OPTION...]   with sqlite-archive.py snapshot's options
#   backup_postgres CONTAINER USER DATABASE NAME [PROFILE]
#   backup_files PASSES [TAR-OPTION...]
#   backup_env required|optional
#   backup_end
# A database that cannot be copied costs the archive that one alone: the rest
# is archived under a name of its own, .incomplete.tar.gz, and the run fails.
# and EXCLUDES, set before the second, names what is not copied: a name at any
# depth, or with a / a path under CONFIG_ROOT.
#
# restore.sh calls:
#   restore_begin [--drill] [ARCHIVE]    sets mode, archive and scratch
#   restore_dumps               reads every Postgres dump to its end
#   restore_proven              checks config.tar, and ends a drill here
#   restore_confirm             asks before anything is touched
#   restore_aside OWNER         moves CONFIG_ROOT aside, once the stack is down
#   restore_up                  starts the stack over the tree restored, and
#                               sets up, which restore.sh then exits with

# The SQLite half, which backup.sh, the drill and the restore must agree on.
SQLITE=(python3 -I "${STACK_TOOLS:?}/sqlite-archive.py")

# --- backup.sh ------------------------------------------------------------------
# Where TZ keeps daylight saving, an hour does not exist on the night the
# clocks go forward, and systemd skips a timer set in it. A timer there runs a
# backup twice a night, the second time an hour after the first, as --nightly:
# that night's backup, and any other night a run that finds tonight's archive
# and does nothing. A person's run takes no option.
backup_begin() {
  local nightly=0
  case "${1:-}" in
    --nightly) nightly=1 ;;
    "") ;;
    *) echo "usage: $0 [--nightly]" >&2; exit 2 ;;
  esac
  require_root
  load_env "${ROOT}/.env"
  require_backup_dest
  # The timer runs this without validate.sh, and to the prune at the end 0 or
  # an empty value would mean keeping no archive, tonight's included.
  [[ "${BACKUP_KEEP:-}" =~ ^[1-9][0-9]*$ ]] ||
    { echo "BACKUP_KEEP='${BACKUP_KEEP:-}' is not a positive number of archives to keep. Nothing was written." >&2; exit 1; }
  python3 -c 'import sqlite3' 2>/dev/null || { echo "python3 with sqlite3 is required." >&2; exit 1; }
  # Waits for the run before it, a drill or a person's backup taking minutes:
  # refused, the night would have no archive. An hour is half the unit's
  # TimeoutStartSec (schedule.sh), and the stamp is taken once it has the lock.
  backup_lock 60
  # The tree a restore left would become the newest archive and, night by
  # night, prune the good ones.
  if [[ -e "${STACK_RESTORE}" ]]; then
    echo "A restore has not finished ($(paste -sd ' ' "${STACK_RESTORE}")). Nothing was backed up." >&2
    echo "Run it again to finish it. If CONFIG_ROOT is known good without that, remove ${STACK_RESTORE}." >&2
    exit 1
  fi
  # After the lock, so a run still writing tonight's archive is waited for and
  # then found. A finished archive alone has the name: a .partial is not one.
  if (( nightly )) &&
     [[ -n "$(find "${BACKUP_DEST}" -maxdepth 1 -name "${STACK_ARCHIVE}" -mmin -720 -print -quit 2>/dev/null)" ]]; then
    echo "An archive finished in the last 12 hours is there already: nothing to do."
    exit 0
  fi
  install -d -m 0700 "${BACKUP_DEST}"
  archive="${BACKUP_DEST:?}/${STACK_PROJECT}-$(date +%Y%m%d-%H%M%S).tar.gz"
  stage="$(mktemp -d "${BACKUP_DEST}/.staging-XXXXXX")"
  # The .partial too: no prune matches it, and one left by a full disk or a
  # timeout would take the room every later night needs.
  trap 'rm -rf -- "${stage:?}" "${archive:?}.partial"' EXIT
  mkdir -p "${stage}/sqlite" "${stage}/postgres"
  lacks=()
}

# A live database file is not copied with the rest. Read in one pass while
# the application writes, it collects pages from different transactions and
# can restore to something that does not open, or, worse, to something that
# opens and is wrong.
backup_sqlite() {
  "${SQLITE[@]}" snapshot "$@" "${CONFIG_ROOT}" "${stage}/sqlite" "${stage}/live.list" "${EXCLUDES[@]}" ||
    lacks+=("a SQLite database named above")
  # Written last, so without it the snapshot itself stopped.
  [[ -s "${stage}/live.list" ]] || { echo "FAIL the SQLite databases could not be looked for. Nothing was written." >&2; exit 1; }
}

# A data directory is never archived as files, so a server that is not running
# leaves its database in no form in the archive: for one the stack always runs,
# or whose profile is on, that is a failed backup, not a quiet one. Over the
# server's own socket, which it trusts and no other container has.
backup_postgres() {
  local container="$1" user="$2" db="$3" name="$4" profile="${5:-}" data
  if [[ "$(pm inspect -f '{{.State.Running}}' "${container}" 2>/dev/null)" == "true" ]]; then
    pm exec "${container}" pg_dump -U "${user}" -d "${db}" -Fc > "${stage}/postgres/${name}.dump" || {
      rm -f -- "${stage:?}/postgres/${name}.dump"
      echo "FAIL pg_dump in ${container} failed" >&2
      lacks+=("${name}'s database")
      return 0
    }
    echo "postgres: ${name} dumped"
    return 0
  fi
  if [[ -z "${profile}" ]]; then
    echo "FAIL ${container} is not running: its database was not dumped" >&2; lacks+=("${name}'s database"); return 0
  elif profile_on "${profile}"; then
    echo "FAIL ${container} is not running, and the ${profile} profile is on: its database was not dumped" >&2; lacks+=("${name}'s database"); return 0
  fi
  data="${CONFIG_ROOT}/${container#"${STACK_PROJECT}-"}"
  if [[ -n "$(ls -A "${data}" 2>/dev/null)" ]]; then
    echo "note: ${container} is not running and the ${profile} profile is off, so the database in"
    echo "      ${data} is in no archive from this one on."
  fi
}

# The live database files are left out by exact path: exactly the ones the
# snapshot step found, so a *.db file that is not SQLite is still archived.
# Nothing is stopped, so a plain file can change, shrink or go while tar reads
# it: GNU tar 1.35 exits 1 for those alone (src/create.c), archiving the rest,
# and a file that shrank as what it had read, padded with zeros to the size it
# began with. With PASSES 1 that is the copy this backup means to take. With
# more, a tree that changed is read again a minute on, the first pass that saw
# no change is kept, and the last is kept whatever it saw. 2 is a failure.
backup_files() {
  local passes="$1" pass rc=0 e
  local -a out=()
  shift
  for e in "${EXCLUDES[@]}"; do
    if [[ "${e}" == */* ]]; then out+=("--exclude=./${e}"); else out+=("--exclude=${e}"); fi
  done
  for (( pass = 1; pass <= passes; pass++ )); do
    if (( pass > 1 )); then
      echo "a file changed while tar read it, so the tree is read again in a minute (pass ${pass} of ${passes})"
      sleep 60
    fi
    rc=0
    tar -C "${CONFIG_ROOT}" "$@" "${out[@]}" --no-wildcards --exclude-from="${stage}/live.list" \
      -cf "${stage}/config.tar" . || rc=$?
    (( rc == 1 )) || break
  done
  (( rc <= 1 )) || exit "${rc}"
  rm -f -- "${stage:?}/live.list"
}

# .env holds every credential in the stack, so it travels encrypted or not at
# all. Left out, the names of its variables stand for it, so a restore knows
# what it has to supply. A night without an archive is worse than one without
# .env, so a run that cannot encrypt it, with no age or a recipient age
# refuses, still writes the archive and then fails, saying why (backup_end):
# validate.sh checks the recipient, but the timer runs this without it. With
# no recipient at all, 'required' fails that way too and 'optional' notes it.
backup_env() {
  env_left_out=""
  if [[ -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
    [[ "$1" == optional ]] || env_left_out="BACKUP_AGE_RECIPIENT is empty"
  elif ! command -v age >/dev/null; then
    env_left_out="age is not installed (make packages builds it)"
  # age's own error says what it refused.
  elif ! age -r "${BACKUP_AGE_RECIPIENT}" -o "${stage}/env.age" "${ROOT}/.env"; then
    env_left_out="age could not encrypt it to BACKUP_AGE_RECIPIENT (make validate checks the recipient)"
  else
    return 0
  fi
  rm -f -- "${stage:?}/env.age"
  grep -oE '^[A-Za-z_][A-Za-z0-9_]*' "${ROOT}/.env" > "${stage}/env.names"
  [[ -n "${env_left_out}" ]] ||
    echo "note: .env NOT included. Set BACKUP_AGE_RECIPIENT, with age from make packages, to encrypt it into each archive."
}

backup_end() {
  local f mark
  local -a old
  # A name STACK_ARCHIVE does not match, so nothing counts it as a night's
  # archive, copies it off or prunes a whole one for it.
  if (( ${#lacks[@]} )); then
    archive="${archive%.tar.gz}.incomplete.tar.gz"
    printf '%s\n' "${lacks[@]}" > "${stage}/LACKS"
  fi
  (cd "${stage}" && find . -type f ! -name MANIFEST -print0 | sort -z | xargs -0 sha256sum > MANIFEST)
  tar -C "${stage}" -czf "${archive}.partial" .
  mv "${archive}.partial" "${archive}"
  chmod 0600 "${archive}"
  echo "wrote ${archive} ($(du -h "${archive}" | cut -f1))"

  mapfile -t old < <(find "${BACKUP_DEST}" -maxdepth 1 -name "${STACK_ARCHIVE%.tar.gz}.incomplete.tar.gz" -printf '%f\n' |
                     sort -r | tail -n +$(( ${#lacks[@]} ? 4 : 1 )))
  for f in "${old[@]}"; do
    rm -f -- "${BACKUP_DEST:?}/${f:?}"
    echo "pruned ${f}"
  done
  if (( ${#lacks[@]} )); then
    echo "FAIL ${archive##*/} holds all but ${lacks[*]}, so it is no whole archive and none was pruned for it." >&2
    echo "     Mend what is named above, then run this again." >&2
    exit 1
  fi

  # The archive just written is one of the BACKUP_KEEP, and never pruned,
  # whatever the stamps of the others say. Each goes with the marker
  # backup-push.sh left beside it, and a marker whose archive went while a
  # push still held it open goes on its own.
  mapfile -t old < <(find "${BACKUP_DEST}" -maxdepth 1 -name "${STACK_ARCHIVE}" ! -name "${archive##*/}" -printf '%f\n' |
                     sort -r | tail -n +"${BACKUP_KEEP}")
  for f in "${old[@]}"; do
    rm -f -- "${BACKUP_DEST:?}/${f:?}" "${BACKUP_DEST:?}/${f:?}.pushed"
    echo "pruned ${f}"
  done
  while IFS= read -r -d '' mark; do
    [[ -e "${mark%.pushed}" ]] || rm -f -- "${mark:?}"
  done < <(find "${BACKUP_DEST}" -maxdepth 1 -name "${STACK_ARCHIVE}.pushed" -print0)

  [[ -z "${env_left_out}" ]] || {
    echo "FAIL .env is NOT in ${archive##*/}, only its variable names: ${env_left_out}." >&2
    echo "     A restore from it needs .env from elsewhere. Set a valid BACKUP_AGE_RECIPIENT and run make packages." >&2
    exit 1
  }
}

# --- restore.sh -----------------------------------------------------------------
restore_begin() {
  local minutes=0
  require_root
  load_env "${ROOT}/.env"
  require_backup_dest
  mode=restore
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
  # can come before any backup, and unpacks in here.
  install -d -m 0700 "${BACKUP_DEST}"
  archive="${1:-}"
  if [[ -z "${archive}" ]]; then
    archive="$(find "${BACKUP_DEST}" -maxdepth 1 -name "${STACK_ARCHIVE}" | sort | tail -n1)"
    [[ -n "${archive}" ]] || { echo "No backup found in ${BACKUP_DEST}." >&2; exit 1; }
    [[ "${mode}" == "drill" ]] || { echo "Name the archive to restore. The newest is ${archive}." >&2; exit 2; }
  fi
  [[ -f "${archive}" ]] || { echo "${archive} does not exist." >&2; exit 1; }
  # Unpacked beside the archives, where backup.sh stages: on Debian 13 /tmp is
  # a tmpfs of half the VM's memory (systemd's tmp.mount), smaller than an
  # archive can grow, and held in RAM beside the running stack.
  scratch="$(mktemp -d "${BACKUP_DEST}/.unpack-XXXXXX")"
  trap 'rm -rf -- "${scratch:?}"' EXIT
  tar -C "${scratch}" -xzf "${archive}"
  (cd "${scratch}" && sha256sum --quiet -c MANIFEST) || { echo "FAIL checksums in ${archive}" >&2; exit 1; }
  [[ ! -s "${scratch}/LACKS" ]] || {
    echo "note: this archive lacks $(paste -sd ',' "${scratch}/LACKS" | sed 's/,/, /g'), as its backup said, so what each belongs to comes back empty."
    [[ "${mode}" == restore ]] || exit 1
  }
}

# Each dump, by the image the stacks pin, so it is read by the release that
# wrote it or a later one: an older pg_restore refuses an archive format newer
# than it knows. Writing the script it would run, pg_restore reads every block
# of the dump without a server. --list reads only the table of contents, which
# a dump cut short still has. The dump reaches it on its standard input: the
# scratch directory is root's alone, which an account's Podman cannot mount.
# Its refusal, exit 1, leaves the container with 3, a status Podman never
# gives its own failures, which are 125 to 127 (podman-run(1), Exit Status).
# Any other status, pg_restore missing or killed among them, leaves the dump
# unread.
restore_dumps() {
  local image dump rc
  image="$(grep -hoE '^[[:space:]]+image:[[:space:]]*docker\.io/library/postgres:[^[:space:]#]+' "${ROOT}"/stacks/*.yaml |
           sed -E 's/^[[:space:]]+image:[[:space:]]*//' | sort -u || true)"
  if [[ -z "${image}" || "${image}" == *$'\n'* ]]; then
    echo "FAIL the stacks pin docker.io/library/postgres $(grep -c . <<<"${image}") times, not once: the dumps are unchecked" >&2
    exit 1
  fi
  for dump in "${scratch}"/postgres/*.dump; do
    [[ -e "${dump}" ]] || continue
    rc=0
    pm run --rm -i --cap-drop ALL --network none "${image}" \
      sh -c 'pg_restore --file=/dev/null; s=$?; [ "$s" -eq 1 ] && s=3; exit "$s"' < "${dump}" || rc=$?
    case "${rc}" in
      0) echo "postgres: $(basename "${dump}") parses" ;;
      3) echo "FAIL $(basename "${dump}") does not parse" >&2; exit 1 ;;
      *) echo "FAIL podman could not run pg_restore (exit ${rc}): $(basename "${dump}") is unchecked" >&2; exit 1 ;;
    esac
  done
}

restore_proven() {
  tar -tf "${scratch}/config.tar" >/dev/null || { echo "FAIL config.tar does not list" >&2; exit 1; }
  [[ "${mode}" == "drill" ]] || return 0
  echo "drill passed: $(basename "${archive}")"
  exit 0
}

restore_confirm() {
  local answer
  # A trailing slash would put the aside inside the tree it moves, and mv would
  # refuse it with the stack already down.
  CONFIG_ROOT="$(realpath -ms "${CONFIG_ROOT}")"
  echo "Restoring $(basename "${archive}") over ${CONFIG_ROOT}."
  read -r -p "Type 'restore' to stop the stack and replace CONFIG_ROOT: " answer
  [[ "${answer}" == "restore" ]] || { echo "Not restored."; exit 1; }
}

# Moves CONFIG_ROOT aside, sets 'aside' to its new place, and makes an empty
# one at 0750 of OWNER, uid:gid. From here until the caller or restore_up
# removes STACK_RESTORE the tree is half a restore, which backup.sh refuses to
# archive. The marker stays if the restore fails, and running it again
# finishes it. The line a failed one left stays too: the tree it set aside held
# the stack as it was before any restore, and this one sets aside only what
# that one left. Sets 'earlier' to those lines.
# shellcheck disable=SC2034  # 'earlier' is read by personal's restore.sh
restore_aside() {
  aside="${CONFIG_ROOT}.pre-restore-$(date +%Y%m%d-%H%M%S)"
  # 0755, as host-prep.sh makes it: on a VM whose stack runs as an account it
  # holds that account's home, and 0700 would lock the account out of its own
  # Podman for the rest of the restore (observed in a test host, 2026-12-01).
  [[ -d "${STACK_RESTORE%/*}" ]] || install -d -m 0755 "${STACK_RESTORE%/*}"
  earlier="$(cat "${STACK_RESTORE}" 2>/dev/null || true)"
  {
    printf 'archive %s, previous tree at %s, started %s\n' "${archive}" "${aside}" "$(date -Is)"
    [[ -z "${earlier}" ]] || printf '%s\n' "${earlier}"
  } > "${STACK_RESTORE}.new"
  mv "${STACK_RESTORE}.new" "${STACK_RESTORE}"
  mv "${CONFIG_ROOT}" "${aside}"
  install -d -o "${1%:*}" -g "${1#*:}" -m 0750 "${CONFIG_ROOT}"
}

# Every app's data is back by now, so a service that stack.sh names as not up
# leaves the restore finished all the same, and 'up' is 3. Any other failure
# of it ends the caller here, with the marker in place.
restore_up() {
  up=0
  "${STACK_TOOLS}/stack.sh" "${ROOT}" up || up=$?
  (( up == 0 || up == 3 )) || exit "${up}"
  rm -f "${STACK_RESTORE:?}"
  echo "Restored. Check the apps, then remove ${aside} once satisfied."
}
