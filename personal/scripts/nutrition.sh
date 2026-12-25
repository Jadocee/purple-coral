#!/usr/bin/env bash
# openNutrition, under the profile nutrition (docs/02-install.md, section 9).
# It asks for nothing: setup.sh generates its database's password once the
# profile is on, and its accounts are its own, behind the gateway's forward
# auth. Nothing of it is generated, pulled or started while it is off.
#
#   scripts/nutrition.sh           turn it on: add the profile nutrition,
#                                  then make reload, which loads the bundled
#                                  food data once its database is up
#   scripts/nutrition.sh --off     turn it off: its containers stop and go,
#                                  and its database and values in .env stay
#   scripts/nutrition.sh --status  say whether it is on, and whether its
#                                  database holds the bundled food data
#   scripts/nutrition.sh --seed    as root, from setup.sh's stack step: load
#                                  the bundled food data, USDA's Foundation
#                                  Foods and a set of NIH supplement labels,
#                                  while its database holds no finished load
#                                  of them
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
  --seed) mode=seed ;;
  *) echo "usage: scripts/nutrition.sh [--off | --status | --seed]" >&2; exit 2 ;;
esac
load_env .env

# The finished loads of USDA's data in its database, as a number, or empty
# when the database cannot be asked. Postgres trusts its own socket, so no
# password reaches a command line.
seeded() {
  pm exec personal-opennutrition-db psql -X -q -t -A -U opennutrition -d opennutrition \
    -c "SELECT count(*) FROM import_runs WHERE source = 'usda' AND status = 'done'" 2>/dev/null | tr -d '[:space:]'
}

if [[ "${mode}" == seed ]]; then
  require_root
  if ! profile_on nutrition; then
    echo "openNutrition is off (COMPOSE_PROFILES lacks nutrition), so there is nothing to load."
    exit 0
  fi
  [[ "$(pm container inspect -f '{{.State.Health.Status}}' personal-opennutrition 2>/dev/null)" == healthy ]] ||
    { echo "personal-opennutrition is not healthy, so its tables may not exist yet: make up, then this again." >&2; exit 1; }
  have="$(seeded)"
  [[ "${have}" =~ ^[0-9]+$ ]] ||
    { echo "openNutrition's database could not be asked whether its food data is loaded: ../tools/stack.sh . logs opennutrition-db" >&2; exit 1; }
  if (( have > 0 )); then
    echo "openNutrition's database holds the bundled food data already."
    exit 0
  fi
  echo "Loading openNutrition's bundled food data, USDA's Foundation Foods and NIH supplement labels."
  stack_run opennutrition-seed
  have="$(seeded)"
  [[ "${have}" =~ ^[1-9][0-9]*$ ]] ||
    { echo "The load ended without a finished run of USDA's data in import_runs: ../tools/stack.sh . logs opennutrition" >&2; exit 1; }
  echo "Loaded."
  exit 0
fi

if [[ "${mode}" == status ]]; then
  if profile_on nutrition; then echo "openNutrition is on (COMPOSE_PROFILES holds nutrition)."; else echo "openNutrition is off."; fi
  if [[ "$(id -u)" == 0 ]]; then
    have="$(seeded)"
    case "${have}" in
      ""|*[!0-9]*) echo "Its database could not be asked whether the bundled food data is loaded." ;;
      0) echo "Its database lacks the bundled food data: make reload loads it." ;;
      *) echo "Its database holds the bundled food data." ;;
    esac
  fi
  exit 0
fi

if [[ "${mode}" == off ]]; then
  if ! profile_on nutrition; then
    echo "openNutrition is off already."
    exit 0
  fi
  env_put .env COMPOSE_PROFILES "$(profiles_with -nutrition)"
  echo "Turned the profile nutrition off in .env. Its database in ${CONFIG_ROOT}/opennutrition-db and its"
  echo "values in .env stay, so make nutrition turns it on again as it was. Removing its containers now."
  setup_reload
  echo
  echo "Then on the Pi: make nutrition OFF=1, so Uptime Kuma stops watching it."
  exit "${reloaded}"
fi

if ! profile_on nutrition; then
  env_put .env COMPOSE_PROFILES "$(profiles_with +nutrition)"
  echo "Added the profile nutrition to COMPOSE_PROFILES in .env."
fi
echo "Installing: its database's password is generated, its trees made, its containers started and its"
echo "food data loaded."
setup_reload
echo
echo "Then on the Pi, if not done already: make nutrition, so Uptime Kuma watches it. The first of you to"
echo "make an account at https://nutrition.${DOMAIN} is its admin, and invites the other from Settings,"
echo "Account, Invites (docs/02-install.md, section 9)."
exit "${reloaded}"
