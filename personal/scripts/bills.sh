#!/usr/bin/env bash
# The bills' daily run (docs/06-household.md, section 14), which
# personal-bills.timer starts each morning while HOUSEHOLD_BILLS is true
# (scripts/schedule.sh). Root:
#
#   ./scripts/bills.sh   the job's bills command, through household.sh, then
#                        each of today's notices sent once, to
#                        HOUSEHOLD_ALERT_URL, or ALERT_URL while it is empty
#   ./scripts/bills.sh --address
#                        the calendar's address, to add on each phone, and
#                        nothing else
#
# The job reads every bill scheduled in the budgets HOUSEHOLD_BILLS_BUDGETS
# names, changes nothing in Actual, and leaves today's notices in
# CONFIG_ROOT/household/bills.json and the calendar the bills service serves
# in CONFIG_ROOT/household/calendar/bills.ics. scripts/notices.py sends each
# notice once, with or without amounts as HOUSEHOLD_BILLS_ALERT_AMOUNTS says,
# and keeps what it sent in /var/lib/personal-bills/sent.json. What this
# prints is counts alone, as the timer's journal keeps every line. The exit
# status is the job's, or 1 when a notice was not delivered.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

[[ $# -eq 0 || ( $# -eq 1 && "$1" == --address ) ]] || { echo "usage: $0 [--address]" >&2; exit 2; }
require_root
load_env "${ROOT}/.env"

# The address is the credential, as a calendar shared by address is, so it is
# printed only when asked, never by the timer.
if (( $# )); then
  if ! profile_on bills || [[ -z "${HOUSEHOLD_BILLS_CALENDAR_TOKEN:-}" ]]; then
    echo "The bills' calendar is served while the profile bills is on, with HOUSEHOLD_BILLS_CALENDAR_TOKEN set:" >&2
    echo "add bills to COMPOSE_PROFILES, then make reload, which generates the token (docs/06-household.md, section 14)." >&2
    exit 1
  fi
  echo "https://bills.${DOMAIN}/${HOUSEHOLD_BILLS_CALENDAR_TOKEN}/bills.ics"
  echo "Subscribe to it on each phone, at home or on the VPN: on an iPhone, Settings, Calendar, Calendar Accounts,"
  echo "Add Account, Other, Add Subscribed Calendar. On Android, in ICSx5. Whoever holds it reads every bill."
  exit 0
fi

ran=0
"${ROOT}/scripts/household.sh" bills || ran=$?

NOTICE_URL="${HOUSEHOLD_ALERT_URL:-${ALERT_URL:-}}"
if [[ -z "${NOTICE_URL}" ]]; then
  printf '%-5s %s\n' note "HOUSEHOLD_ALERT_URL and ALERT_URL are empty, so no bill notice is sent: the calendar and make bills say what is due"
  exit "${ran}"
fi
export NOTICE_URL

sent=0
python3 -I -B "${ROOT}/scripts/notices.py" "${ROOT}/../tools" "${CONFIG_ROOT}" bills /var/lib/personal-bills || sent=$?
(( ran )) && exit "${ran}"
exit "${sent}"
