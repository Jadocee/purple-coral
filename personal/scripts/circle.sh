#!/usr/bin/env bash
# Nametag, under the profile circle (docs/02-install.md, section 8). It asks
# for nothing of its own: setup.sh generates its secrets once the profile is
# on, and derives its sign-in secret from SSO_SEED, as the gateway derives
# its client's from the same seed (../tools/sso-secret.py). Nothing of it is
# generated, pulled or started while it is off.
#
#   scripts/circle.sh           turn it on: add the profile circle, then make
#                               reload, which asks for SSO_SEED on a
#                               terminal if .env lacks both it and the secret
#   scripts/circle.sh --off     turn it off: its containers stop and go, and
#                               its database, photos and values in .env stay
#   scripts/circle.sh --status  say whether it is on, and whether .env holds
#                               its sign-in secret or the seed it comes from
#   scripts/circle.sh --run     as root, from personal-circle.timer: make its
#                               two daily calls inside its container, the
#                               reminders, then the purge of what has been in
#                               its trash for 30 days
#
# The calls present CRON_SECRET from the container's own environment, so it
# reaches no command line and no other process.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=on
case "${1:-}" in
  "") ;;
  --off) mode=off ;;
  --status) mode=status ;;
  --run) mode=run ;;
  *) echo "usage: scripts/circle.sh [--off | --status | --run]" >&2; exit 2 ;;
esac
load_env .env

# The form the gateway gives its client secrets and the seed they come from.
secret_ok() { [[ "$1" =~ ^[A-Za-z0-9._~-]{32,}$ ]]; }

if [[ "${mode}" == run ]]; then
  require_root
  if ! profile_on circle; then
    echo "Nametag is off (COMPOSE_PROFILES lacks circle), so there is nothing to call."
    exit 0
  fi
  failed=0
  for job in send-reminders purge-deleted; do
    # Node's fetch, inside the container, to the server on its own loopback.
    # Its answer is one line: the status, then the body. Every count in it is
    # a number, and nothing in it names anyone.
    answer="$(pm exec personal-nametag node -e '
fetch("http://127.0.0.1:3000/api/cron/" + process.argv[1], {
  headers: { authorization: "Bearer " + (process.env.CRON_SECRET || "") },
  signal: AbortSignal.timeout(600000),
}).then(async (r) => {
  process.stdout.write(r.status + " " + (await r.text()).replace(/\s+/g, " ").slice(0, 4000) + "\n");
}, (e) => process.stdout.write("0 " + e.message + "\n"));' "${job}" 2>/dev/null)" ||
      answer="0 personal-nametag could not be asked: is it running? ../tools/stack.sh . ps"
    verdict="$(python3 -I - "${job}" "${answer}" "${NAMETAG_MAIL_HOST:-}" <<'VERDICT'
import json, sys
job, answer, mail = sys.argv[1], sys.argv[2], sys.argv[3]
status, _, body = answer.partition(" ")
try:
    data = json.loads(body)
except ValueError:
    data = None
if status != "200" or not isinstance(data, dict) or data.get("success") is not True:
    print("FAIL %s answered %s: %s" % (job, status if status != "0" else "nothing", body[:300]))
elif job == "send-reminders":
    sent, skipped, errors = (int(data.get(k) or 0) for k in ("sent", "skipped", "errors"))
    line = "%s: %d sent, %d failed, %d waiting" % (job, sent, errors, skipped)
    if errors:
        print("FAIL %s. Its log says why: ../tools/stack.sh . logs nametag" % line)
    elif skipped and not mail:
        print("OK   %s, as NAMETAG_MAIL_HOST is empty: each goes at the first run after it is set" % line)
    else:
        print("OK   " + line)
else:
    purged = data.get("purged") or {}
    print("OK   %s: %d record(s) past %s days in the trash removed" % (
        job, sum(v for v in purged.values() if isinstance(v, int)), data.get("retentionDays", 30)))
VERDICT
)"
    echo "${verdict}"
    [[ "${verdict}" == OK* ]] || failed=1
  done
  exit "${failed}"
fi

if [[ "${mode}" == status ]]; then
  if profile_on circle; then echo "Nametag is on (COMPOSE_PROFILES holds circle)."; else echo "Nametag is off."; fi
  if secret_ok "${NAMETAG_SSO_CLIENT_SECRET:-}"; then
    echo ".env holds its sign-in secret, NAMETAG_SSO_CLIENT_SECRET."
  elif secret_ok "${SSO_SEED:-}"; then
    echo ".env holds SSO_SEED, from which make reload derives its sign-in secret."
  else
    echo ".env lacks SSO_SEED, the gateway's PERSONAL_SSO_SEED: make reload asks for it on a terminal."
  fi
  exit 0
fi

if [[ "${mode}" == off ]]; then
  if ! profile_on circle; then
    echo "Nametag is off already."
    exit 0
  fi
  env_put .env COMPOSE_PROFILES "$(profiles_with -circle)"
  echo "Turned the profile circle off in .env. Its database in ${CONFIG_ROOT}/nametag-db, its photos and its"
  echo "values in .env stay, so make circle turns it on again as it was. Removing its containers now."
  setup_reload
  echo
  echo "Then on the Pi: make nametag OFF=1, so Uptime Kuma stops watching it."
  exit "${reloaded}"
fi

if [[ "${NAMETAG_SSO_CLIENT_ID:-}" != nametag ]]; then
  env_put .env NAMETAG_SSO_CLIENT_ID nametag
fi
if ! secret_ok "${NAMETAG_SSO_CLIENT_SECRET:-}" && ! secret_ok "${SSO_SEED:-}" && [[ ! -t 0 ]]; then
  echo "No terminal to ask on, and .env holds neither NAMETAG_SSO_CLIENT_SECRET nor SSO_SEED, from which" >&2
  echo "make reload derives it: bring the gateway's PERSONAL_SSO_SEED by make env-import, then this again." >&2
  exit 1
fi

if ! profile_on circle; then
  env_put .env COMPOSE_PROFILES "$(profiles_with +circle)"
  echo "Added the profile circle to COMPOSE_PROFILES in .env."
fi
echo "Installing: its secrets are generated or derived, its trees made, its containers started and its"
echo "timer installed."
setup_reload
echo
echo "Then on the Pi, if not done already: make nametag, so Uptime Kuma watches it. Each of you then"
echo "signs in at https://circle.${DOMAIN} (docs/02-install.md, section 8)."
exit "${reloaded}"
