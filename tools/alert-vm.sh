# shellcheck shell=bash
# Reports a failed unit of a VM to ALERT_URL: the body of its
# scripts/alert.sh, which every scheduled unit's OnFailure= handler runs with
# the unit's name in $1 (schedule-vm.sh). Sourced, never executed, once the
# caller has sourced its lib.sh. The caller sets
#   HELD        the units, without .service, whose first failure is held, the
#               second reported, and then a reminder hourly. Each clears its
#               count on a success (schedule-vm.sh, clears_alert)
# and may set VM_TITLE, the VM as the title names it, and write its own
# last_good UNIT, one sentence on when the VM last did its work, in place of
# the newest backup's age.
#
# The message names the unit, its result and that sentence, and never carries
# log output: a notification service is a weaker place to keep a log than the
# VM. A unit that never started is named so, with how its start job ended and
# the state of each unit it needed that is not active.
#
# Exit 0 when it was delivered, held or ALERT_URL is empty, 1 when it was not
# delivered.

declare -F last_good >/dev/null || last_good() {
  local newest
  newest="$(find "${BACKUP_DEST}" -maxdepth 1 -name "${STACK_ARCHIVE}" -printf '%T@\n' 2>/dev/null | sort -n | tail -n1)"
  if [[ -n "${newest}" ]]; then
    echo "Newest backup: $(( ($(date +%s) - ${newest%.*}) / 3600 ))h old."
  else
    echo "Newest backup: none found."
  fi
}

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

load_env "${ROOT}/.env"
unit="${1:?usage: alert.sh UNIT}"
[[ -n "${ALERT_URL:-}" ]] || exit 0

count=""
if [[ " ${HELD[*]} " == *" ${unit%.service} "* ]]; then
  held="/var/lib/${STACK_PROJECT}-alert"
  # In memory where /var/lib takes no write, as on a full or failing disk: the
  # count would stay at one, and the alert be held for good.
  { install -d -m 0700 "${held}" && echo >"${held}/.write"; } 2>/dev/null || held="/run/${STACK_PROJECT}-alert"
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
breaches="/run/selfhost-health/${STACK_PROJECT}.breaches"
if [[ "${unit}" == "${STACK_PROJECT}-health.service" && -s "${breaches}" ]]; then
  what="crossed a threshold: $(paste -sd '|' "${breaches}" | sed 's/|/. /g')"
fi
[[ -z "${count}" ]] || what+=", failing ${count} runs in a row"

send_alert "${VM_TITLE:-${STACK_PROJECT} VM}: ${unit} failed" "$(hostname): ${unit} ${what}. $(last_good "${unit}")" || exit 1
# Recorded only once delivered, so a send that failed is tried again at the
# next failure rather than an hour later.
[[ -z "${count}" ]] || date +%s > "${held}/${unit}.sent" 2>/dev/null || true
