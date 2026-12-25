#!/usr/bin/env bash
# Removes what a host's install made, or installs it again from nothing: the
# standby's, and the media, apps, personal and Renovate VMs', as the gateway's
# own scripts/gateway-ctl.sh does for the Pi. Each host's make purge and make
# reinstall run it.
#
#   tools/reinstall.sh <dir> purge       stop, then remove what the install made
#   tools/reinstall.sh <dir> reinstall   back up, drill the backup, purge, and install again
#
#   --restore         reinstall: then put the backup back over the new install
#   --from ARCHIVE    reinstall: that archive, rather than a new one
#   --no-backup       reinstall: none at all
#   --yes             do not ask
#
# purge removes every container, volume and network of the host's project,
# the stack's units, their environment files and target, the schedule's
# units, the host's failure counters and state and CONFIG_ROOT, which holds
# every app's data. It turns AppArmor's profile for crun back on where the
# host step turned it off. It keeps what the checkout cannot make again, or
# makes again at a cost: .env, BACKUP_DEST, the media VM's DATA_ROOT, the
# keys under /etc/selfhost-<dir> beside the stack's environment, such as the
# VPN's and Dozzle's pairing, the standby's certificate, which the Pi's sync
# trusts, with its key, the standby's keepalived, the packages, the firewall and
# the service account with its images.
#
# reinstall takes a backup and drills it before it stops anything, on the
# hosts that keep backups, so that what it removes can come back. It refuses
# an archive that the backup setup.sh ends with would delete. One stopped
# part way is recorded, and a second run refuses until it is told which
# archive to go on with: a new one would hold what the first run left rather
# than what it removed. The standby and Renovate keep no backup: the Pi's sync
# makes the standby's settings again, and Renovate's cache is a cache.
#
# A setup that ends in 3 took every step and named those that did not pass, so
# the reinstall goes on to the restore, and ends in 3 as well.
#
# Run as the user who owns the checkout: it asks sudo for each step that needs
# root, and runs setup.sh as that user, as make setup does.
set -euo pipefail

TOOLS="$(cd "$(dirname "$0")" && pwd)"
usage() { sed -n '7,13p' "${TOOLS}/reinstall.sh" | sed 's/^# \{0,1\}//'; }
refuse() { printf '%s\n' "$@" >&2; exit 1; }
say() { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
note() { printf '    %s\n' "$@"; }
# count N NOUN: "1 volume", "2 volumes", "0 volumes".
count() { if (( $1 == 1 )); then printf '1 %s' "$2"; else printf '%s %ss' "$1" "$2"; fi; }

[[ $# -ge 2 ]] || { usage >&2; exit 2; }
ROOT="$(cd "$1" 2>/dev/null && pwd)" || refuse "No such directory: $1"
ACTION="$2"
shift 2
DIR="$(basename "${ROOT}")"
case "${DIR}" in
  standby|media|apps|personal|renovate) ;;
  gateway) refuse "The gateway has its own: make purge and make reinstall run scripts/gateway-ctl.sh." ;;
  *) refuse "${ROOT} is none of the estate's hosts." ;;
esac

# What the host keeps backups of, and what its names start with.
BACKUPS=0
[[ -x "${ROOT}/scripts/backup.sh" && -x "${ROOT}/scripts/restore.sh" ]] && BACKUPS=1
CPREFIX="${DIR}-"
VPREFIX="${DIR}_"
if [[ "${DIR}" == standby ]]; then CPREFIX=sb-; VPREFIX=sb_; fi

# --- what runs as root: one phase at a time -------------------------------------

# The host's own helpers and values, read as its scripts read them.
host_env() {
  # shellcheck source=/dev/null
  source "${ROOT}/scripts/lib.sh"
  load_env "${ROOT}/.env"
}

# The one directory of every app's data, refused unless it is plainly its
# own: absolute, deep enough, and holding neither the backups nor the media.
config_root() {
  local c="${CONFIG_ROOT:-}" p
  [[ -n "${c}" ]] || return 0
  c="$(realpath -m -- "${c}")"
  [[ "${c}" == /*/*/* || "${c}" == /srv/* ]] ||
    refuse "CONFIG_ROOT=${CONFIG_ROOT} is too near the root of the file system for this to remove it."
  for p in "${BACKUP_DEST:-}" "${DATA_ROOT:-}" "${ROOT}"; do
    [[ -n "${p}" ]] || continue
    p="$(realpath -m -- "${p}")"
    [[ "${p}" != "${c}" && "${p}" != "${c}/"* ]] ||
      refuse "${p} is inside CONFIG_ROOT, ${c}, which a purge removes whole. Move it out first."
  done
  printf '%s\n' "${c}"
}

# Every unit the schedule wrote. systemctl exits 1 when none matches.
schedule_units() {
  { systemctl list-unit-files --no-legend "${DIR}-*" 2>/dev/null || true; } | awk '{print $1}'
}

root_stop() {
  local unit timers=() services=() ids=()
  while IFS= read -r unit; do
    case "${unit}" in
      *@.service) ;;
      *.timer) timers+=("${unit}") ;;
      *.service) services+=("${unit}") ;;
    esac
  done < <(schedule_units)
  (( ${#timers[@]} == 0 )) || systemctl disable --now --quiet "${timers[@]}"
  (( ${#services[@]} == 0 )) || systemctl disable --quiet "${services[@]}" 2>/dev/null || true
  systemctl stop "${services[@]}" "${DIR}-alert@*.service" 2>/dev/null || true
  note "$(count "${#timers[@]}" timer) and $(count "${#services[@]}" service) stopped, none left to start at boot"
  # The target, stopped and disabled, which stops every unit in it. Then
  # whatever a timer or a script ran under the project's name, a one-off run
  # included, each removed with the anonymous volumes its image declared.
  pm_ctl disable --now --quiet "${STACK_PROJECT}.target" 2>/dev/null ||
    note "${STACK_PROJECT}.target would not stop, or is not there: the containers are stopped by name"
  mapfile -t ids < <(pm ps -aq --filter "name=^${CPREFIX}" 2>/dev/null)
  if (( ${#ids[@]} )); then
    pm stop "${ids[@]}" >/dev/null 2>&1 || true
    pm rm -f -v "${ids[@]}" >/dev/null
  fi
  note "$(count "${#ids[@]}" container) stopped and removed"
}

# The key of the standby's certificate, which AdGuard alone holds, read as
# nofollow.py reads a container's file.
root_key() {
  local conf
  conf="$(volume_path "${VPREFIX}adguard_conf" 2>/dev/null)" || return 0
  python3 -I -B - "${TOOLS}" "${conf}" <<'KEY'
import sys
import yaml
sys.path.insert(0, sys.argv[1])
import nofollow
try:
    conf = yaml.safe_load(nofollow.read(sys.argv[2], "AdGuardHome.yaml"))
except FileNotFoundError:
    sys.exit()
except OSError as exc:
    sys.exit("    AdGuardHome.yaml could not be read: %s.\n"
             "    The certificate's key goes with it, so the next install makes another pair." % exc.strerror)
print((conf.get("tls") or {}).get("private_key") or "")
KEY
}

root_remove() {
  local vols=() nets=() config units undone
  config="$(config_root)"
  mapfile -t vols < <(pm volume ls -q 2>/dev/null | grep -E "^${VPREFIX}" || true)
  (( ${#vols[@]} == 0 )) || pm volume rm -f "${vols[@]}" >/dev/null
  mapfile -t nets < <(pm network ls --format '{{.Name}}' 2>/dev/null | grep -E "^${VPREFIX}" || true)
  (( ${#nets[@]} == 0 )) || pm network rm -f "${nets[@]}" >/dev/null
  note "$(count "${#vols[@]}" volume) and $(count "${#nets[@]}" network) removed"

  # The stack's units, their environment and the target, which the stack
  # step writes again, each refused unless it is plainly this host's own. The
  # schedule's units, which schedule.sh writes again.
  local unit_dir target_dir uid
  [[ "${STACK_ENV_DIR:-}" == "/etc/selfhost-${DIR}/env" ]] ||
    refuse "The stack's environment would be removed from ${STACK_ENV_DIR:-nowhere}, which is not /etc/selfhost-${DIR}/env."
  # A rootless VM whose install stopped before its host step has no service
  # account, and so no units of its stack to remove.
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]] && { ! uid="$(stack_uid 2>/dev/null)" || ! getent passwd "${uid}" >/dev/null; }; then
    note "no service account yet, so no units of the stack"
  else
    unit_dir="$(stack_unit_dir)"
    [[ "${unit_dir}" =~ ^/etc/containers/systemd/(users/[0-9]+|${STACK_PROJECT})$ ]] ||
      refuse "The stack's units would be removed from ${unit_dir}, which is not this host's own: nothing removed there."
    rm -rf -- "${unit_dir:?}"
    target_dir="$(stack_target_dir)"
    rm -f -- "${target_dir:?}/${STACK_PROJECT:?}.target"
  fi
  rm -rf -- "${STACK_ENV_DIR:?}"
  units="$(find /etc/systemd/system -maxdepth 1 -name "${DIR}-*" \( -type l -o -type f \) -print -delete | wc -l)"
  find /etc/systemd/system -mindepth 2 -maxdepth 2 -name "${DIR}-*" \( -type l -o -type f \) -delete
  systemctl daemon-reload
  systemctl reset-failed "${DIR}-*" 2>/dev/null || true
  pm_ctl daemon-reload 2>/dev/null || true
  note "$(count "${units}" "unit file") removed, and the stack's units, environment files and target"

  # The host's failure counters and state, which its scripts make again.
  find /var/lib -mindepth 1 -maxdepth 1 -type d -name "${DIR}-*" -exec rm -rf -- {} +
  if [[ -n "${config}" && -e "${config}" ]]; then
    rm -rf -- "${config:?}"
    note "${config} removed, every app's data with it"
  fi
  if [[ -d "${ROOT}/config/rendered" ]]; then
    find "${ROOT}/config/rendered" -mindepth 1 ! -type d ! -name .gitkeep -delete
  fi

  # What a rootful host's host step turned off (tools/podman.sh).
  undone="$(stack_apparmor_undo)"
  [[ -z "${undone}" ]] || note "${undone}"

  # The tree a restore left half made has gone, and its mark goes with it, as
  # setup's own backup would refuse for it.
  rm -f -- "/var/lib/selfhost-${DIR}/restore-unfinished"
}

# What of the install is left: nothing but what is kept.
root_leftovers() {
  local left=() names config unit_dir
  config="$(config_root)"
  names="$(pm ps -a --filter "name=^${CPREFIX}" --format '{{.Names}}' 2>/dev/null | xargs || true)"
  [[ -z "${names}" ]] || left+=("containers: ${names}")
  names="$(pm volume ls -q 2>/dev/null | grep -E "^${VPREFIX}" | xargs || true)"
  [[ -z "${names}" ]] || left+=("volumes: ${names}")
  names="$(pm network ls --format '{{.Name}}' 2>/dev/null | grep -E "^${VPREFIX}" | xargs || true)"
  [[ -z "${names}" ]] || left+=("networks: ${names}")
  names="$(schedule_units | xargs)"
  [[ -z "${names}" ]] || left+=("units: ${names}")
  unit_dir="$(stack_unit_dir 2>/dev/null)"
  [[ ! "${unit_dir}" =~ ^/etc/containers/systemd/(users/[0-9]+|${STACK_PROJECT})$ || ! -e "${unit_dir}" ]] ||
    left+=("units: ${unit_dir}")
  [[ -z "${config}" || ! -e "${config}" ]] || left+=("data: ${config}")
  (( ${#left[@]} == 0 )) && return 0
  printf 'still present  %s\n' "${left[@]}" >&2
  return 1
}

# Refused while a backup, a drill or a restore is running or unfinished,
# whichever the host keeps. The restore a reinstall itself stopped in is no
# hindrance: its record says so, and this run makes it again from nothing.
root_check() {
  local lock="/run/selfhost-${DIR}/backup.lock" marker="/var/lib/selfhost-${DIR}/restore-unfinished"
  if [[ -e "${lock}" ]] && ! flock -n "${lock}" true; then
    refuse "A backup, a drill or a restore is running. Run this once it has finished."
  fi
  if [[ -f "${marker}" ]] && ! grep -qsx 'mode=restore' "${STATE_FILE}"; then
    refuse "A restore has not finished: $(head -n 1 "${marker}")" \
           "Finish it first (docs/05-operations.md, Backups)."
  fi
  config_root >/dev/null
}

# A directory of its own: /var/lib/selfhost-<dir> holds the service
# account's home, whose mode this must never change.
STATE_FILE="/var/lib/selfhost-reinstall/${DIR}-unfinished"

if [[ "${ACTION}" == --root ]]; then
  [[ ${EUID} -eq 0 ]] || refuse "--root phases run as root."
  host_env
  case "${1:-}" in
    check) root_check ;;
    stop) root_stop ;;
    key) root_key ;;
    remove) root_remove ;;
    leftovers) root_leftovers ;;
    record) install -d -m 0700 "${STATE_FILE%/*}" && printf '%s\n' "$2" > "${STATE_FILE}" ;;
    recorded) [[ ! -f "${STATE_FILE}" ]] || cat "${STATE_FILE}" ;;
    clear) rm -f -- "${STATE_FILE}" ;;
    *) refuse "Unknown phase: ${1:-}" ;;
  esac
  exit
fi

# --- the run, as the checkout's owner --------------------------------------------

case "${ACTION}" in
  purge|reinstall) ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
RESTORE=0
FROM=""
NO_BACKUP=0
YES=0
while (( $# )); do
  case "$1" in
    --restore) RESTORE=1 ;;
    --from) FROM="${2:?--from needs an archive}"; shift ;;
    --no-backup) NO_BACKUP=1 ;;
    --yes|-y) YES=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; refuse "Unknown argument: $1" ;;
  esac
  shift
done
if [[ "${ACTION}" != reinstall ]] && { (( RESTORE || NO_BACKUP )) || [[ -n "${FROM}" ]]; }; then
  refuse "--restore, --from and --no-backup belong to reinstall."
fi
if (( ! BACKUPS )) && { (( RESTORE || NO_BACKUP )) || [[ -n "${FROM}" ]]; }; then
  refuse "${DIR} keeps no backup, so its reinstall takes none and restores none."
fi
if (( RESTORE && NO_BACKUP )) && [[ -z "${FROM}" ]]; then
  refuse "--restore puts a backup back: take one, which is the default, or name one with --from."
fi

if [[ ${EUID} -eq 0 && "$(stat -c %u "${ROOT}")" != 0 ]]; then
  refuse "Run this as $(stat -c %U "${ROOT}"), who owns the checkout, rather than as root: it calls sudo" \
         "for each step that needs it, as setup.sh does, and the install's own files stay theirs."
fi
[[ -f "${ROOT}/.env" ]] || refuse "There is no .env in ${ROOT}, so no install here to work on: make setup makes one."
command -v podman >/dev/null || refuse "Podman is not installed: ./scripts/setup.sh --only packages installs it."

as_root() {
  if [[ ${EUID} -eq 0 ]]; then "$@"; else sudo "$@"; fi
}
phase() { as_root "${TOOLS}/reinstall.sh" "${ROOT}" --root "$@"; }
# One value of .env at a time, read in a subshell, so that none of them
# reaches the environment setup.sh inherits from here.
env_get() { ( source "${ROOT}/scripts/lib.sh" && load_env "${ROOT}/.env" && printf '%s' "${!1:-}" ); }

confirm() {
  (( YES )) && return 0
  local answer
  read -r -p "Type '$1' to proceed: " answer || answer=""
  [[ "${answer}" == "$1" ]] || refuse "Aborted. Nothing has been stopped or removed."
}

DEST="$(env_get BACKUP_DEST)"
CONFIG="$(env_get CONFIG_ROOT)"
DATA="$(env_get DATA_ROOT)"
# The plan's two lists, each wrapped beside its label.
listed() { fold -s -w 64 <<<"$1" | sed '1!s/^/            /'; }
removed_data=""
[[ -z "${CONFIG}" ]] || removed_data="${CONFIG} with every app's data, "
kept_extra=""
[[ "${DIR}" != standby ]] || kept_extra=", the certificate in tls/ that the Pi's sync trusts, with its key, keepalived"
images="the images"
[[ "$(source "${ROOT}/scripts/lib.sh" >/dev/null 2>&1; printf '%s' "${STACK_ROOTLESS:-0}")" != 1 ]] ||
  images="the service account with its images"
REMOVED="$(listed "${removed_data}every ${CPREFIX} container and ${VPREFIX} volume and network, the stack's units, environment files and target, the schedule's units, the failure counters and state")"
KEPT="$(listed ".env${DEST:+, the backups in ${DEST}}${DATA:+, the media in ${DATA}}, the keys in /etc/selfhost-${DIR} beside the stack's environment${kept_extra}, the packages, the firewall and ${images}")"

# The standby's certificate stays, and is nothing without its key, which goes
# with AdGuard's volume. Its adguard-setup.sh hands the next AdGuard the pair,
# and takes the key from here.
keep_key() {
  local key
  [[ -f "${ROOT}/tls/adguard.crt" ]] || return 0
  key="$(phase key)" || return 0
  [[ -z "${key}" ]] || (umask 077 && printf '%s\n' "${key}" >"${ROOT}/tls/adguard.key")
}

do_stop_and_remove() {
  say "Stopping ${DIR}"
  phase stop
  say "Removing what its install made"
  [[ "${DIR}" != standby ]] || keep_key
  phase remove
  phase leftovers || refuse "" "Not everything was removed (above)."
}

do_purge() {
  phase check
  cat <<PLAN

This stops ${DIR} and removes what its install made:

  removed   ${REMOVED}
  kept      ${KEPT}

PLAN
  (( BACKUPS )) && printf '%s\n\n' "Nothing takes a backup first: make backup does, or make reinstall, which drills it too."
  confirm purge
  do_stop_and_remove
  printf '\nPurged. What stays is listed above. make reinstall, or make setup, installs it again.\n'
}

newest_archive() {
  as_root find "${DEST}" -maxdepth 1 -type f -name "${DIR}-*.tar.gz" 2>/dev/null | sort | tail -n 1
}

# setup.sh ends with a backup of its own, which keeps the newest BACKUP_KEEP
# archives and deletes the others. One it would delete, and so could not be
# put back, is refused before anything is removed.
outlasts_setup() {
  local name="${ARCHIVE##*/}" keep newer
  [[ "${name}" == "${DIR}"-*.tar.gz ]] && as_root test "${ARCHIVE%/*}" -ef "${DEST}" || return 0
  keep="$(env_get BACKUP_KEEP)"
  newer="$(as_root find "${DEST}" -maxdepth 1 -name "${DIR}-*.tar.gz" -printf '%f\n' |
           awk -v name="${name}" '$0 > name' | wc -l)"
  (( newer + 1 < keep )) ||
    refuse "" "Setup ends with a backup, which would delete ${ARCHIVE}: it keeps" \
           "the newest BACKUP_KEEP=${keep}, its own among them, and ${newer} here are newer. Set it to $((newer + 2)) or" \
           "more in .env, then run this again. Nothing has been changed."
}

resume_line() {
  local mode="$1" archive="$2"
  if [[ "${archive}" == none ]]; then printf 'make reinstall'; (( BACKUPS )) && printf ' NO_BACKUP=1'
  else printf 'make reinstall FROM=%s' "${archive}"; fi
  [[ "${mode}" == restore ]] && printf ' RESTORE=1'
  printf '\n'
}

# A reinstall that stopped part way goes on from what it started with, never
# from a backup of what it left.
check_record() {
  local was mode archive
  was="$(phase recorded)"
  [[ -n "${was}" ]] || return 0
  mode="$(sed -n 's/^mode=//p' <<<"${was}")"
  archive="$(sed -n 's/^archive=//p' <<<"${was}")"
  if [[ -n "${FROM}" || ( "${archive}" == none && ( ${NO_BACKUP} -eq 1 || ${BACKUPS} -eq 0 ) ) ]]; then
    note "going on with a reinstall that stopped part way, started $(sed -n 's/^started=//p' <<<"${was}")"
    return 0
  fi
  refuse "A reinstall stopped part way:" "  ${was//$'\n'/$'\n'  }" \
         "Run it again with what it started from, not a backup of what it left:" \
         "  $(resume_line "${mode}" "${archive}")" \
         "Or, if ${DIR} has been put right by hand since: sudo rm ${STATE_FILE}"
}

reinstall_exit() {
  local rc=$?
  (( rc == 0 )) && return 0
  {
    echo
    echo "The reinstall stopped part way (exit ${rc}). Put right what failed above,"
    echo "then run it again from the same starting point:"
    echo "  $(resume_line "${MODE}" "${ARCHIVE:-none}")"
  } >&2
}

do_reinstall() {
  phase check
  check_record
  MODE=fresh
  (( RESTORE )) && MODE=restore

  say "Validating what this installs from"
  "${ROOT}/scripts/validate.sh" ||
    refuse "" "make validate fails (above), and this would install from it. Nothing has been changed."

  ARCHIVE=""
  if [[ -n "${FROM}" ]]; then
    ARCHIVE="$(as_root realpath -e -- "${FROM}" 2>/dev/null)" && as_root test -f "${ARCHIVE}" ||
      refuse "There is no archive at ${FROM}."
  elif (( BACKUPS && ! NO_BACKUP )); then
    say "Backing up ${DIR} as it is"
    local before
    before="$(newest_archive)"
    as_root "${ROOT}/scripts/backup.sh" ||
      refuse "" "The backup failed (above), so nothing has been changed. Put it right, name an archive" \
             "with FROM=, or go without one with NO_BACKUP=1."
    ARCHIVE="$(newest_archive)"
    [[ -n "${ARCHIVE}" && "${ARCHIVE}" != "${before}" ]] ||
      refuse "backup.sh finished, but no new archive is in ${DEST}. Nothing has been changed."
  fi
  if [[ -n "${ARCHIVE}" ]]; then
    outlasts_setup
    say "Drilling ${ARCHIVE}"
    as_root "${ROOT}/scripts/restore.sh" --drill "${ARCHIVE}" ||
      refuse "" "${ARCHIVE} does not restore (above), so nothing has been changed."
  fi

  local backup_line="none: nothing that is removed can come back"
  [[ -n "${ARCHIVE}" ]] && backup_line="${ARCHIVE}, drilled"
  (( BACKUPS )) || backup_line="none kept here"
  cat <<PLAN

This removes ${DIR} and installs it again$([[ ${MODE} == restore ]] && echo ", then puts the backup back over it"):

  removed   ${REMOVED}
  kept      ${KEPT}
  backup    ${backup_line}

PLAN
  confirm reinstall

  # From the stop on, a second run must not back up what this one leaves.
  phase record "$(printf 'mode=%s\narchive=%s\nstarted=%s' "${MODE}" "${ARCHIVE:-none}" "$(date -Is)")"
  trap reinstall_exit EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  do_stop_and_remove

  say "Installing ${DIR} again"
  local ended=0 restored=0
  "${ROOT}/scripts/setup.sh" || ended=$?
  (( ended == 0 || ended == 3 )) || exit "${ended}"
  if [[ ${MODE} == restore ]]; then
    say "Restoring ${ARCHIVE}"
    printf 'restore\n' | as_root "${ROOT}/scripts/restore.sh" "${ARCHIVE}" || restored=$?
    (( restored == 0 || restored == 3 )) || exit "${restored}"
    # The install above gave .env the empty apps' keys, and the restored apps
    # hold their own: every step meets them once more, and takes theirs.
    if [[ "${DIR}" == @(media|apps|personal) ]]; then
      say "Setting up what was restored"
      ended=0
      "${ROOT}/scripts/setup.sh" --reload || ended=$?
      (( ended == 0 || ended == 3 )) || exit "${ended}"
    fi
  fi

  phase clear
  trap - EXIT HUP INT TERM
  echo
  if [[ ${MODE} == restore ]]; then
    echo "Reinstalled, with $(basename "${ARCHIVE}") put back."
  elif [[ "${DIR}" == standby ]]; then
    echo "Reinstalled from nothing. The Pi's next sync, within 15 minutes, pushes its settings here again."
    echo "make standby-sync on the Pi does so now."
  else
    echo "Reinstalled from nothing: every app starts empty, as on a first install (docs/02-install.md)."
    if [[ -n "${ARCHIVE}" ]]; then
      echo "${DIR} as it was is in ${ARCHIVE}, until the backups' own pruning takes it."
      echo "To go back to it: make restore ARCHIVE=${ARCHIVE}"
    fi
  fi
  (( restored == 0 )) || echo "The restore is whole, but for the services it named as not up: make up tries them again."
  (( ended == 0 )) || echo "Setup went on without the steps it named at its end, each there with what tries it again."
  (( ended == 0 && restored == 0 )) || exit 3
}

case "${ACTION}" in
  purge) do_purge ;;
  reinstall) do_reinstall ;;
esac
