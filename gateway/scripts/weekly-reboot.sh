#!/usr/bin/env bash
# Reboots the Pi once a week, at WEEKLY_REBOOT, which gateway-reboot.timer
# keeps (scripts/schedule.sh). The router reboots itself at 04:00 on Sundays,
# so the Pi's comes after it, once the internet is back (docs/05-router.md
# §10).
#
#   sudo ./scripts/weekly-reboot.sh             reboot, once nothing holds it
#   sudo ./scripts/weekly-reboot.sh --dry-run   say what holds it, and change nothing
#
# A Pi up for less than a day has had its reboot, and is left alone.
# Otherwise the reboot waits, for 30 minutes at most, while any of these holds:
#   - someone is logged in on a terminal, or connected over SSH
#   - apt, dpkg or unattended-upgrades runs
#   - another gateway-* job runs, a backup, restore, drill or push holds its
#     lock under /run/gateway, or a restore has not finished
#   - systemd would refuse, for an inhibitor (systemd-inhibit --what=shutdown)
#   - Cloudflare's trace, which the DDNS updater reads too, does not answer:
#     the router's own reboot, or an outage. A Pi that booted without the
#     internet would start CrowdSec without it, which has not been seen on a
#     Pi (docs/gaps.md, 54).
# Still held at 30 minutes, it leaves the reboot to next week. Either way the
# outcome goes in /var/lib/gateway-reboot/last, which make smoke reads.
#
# Then it hands DNS_VIP to the standby, as make handover does, and reboots.
# keepalived resets the handover at its start, so the Pi takes DNS_VIP back
# once it is healthy. A handover the standby refuses leaves the LAN's DNS to
# wait out the reboot, as with failover off. Uptime Kuma holds the gateway's
# monitors in maintenance from WEEKLY_REBOOT for an hour, the wait and the
# stack's start (config/templates/uptime-kuma/reboot.yaml.tmpl).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() { sed -n '2,8p' "$0" | sed 's/^# \?//'; }
dry=0
case "${1:-}" in
  "") ;;
  --dry-run) dry=1 ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
require_root
load_env "${ROOT}/.env"

PROC=/proc
LOCKS=/run/gateway
STATE=/var/lib/gateway-reboot
RESTORE_LEFT=/var/lib/gateway-restore/unfinished
WAIT=30
MINUTE=60
MIN_UP=86400

mkdir -p "${LOCKS}"
exec 9>"${LOCKS}/reboot.lock"
flock -n 9 || { echo "Another weekly reboot is waiting already." >&2; exit 1; }

record() {  # record OUTCOME WHY
  (( dry )) && return 0
  mkdir -p "${STATE}"
  chmod 0700 "${STATE}"
  printf '%s %s %s\n' "$(date +%s)" "$1" "$2" >"${STATE}/last.new" && mv -f "${STATE}/last.new" "${STATE}/last"
}

# joined ITEM... as a sentence lists them: a, b and c.
joined() {
  local n=$#
  (( n > 1 )) || { printf '%s' "${1:-}"; return; }
  printf '%s, ' "${@:1:n-1}" | sed 's/, $//'
  printf ' and %s' "${!n}"
}

# are THING... is or are, as the list's length has it.
are() { local w=is; (( $# > 1 )) && w=are; printf '%s %s' "$(joined "$@")" "${w}"; }

lock_of() {
  case "$1" in
    backup.lock) echo "a backup or a restore" ;;
    drill.lock) echo "a restore drill" ;;
    push.lock) echo "the off-box push" ;;
    *) echo "${1%.lock}" ;;
  esac
}

up="$(cut -d' ' -f1 "${PROC}/uptime" 2>/dev/null)"
up="${up%%.*}"
[[ "${up}" =~ ^[0-9]+$ ]] || { echo "${PROC}/uptime could not be read, so how long the Pi has run is unknown." >&2; exit 1; }
if (( up < MIN_UP )); then
  echo "No reboot: the Pi has run $(( up / 3600 )) hours, under a day, so it has had this week's reboot."
  record skipped "no reboot, as the Pi had run $(( up / 3600 )) hours"
  exit 0
fi

held=()
holds() {
  held=()
  local users=() peers=() jobs=() lock why
  mapfile -t users < <(who 2>/dev/null | awk '{ print $1 }' | sort -u)
  (( ${#users[@]} )) && held+=("$(are "${users[@]}") logged in")
  # who lists no SSH session without a terminal: a copy, or a command run
  # from the admin machine.
  mapfile -t peers < <(ss -Htn state established '( sport = :22 )' 2>/dev/null | awk '
    { p = $4; sub(/:[0-9]+$/, "", p); gsub(/\[|\]/, "", p); sub(/%.*/, "", p); sub(/^::ffff:/, "", p) }
    !(p in seen) { seen[p]; print p }')
  (( ${#peers[@]} )) && held+=("$(are "${peers[@]}") connected over SSH")
  # unattended-upgrade-shutdown waits all day under the same truncated name,
  # so unattended-upgrade is matched by its path.
  if pgrep -x 'apt|apt-get|aptitude|dpkg' >/dev/null 2>&1 || pgrep -f '/unattended-upgrade( |$)' >/dev/null 2>&1; then
    held+=("a package manager runs (apt, dpkg or unattended-upgrades)")
  fi
  mapfile -t jobs < <(systemctl list-units --plain --no-legend --state=activating,deactivating 'gateway-*.service' 2>/dev/null |
                      awk '$1 != "gateway-reboot.service" { print $1 }')
  if (( ${#jobs[@]} > 1 )); then
    held+=("$(joined "${jobs[@]}") run")
  elif (( ${#jobs[@]} )); then
    held+=("${jobs[0]} runs")
  fi
  for lock in "${LOCKS}"/*.lock; do
    [[ -e "${lock}" && "${lock##*/}" != reboot.lock ]] || continue
    flock -n "${lock}" true 2>/dev/null || held+=("$(lock_of "${lock##*/}") holds ${lock}")
  done
  [[ -e "${RESTORE_LEFT}" ]] && held+=("a restore has not finished (${RESTORE_LEFT})")
  # Without a terminal, systemctl looks for systemd's inhibitors only when
  # asked, and --dry-run looks before it acts (systemctl-logind.c and
  # systemctl-start-special.c at v257). The logins it names are who's above,
  # and the advice after them is for a person at a terminal.
  if ! why="$(systemctl reboot --check-inhibitors=yes --dry-run 2>&1)"; then
    why="$(grep -Ev "^(Please retry|'systemd-inhibit' can be used|Alternatively|User .* is logged in)" <<<"${why}" |
           paste -sd ' ')"
    [[ -n "${why}" || ${#users[@]} -eq 0 ]] && held+=("systemd refuses to reboot${why:+ (${why%.})}")
  fi
  curl -4 -sS -o /dev/null --max-time 10 https://1.1.1.1/cdn-cgi/trace >/dev/null 2>&1 ||
    held+=("the internet does not answer (Cloudflare's trace)")
}

holds
if (( dry )); then
  if (( ${#held[@]} )); then
    printf 'Held now: %s.\n' "${held[@]}"
    echo "At WEEKLY_REBOOT it waits up to ${WAIT} minutes for these to clear."
  else
    echo "Nothing holds it now: it would hand DNS_VIP to the standby and reboot."
  fi
  exit 0
fi

deadline=$(( $(date +%s) + WAIT * MINUTE ))
said=""
while (( ${#held[@]} )); do
  now="$(joined "${held[@]}")"
  [[ "${now}" == "${said}" ]] || printf 'Held: %s.\n' "${held[@]}"
  said="${now}"
  (( $(date +%s) + MINUTE <= deadline )) || break
  sleep "${MINUTE}"
  holds
done
if (( ${#held[@]} )); then
  echo "Still held after ${WAIT} minutes, so the reboot waits for next week."
  record held "held ${WAIT} minutes, as ${said}"
  exit 0
fi

echo "Up $(( up / 86400 )) days, and nothing holds the reboot. Handing DNS_VIP to the standby first."
if ! "${ROOT}/scripts/failover-ctl.sh" handover; then
  echo "The standby did not take DNS_VIP, so the LAN's DNS waits for this Pi through the reboot."
fi
record rebooted "rebooted, after $(( up / 86400 )) days up"
# Inhibitors and logins were looked for above, seconds ago. A refusal now is
# an inhibitor taken since, or logind failing, and OnFailure= reports either.
if ! systemctl reboot; then
  echo "systemd refused the reboot, so this Pi takes DNS_VIP back." >&2
  "${ROOT}/scripts/failover-ctl.sh" reclaim ||
    echo "The reclaim failed too: make reclaim gives DNS_VIP back to this Pi." >&2
  record held "systemd refused the reboot"
  exit 1
fi
echo "Rebooting."
