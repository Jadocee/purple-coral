#!/usr/bin/env bash
# The rent book's daily run (docs/06-household.md, section 13), which
# personal-rent.timer starts each morning while HOUSEHOLD_RENT is true
# (scripts/schedule.sh). Root:
#
#   ./scripts/rent.sh    the job's rent command, through household.sh, then
#                        each of today's notices sent once, to
#                        HOUSEHOLD_ALERT_URL, or ALERT_URL while it is empty
#
# The job keeps the schedule Rent due and the dashboard page Rent in the
# budget rent is paid from, and leaves today's notices in
# CONFIG_ROOT/household/rent.json. scripts/notices.py sends each once, with or
# without amounts as HOUSEHOLD_RENT_ALERT_AMOUNTS says, and keeps what it sent
# in /var/lib/personal-rent/sent.json. What this prints is counts alone, as
# the timer's journal keeps every line. The exit status is the job's, or 1
# when a notice was not delivered.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

(( $# == 0 )) || { echo "usage: $0" >&2; exit 2; }
require_root
load_env "${ROOT}/.env"

ran=0
"${ROOT}/scripts/household.sh" rent || ran=$?

NOTICE_URL="${HOUSEHOLD_ALERT_URL:-${ALERT_URL:-}}"
if [[ -z "${NOTICE_URL}" ]]; then
  printf '%-5s %s\n' note "HOUSEHOLD_ALERT_URL and ALERT_URL are empty, so no rent notice is sent: the schedule and the page in Actual say where rent stands"
  exit "${ran}"
fi
export NOTICE_URL

sent=0
python3 -I -B "${ROOT}/scripts/notices.py" "${ROOT}/../tools" "${CONFIG_ROOT}" rent /var/lib/personal-rent || sent=$?
(( ran )) && exit "${ran}"
exit "${sent}"
