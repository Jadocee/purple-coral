#!/usr/bin/env bash
# Reports a failed unit to ALERT_URL. Called by personal-alert@.service, which
# is every scheduled unit's OnFailure= handler: a notifier that ran inside
# the stack would be down in exactly the failures worth hearing about.
#
# The message names the unit, its result and the age of the newest backup,
# and never carries log output: the logs hold session tokens, addresses and
# the household's payees, and a notification service is a weaker place to
# keep them than this VM. A unit that never started is named so, with how its
# start job ended and the state of each unit it needed that is not active.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

unit="${1:?usage: alert.sh UNIT}"
[[ -n "${ALERT_URL:-}" ]] || exit 0

# The household mirror runs every fifteen minutes. One failure is most often
# the server being recreated under it by make update. Two in a row is the
# mirror stopped, and a mirror that stays stopped: the two IOU accounts
# disagreeing until someone looks: would otherwise report nearly a hundred
# times a day. So its first failure is held, the second reported, and then a
# reminder hourly. Its unit's ExecStartPost= clears both files on a success
# (schedule.sh), as the gateway's alert.sh does for its standby sync. The
# resources check, every five minutes, is held the same way: a scan or an
# import can cross a threshold for a moment. So is the off-box push, as
# the gateway's alert.sh holds its own: bounded by the home's upstream,
# one failed night is most often a blip, two in a row a copy off the VM
# that stopped, and the next night's push sends what one left
# (backup-push.sh). So is Ghostfolio's converge, every five minutes, which
# fails while make update recreates its database (wealth.sh). Every other
# unit runs daily or weekly and reports every failure.
if [[ "${unit}" == personal-household.service || "${unit}" == personal-health.service ||
      "${unit}" == personal-backup-push.service || "${unit}" == personal-wealth.service ]]; then
  held=/var/lib/personal-alert
  install -d -m 0700 "${held}" 2>/dev/null || true
  count="$(cat "${held}/${unit}.failures" 2>/dev/null || echo 0)"
  [[ "${count}" =~ ^[0-9]+$ ]] || count=0
  count=$(( count + 1 ))
  echo "${count}" > "${held}/${unit}.failures" 2>/dev/null || true
  (( count >= 2 )) || exit 0
  last="$(cat "${held}/${unit}.sent" 2>/dev/null || echo 0)"
  [[ "${last}" =~ ^[0-9]+$ ]] || last=0
  (( $(date +%s) - last >= 3600 )) || exit 0
fi

# A unit's state as systemctl status puts it: "failed (Result: exit-code)".
state_of() {
  local key value active="" sub="" result=""
  while IFS='=' read -r key value; do
    case "${key}" in
      ActiveState) active="${value}" ;;
      SubState) sub="${value}" ;;
      Result) result="${value}" ;;
    esac
  done < <(systemctl show -p ActiveState,SubState,Result -- "$1" 2>/dev/null)
  printf '%s' "${active:-unknown}"
  [[ -z "${sub}" || "${sub}" == "${active}" ]] || printf ' (%s)' "${sub}"
  [[ -z "${result}" || "${result}" == success ]] || printf ' (Result: %s)' "${result}"
}

result="$(systemctl show -p Result --value "${unit}" 2>/dev/null || echo unknown)"
what="ended with result '${result}'"
# A start job that ends 'dependency' or 'timeout' triggers OnFailure= without
# the unit changing state (systemd 257, job.c, job_finish_and_invalidate), and
# only a start resets Result (service.c, service_start): it is then the
# previous run's. The manager journals how each job ended, and one that ended
# after the unit last changed state is what failed. --sync writes out what
# journald has queued. _PID=1, as any local account can journal a JOB_RESULT=.
journalctl --sync 2>/dev/null
record="$(journalctl -b -q -n 1 -o export --output-fields=JOB_RESULT _PID=1 UNIT="${unit}" JOB_TYPE=start 2>/dev/null)"
job="$(sed -n 's/^JOB_RESULT=//p' <<<"${record}")"
ended="$(sed -n 's/^__MONOTONIC_TIMESTAMP=//p' <<<"${record}")"
changed="$(systemctl show -p StateChangeTimestampMonotonic --value "${unit}" 2>/dev/null)"
if [[ "${job}" == dependency || "${job}" == timeout ]] && (( ${ended:-0} > ${changed:-0} )); then
  case "$(systemctl show -p ActiveState --value "${unit}" 2>/dev/null)" in
    inactive|failed) what="did not start" ;;
    *) what="is still starting" ;;
  esac
  what+=": its start job ended '${job}'"
  [[ "${job}" == dependency ]] || what+=" after $(systemctl show -p JobTimeoutUSec --value "${unit}" 2>/dev/null)"
  # Each unit it pulls in that is not active: one it requires failed to start
  # (unit-dependency-atom.c), or its job waited on one that had not started.
  for dep in $(systemctl show -p Requires,Requisite,BindsTo,Wants --value "${unit}" 2>/dev/null | tr ' ' '\n' | sort -u); do
    state="$(state_of "${dep}")"
    [[ "${state}" == active* ]] || what+=". ${dep} is ${state}"
  done
fi
# What it crossed, from the list host-health.sh leaves: sizes, per cents and
# the names of mounts, containers and the system's own files, never of what
# the apps hold.
if [[ "${unit}" == personal-health.service && -s /run/selfhost-health/personal.breaches ]]; then
  what="crossed a threshold: $(paste -sd '|' /run/selfhost-health/personal.breaches | sed 's/|/. /g')"
fi
[[ -z "${count:-}" ]] || what+=", failing ${count} runs in a row"
newest="$(find "${BACKUP_DEST}" -maxdepth 1 -name 'personal-*.tar.gz' -printf '%T@\n' 2>/dev/null | sort -n | tail -n1)"
if [[ -n "${newest}" ]]; then
  age="$(( ($(date +%s) - ${newest%.*}) / 3600 ))h old"
else
  age="none found"
fi

# The URL goes in on stdin, not argv: an ntfy topic is the credential, and an
# argument is readable from /proc/<pid>/cmdline by every local account while
# curl runs. The gateway's alert.sh does the same.
code="$(printf 'url = "%s"\n' "${ALERT_URL}" |
  curl -K - -fsS -m 20 -o /dev/null -w '%{http_code}' \
    -H "Title: personal VM: ${unit} failed" \
    -H "Tags: warning" \
    -d "$(hostname): ${unit} ${what}. Newest backup: ${age}.")" || exit
# -f fails only 400 and above. A redirect, which curl does not follow here,
# delivered nothing.
[[ "${code}" == 2?? ]] || { echo "ALERT_URL answered ${code}: the alert was not delivered." >&2; exit 1; }
# Recorded only once delivered, so a send that failed is tried again at the
# next failure rather than an hour later.
[[ -z "${count:-}" ]] || date +%s > "${held}/${unit}.sent" 2>/dev/null || true
