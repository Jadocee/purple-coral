#!/usr/bin/env bash
# Stops everything the gateway runs and starts it again, removes what the
# install made, or installs it again from nothing.
#
#   ./scripts/gateway-ctl.sh stop        stop all of it, and keep it stopped through a reboot
#   ./scripts/gateway-ctl.sh start       bring all of it back, by setup.sh --reload
#   ./scripts/gateway-ctl.sh purge       stop, then remove what the install made
#   ./scripts/gateway-ctl.sh reinstall   back up, drill the backup, purge, and install again
#
#   --restore    reinstall: put the backup back, rather than starting from nothing
#   --from DIR   reinstall: that backup, rather than a new one
#   --no-backup  reinstall: none at all
#   --acme       purge, reinstall: remove the certificate too
#   --force      go on over a WireGuard session, or past a standby that does not answer
#   --yes        purge, reinstall: do not ask
#
# make down stops the containers alone: the timers go on and fail, the host
# bouncer and keepalived keep running, and nothing records that any of it was
# meant to stop. stop moves DNS_VIP to the standby, then disables and stops
# every gateway-* timer and service, the containers of every profile, the host
# bouncer and keepalived. start is setup.sh --reload, whose steps enable and
# start each again, in install order.
#
# purge keeps what this checkout cannot make again, or makes again at a cost:
# .env, whose secrets the VMs hold too. BACKUP_DEST. gw_traefik_acme, since
# Let's Encrypt issues the same names five times a week. The firewall and the
# network units, which keep SSH reachable. The standby sync's record of what
# the standby holds. The LAN inventory's baseline. The geoblock's list. The
# images and the packages. The rest of what the install made goes: every gw-
# container, gw_ volume and gw_ network, the stack's units and environment
# files, the schedule's units, the failure counters and the rendered
# configuration. AppArmor's profile for crun comes back on where the host step
# turned it off.
#
# reinstall backs up and drills the backup before it stops anything, so what it
# removes can come back. One stopped part way is recorded, and a second run
# refuses until it is told which backup to go on with: the default, a new one,
# would hold what the first run left rather than what it removed.
#
# Steps needing root call sudo themselves, as setup.sh's do, so run this as the
# user who owns the checkout.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() { sed -n '5,15p' "$0" | sed 's/^# \?//'; }

ACTION="${1:-}"
case "${ACTION}" in
  stop|start|purge|reinstall) shift ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

RESTORE=0
FROM=""
NO_BACKUP=0
ACME=0
FORCE=0
YES=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --restore) RESTORE=1 ;;
    --from) FROM="${2:?--from needs a backup directory}"; shift ;;
    --no-backup) NO_BACKUP=1 ;;
    --acme) ACME=1 ;;
    --force) FORCE=1 ;;
    --yes|-y) YES=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

refuse() { printf '%s\n' "$@" >&2; exit 1; }
say()    { printf '\n\033[1m==> %s\033[0m\n' "$1"; }
note()   { printf '    %s\n' "$@"; }
# count N NOUN: "1 volume", "2 volumes", "0 volumes".
count()  { if (( $1 == 1 )); then printf '1 %s' "$2"; else printf '%s %ss' "$1" "$2"; fi; }

if [[ "${ACTION}" != reinstall ]] && [[ ${RESTORE} -eq 1 || ${NO_BACKUP} -eq 1 || -n "${FROM}" ]]; then
  refuse "--restore, --from and --no-backup belong to reinstall."
fi
if [[ ${ACME} -eq 1 && "${ACTION}" != purge && "${ACTION}" != reinstall ]]; then
  refuse "--acme belongs to purge and reinstall."
fi
if [[ ${RESTORE} -eq 1 && ${ACME} -eq 1 ]]; then
  refuse "--restore puts gw_traefik_acme back from the backup, so --acme would remove it for nothing."
fi
if [[ ${RESTORE} -eq 1 && ${NO_BACKUP} -eq 1 && -z "${FROM}" ]]; then
  refuse "--restore puts a backup back: take one, which is the default, or name one with --from."
fi

if [[ ${EUID} -eq 0 && "$(stat -c %u "${ROOT}")" != 0 ]]; then
  refuse "Run this as $(stat -c %U "${ROOT}"), who owns the checkout, rather than as root: it calls sudo" \
         "for each step that needs it, as setup.sh does, and the install's own files stay theirs."
fi
[[ -f "${ROOT}/.env" ]] ||
  refuse "There is no .env in ${ROOT}, so no install here to work on: make setup makes one."
command -v podman >/dev/null ||
  refuse "Podman is not installed: ./scripts/setup.sh --only packages installs it."

# The same escalation as setup.sh's: the checkout stays this user's.
as_root() {
  if [[ ${EUID} -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null; then
    sudo "$@"
  else
    echo "This needs root and sudo is not installed. Run it as root." >&2
    return 1
  fi
}

# One value of .env at a time, read in a subshell, so that none of them reaches
# the environment setup.sh inherits from here.
env_get() { ( load_env "${ROOT}/.env" && printf '%s' "${!1:-}" ); }

# The stack is root's Podman, run by systemd: its units through
# ../tools/stack.sh, which asks for sudo itself, and its containers, volumes
# and networks through root's podman.
stack() { "${ROOT}/../tools/stack.sh" "${ROOT}" "$@"; }
podman_root() { as_root podman "$@"; }
# Where the stack's units, their environment and its target are installed
# (../tools/podman.sh).
UNIT_DIR=/etc/containers/systemd/gateway
UNIT_ENV=/etc/selfhost-gateway/env
UNIT_TARGET=/etc/systemd/system/gateway.target

FAILOVER=0
[[ -n "$(env_get DNS_VIP)$(env_get STANDBY_LAN_IP)" ]] && FAILOVER=1
DEST="$(env_get BACKUP_DEST)"
DEST="${DEST:-/srv/backup/gateway}"
STATE=/var/lib/gateway-reinstall/unfinished
# backup.sh's definition of a generation. See there.
GENERATION='[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]'
KEEP=" gw_traefik_acme "
[[ ${ACME} -eq 1 ]] && KEEP=" "

# --- checks made before anything changes ---------------------------------------

# A peer's session ends with wg-easy, and this run with it, part way through.
over_wireguard() {
  local conn="${SSH_CONNECTION:-}" subnet
  subnet="$(env_get WG_SUBNET)"
  [[ -n "${conn}" && -n "${subnet}" ]] || return 1
  python3 -c 'import ipaddress, sys
sys.exit(ipaddress.ip_address(sys.argv[1]) not in ipaddress.ip_network(sys.argv[2], strict=False))' \
    "${conn%% *}" "${subnet}" 2>/dev/null
}

preconditions() {
  local conn="${SSH_CONNECTION:-}"
  if [[ ${FORCE} -ne 1 ]] && over_wireguard; then
    refuse "This session comes from ${conn%% *}, inside WG_SUBNET, so it ends when wg-easy stops, and" \
           "this run with it. Run it from the LAN or a console, or inside tmux with --force."
  fi
  # backup.sh and a real restore hold backup.lock, a drill drill.lock.
  if as_root test -e /run/gateway/backup.lock && ! as_root flock -n /run/gateway/backup.lock true; then
    refuse "A backup or a restore is running. Run this once it has finished."
  fi
  if as_root test -e /run/gateway/drill.lock && ! as_root flock -n /run/gateway/drill.lock true; then
    refuse "A restore drill is running. Run this once it has finished."
  fi
}

# What restore.sh keeps until someone decides it can go, neither of which a
# purge may take with the rest.
purge_preconditions() {
  if as_root test -f /var/lib/gateway-restore/unfinished; then
    refuse "A restore has not finished ($(as_root cat /var/lib/gateway-restore/unfinished | tr '\n' ' '))." \
           "Finish it, or go back to the database it set aside: docs/01-install.md, Backup and restore."
  fi
  if podman_root volume exists gw_authentik_db_prerestore 2>/dev/null; then
    refuse "gw_authentik_db_prerestore holds the database an earlier restore replaced. Once Authentik" \
           "works without it: sudo podman volume rm gw_authentik_db_prerestore"
  fi
}

confirm() {
  [[ ${YES} -eq 1 ]] && return 0
  local answer
  read -r -p "Type '$1' to proceed: " answer || answer=""
  [[ "${answer}" == "$1" ]] || refuse "Aborted. Nothing has been stopped or removed."
}

# --- stop ------------------------------------------------------------------------

unit_exists() { [[ -n "$(systemctl list-unit-files --no-legend "$1" 2>/dev/null)" ]]; }

stop_exit() {
  local rc=$?
  [[ ${rc} -eq 0 ]] ||
    printf '\nThe gateway is part way stopped (exit %s). Run this again, or bring it back with: make start\n' "${rc}" >&2
}

do_stop() {
  say "Moving DNS off this Pi"
  if [[ ${FAILOVER} -eq 0 ]]; then
    note "Failover is off, so nothing answers the LAN's DNS until start."
  elif ! as_root env FORCE="${FORCE}" ./scripts/failover-ctl.sh handover; then
    [[ ${FORCE} -eq 1 ]] ||
      refuse "" "The standby has not taken DNS_VIP, and stopping would leave the LAN without DNS." \
             "Nothing has been stopped. Fix the standby (docs/07-standby.md), or go on with --force."
    note "--force: going on. Whatever holds DNS_VIP once keepalived stops here answers the LAN."
  fi

  trap stop_exit EXIT
  # Timers first, and the path that wakes the Proxmox host, so nothing starts
  # while their services stop. A disabled timer
  # stays off through a reboot. The services they start have no [Install], bar
  # gateway-geo-restore.service, which follows each ruleset load.
  say "Stopping the schedule"
  local unit timers=() services=() enabled=()
  while read -r unit _; do
    case "${unit}" in
      *@.service) ;;
      *.timer|*.path) timers+=("${unit}") ;;
      *.service) services+=("${unit}") ;;
    esac
  done < <(systemctl list-unit-files --no-legend 'gateway-*' 2>/dev/null)
  if [[ ${#timers[@]} -gt 0 ]]; then
    as_root systemctl disable --now --quiet "${timers[@]}"
  fi
  for unit in "${services[@]}"; do
    if [[ "$(systemctl is-enabled "${unit}" 2>/dev/null)" == enabled ]]; then
      enabled+=("${unit}")
    fi
  done
  if [[ ${#enabled[@]} -gt 0 ]]; then
    as_root systemctl disable --quiet "${enabled[@]}"
  fi
  if [[ ${#services[@]} -gt 0 ]]; then
    as_root systemctl stop "${services[@]}" 'gateway-alert@*.service'
  fi
  note "$(count "${#timers[@]}" timer) and $(count "${#services[@]}" service) stopped, none of them left to start at boot"

  # The stack's target, stopped and disabled, which stops every unit in it and
  # keeps them down through a reboot: start's stack step enables it again.
  # Then whatever a timer or a script ran under a gw- name of its own. Each is
  # removed with -v, which takes the anonymous volumes an image declares and
  # no named one: once its container is gone, nothing would use them again.
  say "Stopping the containers"
  local ids=()
  as_root systemctl disable --now --quiet gateway.target 2>/dev/null ||
    note "gateway.target would not stop (above). The containers are stopped by name instead"
  # The target's stop returns before its units have stopped, so each is stopped
  # by name too, which is waited for.
  as_root systemctl stop 'gw-*.service' 2>/dev/null || true
  # One may go between the list and the stop, which --ignore excuses.
  mapfile -t ids < <(podman_root ps -aq --filter name=^gw-)
  if [[ ${#ids[@]} -gt 0 ]]; then
    podman_root stop --ignore "${ids[@]}" >/dev/null
    podman_root rm -f --ignore -v "${ids[@]}" >/dev/null
  fi
  # wg-easy runs on the host's network, and a wg0 it left would go on admitting
  # every peer it knew, with no container behind it.
  if ip link show wg0 >/dev/null 2>&1; then
    as_root ip link delete wg0
    note "wg0 was still up without wg-easy. Removed"
  fi

  say "Stopping the host bouncer$([[ ${FAILOVER} -eq 1 ]] && echo " and keepalived")"
  if unit_exists crowdsec-firewall-bouncer.service; then
    as_root systemctl disable --now --quiet crowdsec-firewall-bouncer
  fi
  # After the handover, so the standby already holds DNS_VIP. With failover off,
  # failover-setup.sh has disabled it, and anything else running it is not ours.
  if [[ ${FAILOVER} -eq 1 ]] && unit_exists keepalived.service; then
    as_root systemctl disable --now --quiet keepalived
  fi

  running || refuse "" "Not everything stopped (above)."
  trap - EXIT
}

# What of the gateway still runs. Nothing, once stopped.
running() {
  local left=() names units
  names="$(podman_root ps --filter name=^gw- --format '{{.Names}}' | xargs)"
  [[ -z "${names}" ]] || left+=("containers: ${names}")
  units="$(systemctl list-units --no-legend --plain --state=active 'gateway-*' 'gw-*' gateway.target 2>/dev/null | awk '{print $1}' | xargs)"
  [[ -z "${units}" ]] || left+=("units: ${units}")
  if systemctl is-active --quiet crowdsec-firewall-bouncer 2>/dev/null; then
    left+=("crowdsec-firewall-bouncer")
  fi
  if [[ ${FAILOVER} -eq 1 ]] && systemctl is-active --quiet keepalived 2>/dev/null; then
    left+=("keepalived")
  fi
  if ip link show wg0 >/dev/null 2>&1; then
    left+=("wg0")
  fi
  [[ ${#left[@]} -eq 0 ]] && return 0
  printf 'still running  %s\n' "${left[@]}" >&2
  return 1
}

# --- purge -----------------------------------------------------------------------

remove_all() {
  say "Removing the containers, volumes and networks"
  local ids=() vols=() nets=() name
  mapfile -t ids < <(podman_root ps -aq --filter name=^gw-)
  if [[ ${#ids[@]} -gt 0 ]]; then
    podman_root rm -f -v "${ids[@]}" >/dev/null
  fi
  while IFS= read -r name; do
    if [[ -n "${name}" && "${KEEP}" != *" ${name} "* ]]; then
      vols+=("${name}")
    fi
  done < <(podman_root volume ls -q | grep -E '^gw_' || true)
  if [[ ${#vols[@]} -gt 0 ]]; then
    podman_root volume rm "${vols[@]}" >/dev/null
  fi
  mapfile -t nets < <(podman_root network ls --format '{{.Name}}' | grep -E '^gw_' || true)
  if [[ ${#nets[@]} -gt 0 ]]; then
    podman_root network rm "${nets[@]}" >/dev/null
  fi
  note "$(count "${#ids[@]}" container), $(count "${#vols[@]}" volume) and $(count "${#nets[@]}" network) removed$(
        [[ ${ACME} -eq 1 ]] || echo " (gw_traefik_acme kept)")"

  # Every gateway-* unit is schedule.sh's, and it writes each again.
  say "Removing the schedule's units, the failure counters and the rendered files"
  local units undone
  units="$(as_root find /etc/systemd/system -name 'gateway-*' \( -type l -o -type f \) -print -delete | wc -l)"
  # The stack's own: the units the stack step rendered, their environment and
  # the target, which it writes again.
  as_root rm -rf "${UNIT_DIR:?}" "${UNIT_ENV:?}" "${UNIT_TARGET:?}"
  as_root rm -f /etc/logrotate.d/gateway-traefik
  as_root systemctl daemon-reload
  as_root systemctl reset-failed 'gateway-*' 2>/dev/null || true
  as_root rm -rf /var/lib/gateway-alert /var/lib/gateway-heartbeat /var/lib/gateway-smoke \
    /var/lib/gateway-adguard-theme /var/lib/gateway-pg-upgrade /var/lib/gateway-wake
  # Each service's secrets and Dozzle's pair, which the host step writes from .env.
  as_root rm -rf /etc/selfhost-gateway/secrets /etc/selfhost-gateway/dozzle-pair
  as_root find "${ROOT}/config/rendered" -mindepth 1 ! -type d ! -name .gitkeep -delete
  as_root find "${ROOT}/config/rendered" -mindepth 1 -type d -empty -delete
  note "$(count "${units}" "unit file") and links removed"

  # What the host step turned off where the Pi's kernel has AppArmor on.
  undone="$(as_root bash -c 'source "$1" && stack_apparmor_undo' bash "${ROOT}/../tools/podman.sh")"
  [[ -z "${undone}" ]] || note "${undone}"

  leftovers || refuse "" "Not everything was removed (above)."
}

# What of the install is still there. Nothing but the kept, once purged.
leftovers() {
  local left=() names
  names="$(podman_root ps -a --filter name=^gw- --format '{{.Names}}' | xargs)"
  [[ -z "${names}" ]] || left+=("containers: ${names}")
  names="$(podman_root volume ls -q | grep -E '^gw_' | grep -vxF -e "${KEEP// /}" | xargs || true)"
  [[ -z "${names}" ]] || left+=("volumes: ${names}")
  names="$(podman_root network ls --format '{{.Name}}' | grep -E '^gw_' | xargs || true)"
  [[ -z "${names}" ]] || left+=("networks: ${names}")
  as_root test -e "${UNIT_DIR}" && left+=("units: ${UNIT_DIR}")
  names="$(systemctl list-unit-files --no-legend 'gateway-*' 2>/dev/null | awk '{print $1}' | xargs)"
  [[ -z "${names}" ]] || left+=("units: ${names}")
  [[ ${#left[@]} -eq 0 ]] && return 0
  printf 'still present  %s\n' "${left[@]}" >&2
  return 1
}

REMOVED_LIST="every gw- container and gw_ network, every gw_ volume not kept
            below, the stack's units, the schedule's units, the failure
            counters, the rendered configuration, the services' secret files
            and AdGuard's theme"
KEPT_LIST=".env, the backups in ${DEST}, $([[ ${ACME} -eq 1 ]] || echo "gw_traefik_acme, ")the
            firewall and the network units, the standby sync's record with
            the LAN inventory's baseline and the geoblock's list, the images
            and the packages, with the host bouncer and keepalived disabled"
LOST_LIST="WireGuard's peers, so each device needs a new configuration.
            Authentik's accounts, so a new install gives each person a new
            identity in every app that signs in through it. AdGuard's
            clients, custom rules and lists added by hand, its settings and
            blocklists coming back as setup.sh declares them. CrowdSec's
            decisions, Uptime Kuma's history and the log archive"

do_purge() {
  preconditions
  purge_preconditions
  cat <<PLAN

This stops the gateway and removes what its install made:

  removed   ${REMOVED_LIST}
  lost      ${LOST_LIST}
  kept      ${KEPT_LIST}

Nothing takes a backup first: make backup does, or make reinstall, which
drills it too.
PLAN
  confirm purge
  do_stop
  remove_all
  cat <<'DONE'

Purged. What stays is listed above. make reinstall, or ./scripts/setup.sh,
installs it again.
DONE
}

# --- reinstall -------------------------------------------------------------------

# Nothing, rather than a failure, before the first backup makes BACKUP_DEST.
newest_backup() {
  { as_root find "${DEST}" -mindepth 1 -maxdepth 1 -type d -name "${GENERATION}" \
      -exec test -f '{}/MANIFEST' ';' -print 2>/dev/null || true; } | sort | tail -n 1
}

# backup.sh dumps Authentik's database through its running Postgres, and a
# stopped gateway has none: it is started alone, for the dump.
ensure_postgres() {
  [[ "$(podman_root inspect -f '{{.State.Running}}' gw-authentik-postgres 2>/dev/null)" == true ]] && return 0
  note "starting gw-authentik-postgres alone, for the dump"
  as_root ./scripts/secret-files.sh ||
    refuse "" "Postgres's password file could not be written from .env (above), so nothing has been" \
           "backed up or changed."
  stack up authentik-postgres ||
    refuse "" "Postgres did not start (above), so nothing has been backed up or changed. Name an" \
           "earlier backup with FROM=, or go without one with NO_BACKUP=1."
  local waited=0
  until podman_root exec gw-authentik-postgres pg_isready -q -h 127.0.0.1 -U authentik -d authentik 2>/dev/null; do
    [[ ${waited} -lt 120 ]] ||
      refuse "gw-authentik-postgres was not ready after 120 s. Nothing has been backed up or changed."
    sleep 2
    waited=$((waited + 2))
  done
}

# Run again, a reinstall that stopped part way goes on with the backup it took,
# named as FROM=, or with none when it took none.
resume_line() {
  local mode="$1" backup="$2"
  if [[ "${backup}" == none ]]; then
    printf 'make reinstall NO_BACKUP=1'
  else
    printf 'make reinstall FROM=%s' "${backup}"
  fi
  [[ "${mode}" == restore ]] && printf ' RESTORE=1'
  printf '\n'
}

check_record() {
  as_root test -f "${STATE}" || return 0
  local was mode backup
  was="$(as_root cat "${STATE}")"
  mode="$(sed -n 's/^mode=//p' <<<"${was}")"
  backup="$(sed -n 's/^backup=//p' <<<"${was}")"
  if [[ -n "${FROM}" || ( "${backup}" == none && ${NO_BACKUP} -eq 1 ) ]]; then
    note "going on with a reinstall that stopped part way, started $(sed -n 's/^started=//p' <<<"${was}")"
    return 0
  fi
  refuse "A reinstall stopped part way:" "  ${was//$'\n'/$'\n'  }" \
         "Run it again with what it started from, not a backup of what it left:" \
         "  $(resume_line "${mode}" "${backup}")" \
         "Or, if the gateway has been put right by hand since: sudo rm ${STATE}"
}

# From here on the way on is setup.sh's own, which takes the record away once a
# whole run of it ends well.
SETTING_UP=0
setting_up() {
  SETTING_UP=1
  echo "phase=setup" | as_root tee -a "${STATE}" >/dev/null
}
reinstall_exit() {
  local rc=$?
  [[ ${rc} -eq 0 ]] && return 0
  if [[ ${SETTING_UP} -eq 1 ]]; then
    printf '\n%s\n%s\n' "The old gateway is removed, and the install after it stopped (exit ${rc}). Go on with the" \
      "command above. Do not run make reinstall again, which would remove what is installed by now." >&2
    return 0
  fi
  {
    echo
    echo "The reinstall stopped part way (exit ${rc}). Put right what failed above,"
    echo "then run it again from the same starting point:"
    if as_root test -f /var/lib/gateway-restore/unfinished; then
      echo "  sudo ./scripts/restore.sh --from ${BACKUP} --yes && make reload && sudo rm ${STATE}"
    else
      echo "  $(resume_line "${MODE}" "${BACKUP:-none}")"
    fi
    if [[ ${FAILOVER} -eq 1 ]]; then
      echo "Meanwhile the standby holds DNS_VIP, until keepalived runs here again."
    fi
  } >&2
}

do_reinstall() {
  preconditions
  purge_preconditions
  check_record
  MODE=fresh
  [[ ${RESTORE} -eq 1 ]] && MODE=restore

  say "Validating what this installs from"
  ./scripts/validate.sh ||
    refuse "" "make validate fails (above), and this would install from it. Nothing has been changed."

  BACKUP=""
  if [[ -n "${FROM}" ]]; then
    if ! BACKUP="$(as_root realpath -e -- "${FROM}" 2>/dev/null)" || ! as_root test -d "${BACKUP}"; then
      refuse "There is no backup directory at ${FROM}."
    fi
  elif [[ ${NO_BACKUP} -eq 0 ]]; then
    say "Backing up the gateway as it is"
    ensure_postgres
    local before
    before="$(newest_backup)"
    as_root ./scripts/backup.sh ||
      refuse "" "The backup failed (above), so nothing has been changed. Put it right, name an earlier" \
             "backup with FROM=, or go without one with NO_BACKUP=1."
    BACKUP="$(newest_backup)"
    [[ -n "${BACKUP}" && "${BACKUP}" != "${before}" ]] ||
      refuse "backup.sh finished, but no new generation is in ${DEST}, so nothing has been changed."
  fi
  if [[ -n "${BACKUP}" ]]; then
    say "Drilling ${BACKUP}"
    as_root ./scripts/restore.sh --drill --from "${BACKUP}" ||
      refuse "" "${BACKUP} does not restore (above), so nothing has been changed."
  fi

  local backup_line="none: nothing that is removed can come back"
  [[ -n "${BACKUP}" ]] && backup_line="${BACKUP}, drilled"
  local dns="The standby holds DNS_VIP from the stop on, so the LAN keeps its DNS."
  [[ ${FAILOVER} -eq 1 ]] ||
    dns="Failover is off, so the LAN has no DNS from the stop until AdGuard answers again."
  echo
  if [[ ${MODE} == restore ]]; then
    cat <<PLAN
This removes the gateway, installs it again and puts the backup back:

  removed   ${REMOVED_LIST}
  restored  AdGuard, Authentik, CrowdSec, wg-easy and the certificate, from
            the backup below. Uptime Kuma's history and the log archive are
            in no backup, and start again
  kept      ${KEPT_LIST}
  backup    ${backup_line}

${dns}
PLAN
  else
    cat <<PLAN
This removes the gateway and installs it again from nothing:

  removed   ${REMOVED_LIST}
  lost      ${LOST_LIST}
  kept      ${KEPT_LIST}
  backup    ${backup_line}

${dns}
PLAN
  fi
  confirm reinstall

  do_stop
  # From here on a second run must not back up what this one leaves.
  as_root install -d -m 0700 "${STATE%/*}"
  printf 'mode=%s\nbackup=%s\nstarted=%s\n' "${MODE}" "${BACKUP:-none}" "$(date -Is)" |
    as_root tee "${STATE}" >/dev/null
  trap reinstall_exit EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  remove_all

  if [[ ${MODE} == restore ]]; then
    # The networks and volumes first, then the backup into them, then the rest
    # of the install over it. host-prep.sh's gw_authentik_db is dropped while
    # still empty, so restore.sh has no database to set aside for later.
    say "Preparing the host for the restore"
    as_root ./scripts/host-prep.sh
    podman_root volume rm gw_authentik_db >/dev/null
    say "Restoring ${BACKUP}"
    if [[ ${FAILOVER} -eq 1 ]]; then
      note "keepalived is stopped here, so DNS_VIP stays with the standby, whatever restore.sh says of it"
    fi
    # It exits 3 where a service is not up, which setup's stack step tries again.
    as_root ./scripts/restore.sh --from "${BACKUP}" --yes || (( $? == 3 ))
    say "The rest of the install, the host steps restore.sh lists among them"
    setting_up
    ./scripts/setup.sh --reload
  else
    setting_up
    ./scripts/setup.sh
  fi

  as_root rm -f "${STATE}"
  trap - EXIT HUP INT TERM
  echo
  if [[ ${MODE} == restore ]]; then
    echo "Reinstalled, with ${BACKUP##*/} put back. Uptime Kuma's history and the log archive start again."
  else
    cat <<'DONE'
Reinstalled from nothing. Besides setup.sh's list above:

  - AdGuard's wizard was completed with the account .env names, its
    settings and look set, and its default blocklists added again, so the
    standby sync goes on as it was
  - every WireGuard device imports a new configuration: wg-easy has new keys
  - Authentik has akadmin alone: make invite brings each person back
DONE
    if [[ ${FAILOVER} -eq 1 ]]; then
      cat <<'STANDBY'
  - the standby answers the LAN until this Pi's AdGuard answers with its
    rewrite, and the standby sync then mirrors this AdGuard's settings to it
STANDBY
    fi
    if [[ -n "${BACKUP}" ]]; then
      cat <<BACK

The gateway as it was is in ${BACKUP},
until fifteen newer backups prune it. To go back to it:

  make restore FROM=${BACKUP} && make reload
BACK
    fi
  fi
}

case "${ACTION}" in
  stop)
    preconditions
    do_stop
    cat <<'DONE'

Stopped, and nothing of it starts at boot: no container, timer, bouncer or
keepalived. Uptime Kuma stops with the rest, so nothing on the Pi says so.
HEARTBEAT_URL's service, off it, does once its grace period passes. The VMs'
routes and sign-ins are down with Traefik and Authentik. make start brings
all of it back.
DONE
    ;;
  start)
    ./scripts/setup.sh --reload
    if [[ ${FAILOVER} -eq 1 ]]; then
      say "Taking DNS back"
      as_root ./scripts/failover-ctl.sh reclaim
    fi
    ;;
  purge) do_purge ;;
  reinstall) do_reinstall ;;
esac
