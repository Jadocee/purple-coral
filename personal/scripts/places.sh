#!/usr/bin/env bash
# Dawarich, under the profile places (docs/02-install.md, section 10). It asks
# for nothing of its own: setup.sh generates its secrets once the profile is
# on, and derives its sign-in secret from SSO_SEED, as the gateway derives
# its client's from the same seed (../tools/sso-secret.py). Nothing of it is
# generated, pulled or started while it is off.
#
#   scripts/places.sh                  turn it on: add the profile places, then
#                                      make reload, which asks for SSO_SEED on
#                                      a terminal if .env lacks both it and the
#                                      secret
#   scripts/places.sh --admin ADDRESS  the account that signed in with ADDRESS
#                                      as its one administrator, now and at
#                                      each make reload. none: nobody
#   scripts/places.sh --off            turn it off: its containers stop and go,
#                                      and its database, files and values in
#                                      .env stay
#   scripts/places.sh --status         say whether it is on, whether .env holds
#                                      its sign-in secret or the seed it comes
#                                      from, and whether it names an
#                                      administrator
#   scripts/places.sh --settle         as root, from setup.sh's stack step: the
#                                      two things only its database can be told.
#                                      Its administrator is the account
#                                      DAWARICH_ADMIN_EMAIL names and no other,
#                                      since no claim or group of Authentik's
#                                      makes one. PostGIS's functions in the
#                                      database are the image's, as a newer
#                                      image brings a newer library and leaves
#                                      the functions as they were
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=on address=""
case "${1:-}" in
  "") ;;
  --off) mode=off ;;
  --status) mode=status ;;
  --settle) mode=settle ;;
  --admin) mode=admin address="${2:-}" ;;
  *) echo "usage: scripts/places.sh [--off | --status | --settle | --admin ADDRESS|none]" >&2; exit 2 ;;
esac
load_env .env

# The form the gateway gives its client secrets and the seed they come from.
secret_ok() { [[ "$1" =~ ^[A-Za-z0-9._~-]{32,}$ ]]; }

if [[ "${mode}" == settle ]]; then
  require_root
  if ! profile_on places; then
    echo "Dawarich is off (COMPOSE_PROFILES lacks places), so there is nothing to settle."
    exit 0
  fi
  [[ "$(pm container inspect -f '{{.State.Health.Status}}' personal-dawarich 2>/dev/null)" == healthy ]] ||
    { echo "personal-dawarich is not healthy, so its tables may not exist yet: make up, then this again." >&2; exit 1; }
  # Over Postgres's own socket, which trusts it, so no password reaches a
  # command line. The administrator changes only where somebody has signed in
  # with the address, and an account that is not from Authentik never counts.
  answer="$(pm exec -i personal-dawarich-db psql -X -q -t -A -v ON_ERROR_STOP=1 \
    -v "addr=${DAWARICH_ADMIN_EMAIL:-}" -U dawarich -d dawarich <<'SQL'
BEGIN;
SELECT 'postgis ' || extversion || ' ' || default_version
FROM pg_extension JOIN pg_available_extensions ON name = extname
WHERE extname = 'postgis';
SELECT count(*) > 0 AS behind
FROM pg_extension JOIN pg_available_extensions ON name = extname
WHERE extname LIKE 'postgis%' AND extversion <> default_version \gset
\if :behind
SELECT postgis_extensions_upgrade() IS NULL \g /dev/null
\endif
WITH named AS (
  SELECT id FROM users
  WHERE provider = 'openid_connect' AND deleted_at IS NULL AND lower(email) = lower(:'addr')
), dropped AS (
  UPDATE users SET admin = false, updated_at = now()
  WHERE admin AND id NOT IN (SELECT id FROM named)
    AND (:'addr' = '' OR EXISTS (SELECT 1 FROM named))
  RETURNING 1
), made AS (
  UPDATE users SET admin = true, updated_at = now()
  WHERE admin IS NOT TRUE AND id IN (SELECT id FROM named)
  RETURNING 1
)
SELECT 'admin ' || (SELECT count(*) FROM named) || ' ' || (SELECT count(*) FROM made)
  || ' ' || (SELECT count(*) FROM dropped);
COMMIT;
SQL
)" || { echo "Dawarich's database refused the change above, and none of it was made." >&2; exit 1; }
  read -r _ held offered <<<"$(grep '^postgis ' <<<"${answer}")"
  read -r _ named made dropped <<<"$(grep '^admin ' <<<"${answer}")"
  [[ -n "${held:-}" && "${named:-}" =~ ^[0-9]+$ && "${made:-}" =~ ^[0-9]+$ && "${dropped:-}" =~ ^[0-9]+$ ]] ||
    { echo "Dawarich's database answered '${answer}'." >&2; exit 1; }
  [[ "${held}" == "${offered}" ]] ||
    echo "Dawarich: its database's PostGIS functions moved from ${held} to ${offered}, the image's."
  if [[ -z "${DAWARICH_ADMIN_EMAIL:-}" ]]; then
    echo "Dawarich: no administrator, as DAWARICH_ADMIN_EMAIL is empty. make places ADMIN=<address> names one."
  elif (( named == 0 )); then
    echo "Dawarich: nobody has signed in with the address DAWARICH_ADMIN_EMAIL holds, so no account was changed."
    echo "After that person's first sign-in at https://places.${DOMAIN}, make reload makes them its administrator."
  elif (( made > 0 )); then
    echo "Dawarich: the account DAWARICH_ADMIN_EMAIL names is now its one administrator."
  fi
  (( dropped == 0 )) || echo "Dawarich: ${dropped} other account(s) are no longer administrators."
  exit 0
fi

if [[ "${mode}" == status ]]; then
  if profile_on places; then echo "Dawarich is on (COMPOSE_PROFILES holds places)."; else echo "Dawarich is off."; fi
  if secret_ok "${DAWARICH_SSO_CLIENT_SECRET:-}"; then
    echo ".env holds its sign-in secret, DAWARICH_SSO_CLIENT_SECRET."
  elif secret_ok "${SSO_SEED:-}"; then
    echo ".env holds SSO_SEED, from which make reload derives its sign-in secret."
  else
    echo ".env lacks SSO_SEED, the gateway's PERSONAL_SSO_SEED: make reload asks for it on a terminal."
  fi
  if [[ -n "${DAWARICH_ADMIN_EMAIL:-}" ]]; then
    echo "DAWARICH_ADMIN_EMAIL names its administrator."
  else
    echo "It has no administrator: make places ADMIN=<address> names one."
  fi
  exit 0
fi

if [[ "${mode}" == admin ]]; then
  profile_on places || { echo "Dawarich is off: make places turns it on, and its administrator signs in first." >&2; exit 1; }
  if [[ "${address}" == none ]]; then
    address=""
  elif [[ ! "${address}" =~ ^[^[:space:]@\'\"]+@[^[:space:]@\'\"]+$ ]]; then
    echo "Not an address: '${address}'. It is the one that person has in Authentik, or none." >&2
    exit 2
  fi
  if [[ "${DAWARICH_ADMIN_EMAIL:-}" != "${address}" ]]; then
    env_put .env DAWARICH_ADMIN_EMAIL "${address}"
    echo "Set DAWARICH_ADMIN_EMAIL in .env."
  fi
  exec sudo ./scripts/places.sh --settle
fi

if [[ "${mode}" == off ]]; then
  if ! profile_on places; then
    echo "Dawarich is off already."
    exit 0
  fi
  env_put .env COMPOSE_PROFILES "$(profiles_with -places)"
  echo "Turned the profile places off in .env. Its database in ${CONFIG_ROOT}/dawarich-db, its files and its"
  echo "values in .env stay, so make places turns it on again as it was. Removing its containers now."
  ./scripts/setup.sh --reload
  echo
  echo "Then on the Pi: make places OFF=1, so Uptime Kuma stops watching it."
  exit 0
fi

if [[ "${DAWARICH_SSO_CLIENT_ID:-}" != dawarich ]]; then
  env_put .env DAWARICH_SSO_CLIENT_ID dawarich
fi
if ! secret_ok "${DAWARICH_SSO_CLIENT_SECRET:-}" && ! secret_ok "${SSO_SEED:-}" && [[ ! -t 0 ]]; then
  echo "No terminal to ask on, and .env holds neither DAWARICH_SSO_CLIENT_SECRET nor SSO_SEED, from which" >&2
  echo "make reload derives it: bring the gateway's PERSONAL_SSO_SEED by make env-import, then this again." >&2
  exit 1
fi

if ! profile_on places; then
  env_put .env COMPOSE_PROFILES "$(profiles_with +places)"
  echo "Added the profile places to COMPOSE_PROFILES in .env."
fi
echo "Installing: its secrets are generated or derived, its trees made and its containers started. Its first"
echo "start makes its database's tables, which takes a minute or two."
./scripts/setup.sh --reload
echo
echo "Then on the Pi, if not done already: make places, for its sign-in, its routes and Uptime Kuma's watch."
echo "Each of you then signs in at https://places.${DOMAIN} and sets up a phone from Account,"
echo "API access (docs/02-install.md, section 10)."
