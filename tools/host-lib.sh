# shellcheck shell=bash
# What every directory's scripts/lib.sh offers its scripts alike, and Podman
# for its host (podman.sh). Sourced by lib.sh, never executed, once it has set
# ROOT and the STACK_ names podman.sh lists.

# Debian gives /usr/sbin, where nft, runuser and logrotate are, to root's
# PATH alone, in a login and in a command ssh runs alike. Steps run as root
# find them through sudo's secure_path, and the operator's checks find them
# here.
case ":${PATH}:" in *:/usr/sbin:*) ;; *) PATH="${PATH}:/usr/sbin" ;; esac

# shellcheck source=podman.sh
source "$(dirname "${BASH_SOURCE[0]}")/podman.sh" || return 1

# .env is a Compose env file, not a shell script. Sourcing it would execute
# anything it contains and expand a doubled '$$' into a process ID, so every
# script parses it literally through here: no quotes stripped, no '$'
# expanded, the value everything after the first '='. A line that is not
# KEY=value is skipped, which validate.sh fails.
load_env() {
  local file="${1:?load_env needs a path}" line key value
  [[ -f "${file}" ]] || { echo "Missing ${file}: copy .env.example" >&2; exit 1; }
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^[[:space:]]*(#|$) ]] && continue
    [[ "${line}" == *=* ]] || continue
    key="${line%%=*}"
    value="${line#*=}"
    [[ "${key}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    export "${key}=${value}"
  done < "${file}"
}

# Sets KEY to VALUE in an env file, in place of every line that sets it or
# after the last, through a file of its own beside it, at the file's mode and
# owner from the start, renamed over it, so an interrupted run leaves it as
# it was. The value arrives through the environment, never an argument,
# where every local user could read it from /proc while python ran.
#   env_put FILE KEY VALUE
env_put() {
  PUT_VALUE="$3" STACK_TOOLS="${STACK_TOOLS}" python3 -I -B - "$1" "$2" <<'PUT'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from envfile import load, save
path, key = sys.argv[1:]
try:
    save(path, load(path)[0], [(key, os.environ["PUT_VALUE"])])
except ValueError as e:
    sys.exit(str(e))
PUT
}

require_root() {
  [[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
}

# Whether a Compose profile is in COMPOSE_PROFILES, as Compose would read it.
# validate.sh allows the variable to be absent, which means none.
profile_on() {
  local enabled="${COMPOSE_PROFILES:-}"
  [[ ",${enabled// /}," == *",${1:?},"* ]]
}

# Refuses a BACKUP_DEST whose filesystem /etc/fstab mounts and is not mounted
# now. Its disk missing at boot, nofail leaves the empty directory beneath it,
# on the OS disk: the timer's archives would fill that disk, and a drill or a
# restore would find none there (data-disk.sh).
require_backup_dest() {
  local target
  while read -r target; do
    [[ "${target}" == /* && "${target}" != / && "${BACKUP_DEST%/}/" == "${target%/}/"* ]] || continue
    mountpoint -q "${target}" ||
      { echo "${target}, where /etc/fstab mounts BACKUP_DEST's filesystem, is not mounted. Nothing was done: make storage mounts it." >&2; exit 1; }
  done < <(findmnt -s -n -l -o TARGET 2>/dev/null)
  return 0
}

# One backup, drill or restore at a time, and what a run killed outright left
# in BACKUP_DEST removed once the lock is held. Each makes its working files
# there, a backup its .staging-* and <project>-*.tar.gz.partial and a drill or
# a restore its .unpack-*, and removes them in an EXIT trap, which a run ended
# by SIGKILL or a power cut never reaches. The lock is held while any process
# that inherited it runs, a tar outliving its killed script included, so a
# file found while holding it is no live run's. Under /run, at 0700, where
# only root can make anything: an account that could open the file could
# hold the lock. Waits up to $1 minutes for the run that holds it. 0 refuses
# at once.
backup_lock() {
  local minutes="$1" dir="/run/selfhost-${STACK_PROJECT:?}" f why
  local -a left
  install -d -m 0700 "${dir}" 2>/dev/null ||
    { echo "Cannot create ${dir} for the lock a backup, a drill and a restore share. Nothing was written." >&2; exit 1; }
  exec 8>"${dir}/backup.lock"
  if ! flock -n 8; then
    (( minutes > 0 )) ||
      { echo "A backup, a drill or another restore holds ${dir}/backup.lock. Try again once it has finished." >&2; exit 1; }
    echo "A backup, a drill or a restore holds ${dir}/backup.lock. Waiting up to ${minutes} minutes for it to finish."
    flock -w $(( minutes * 60 )) 8 ||
      { echo "${dir}/backup.lock is still held after ${minutes} minutes. Nothing was written." >&2; exit 1; }
  fi
  [[ -d "${BACKUP_DEST}" ]] || return 0
  mapfile -d '' -t left < <(find "${BACKUP_DEST}" -mindepth 1 -maxdepth 1 \
    \( -name '.staging-*' -o -name "${STACK_PROJECT}-*.tar.gz.partial" -o -name '.unpack-*' \) -printf '%f\0')
  for f in "${left[@]}"; do
    why="left by a run killed outright"
    [[ ! -L "${BACKUP_DEST}/${f}" ]] || why="a link, removed as one: no run makes a link there"
    rm -rf -- "${BACKUP_DEST:?}/${f}"
    echo "swept ${f}, ${why}"
  done
}

# A VM's finished archive: <project>-<date>-<time>.tar.gz, named by its
# backup.sh only once it is whole. Everything that looks for one, the prune
# included, looks by this name, so a file of the operator's beside them (the
# gateway's backups once took a stray 2099-notes as the newest) is never
# one. A find -name pattern, or a glob.
# shellcheck disable=SC2034  # read by the VMs' backup, restore, alert and smoke scripts
STACK_ARCHIVE="${STACK_PROJECT:?}-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].tar.gz"
# What a VM's restore.sh writes before it moves CONFIG_ROOT aside, and removes
# once the stack is back: while it stands the tree is half a restore, and
# backup.sh archives nothing.
# shellcheck disable=SC2034  # read by the VMs' backup, restore and smoke scripts, and tools/reinstall.sh by its path
STACK_RESTORE="/var/lib/selfhost-${STACK_PROJECT}/restore-unfinished"

# A title and a message to ALERT_URL, as ntfy takes them. The URL goes in on
# curl's standard input, never in an argument: an ntfy topic is the
# credential, and every local account can read an argument from
# /proc/<pid>/cmdline while curl runs. Three more tries, as the uplink or the
# server may be down for a moment. -f fails only 400 and above, and a
# redirect, which curl does not follow here, delivered nothing, so anything
# but 2xx fails, saying so.
send_alert() {
  local code
  code="$(printf 'url = "%s"\n' "${ALERT_URL:?}" |
    curl -K - -fsS -m 20 --retry 3 --retry-connrefused -o /dev/null -w '%{http_code}' \
      -H "Title: $1" -H "Tags: warning" --data-raw "$2")" || return 1
  [[ "${code}" == 2?? ]] || { echo "ALERT_URL answered ${code}: the alert was not delivered." >&2; return 1; }
}

# Whether a disk is one a storage step partitioned and was cut short on before
# its second file system: the step's own two partitions, backup and NAME, the
# second with nothing on it and the first with nothing or a file system that
# has never been mounted.
half_partitioned() {
  local dev="$1" name="$2" parts
  mapfile -t parts < <(lsblk -nrpo NAME,TYPE "${dev}" | awk '$2 == "part" {print $1}')
  (( ${#parts[@]} == 2 )) &&
    [[ "$(blkid -p -o value -s PART_ENTRY_NAME "${parts[0]}")" == backup ]] &&
    [[ "$(blkid -p -o value -s PART_ENTRY_NAME "${parts[1]}")" == "${name}" ]] &&
    [[ -z "$(wipefs --noheadings "${parts[1]}" 2>/dev/null)" ]] || return 1
  [[ -z "$(wipefs --noheadings "${parts[0]}" 2>/dev/null)" ]] ||
    [[ "$(dumpe2fs -h "${parts[0]}" 2>/dev/null | sed -n 's/^Last mount time: *//p')" == n/a ]]
}

# A variable of .env, as the file has it, for a script that runs without
# load_env's checks.
env_value() { sed -n "s/^${1}=//p" "${ROOT}/.env" 2>/dev/null | tail -n 1; }

# Sets SESSION_ADDR to the Pi's address this SSH session reached, empty at the
# console, and MULTIPLEXER to tmux or screen where the run is inside one. sudo
# drops the login's SSH_CONNECTION and the multiplexer's TMUX or STY, so they
# are read from this run's ancestry.
session_read() {
  local pid=$$ environ
  SESSION_ADDR="" MULTIPLEXER=""
  while [[ "${pid}" =~ ^[0-9]+$ ]] && (( pid > 1 )); do
    environ="$(tr '\0' '\n' 2>/dev/null <"/proc/${pid}/environ" || true)"
    [[ -n "${SESSION_ADDR}" ]] ||
      SESSION_ADDR="$(sed -n 's/^SSH_CONNECTION=[^ ]* [^ ]* \([^ ]*\) .*/\1/p' <<<"${environ}")"
    if [[ -n "${MULTIPLEXER}" ]]; then :
    elif grep -q '^TMUX=' <<<"${environ}"; then MULTIPLEXER=tmux
    elif grep -q '^STY=' <<<"${environ}"; then MULTIPLEXER=screen
    fi
    pid="$(awk '/^PPid:/ { print $2 }' "/proc/${pid}/status" 2>/dev/null || true)"
  done
}
