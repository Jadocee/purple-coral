#!/usr/bin/env bash
# An optional service of the personal VM, on this side: its monitor, which
# Uptime Kuma keeps only while PERSONAL_PROFILES names its profile. Its route,
# and any OpenID client or forward-auth provider it has, are there from the
# install, or from the make reload that follows the pull which brought it, as
# every other one is.
#
#   personal-profile.sh PROFILE        add PROFILE to PERSONAL_PROFILES, then
#                                      make reload
#   personal-profile.sh PROFILE --off  take it out, then make reload. Its
#                                      client or provider stays, so the VM's
#                                      service signs in as before when it is
#                                      turned on again
#
# PROFILE is circle (Nametag, make nametag), nutrition (openNutrition, make
# nutrition) or places (Dawarich, make places). No secret passes through here.
# Run as the user who owns the checkout, as setup.sh is.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() { echo "Usage: $0 circle|nutrition|places [--off]" >&2; exit 1; }
PROFILE="${1:-}"
# The client's secret, where the service has one: without it in .env no make
# reload has run since the pull that brought the service.
case "${PROFILE}" in
  circle) client=NAMETAG_OIDC_CLIENT_SECRET ;;
  nutrition) client="" ;;
  places) client=DAWARICH_OIDC_CLIENT_SECRET ;;
  *) usage ;;
esac
OFF=0
case "${2:-}" in
  "") ;;
  --off) OFF=1 ;;
  *) usage ;;
esac

[[ -f .env ]] || { echo "No .env here: ./scripts/setup.sh --only env makes it, with the secret." >&2; exit 1; }

# Read without load_env, so nothing else in .env reaches the tools below.
current() { sed -n "s/^$1=//p" .env | tail -n 1; }
# PERSONAL_PROFILES with PROFILE added (+) or taken out (-), in its order.
profiles() {
  python3 -I - "$1" "${PROFILE}" "$(current PERSONAL_PROFILES)" <<'PROFILES'
import sys
op, name, listed = sys.argv[1:4]
have = [p.strip() for p in listed.split(",") if p.strip() and p.strip() != name]
print(",".join(have + ([name] if op == "+" else [])))
PROFILES
}

changed=0
if [[ ${OFF} -eq 1 ]]; then
  if [[ ",$(current PERSONAL_PROFILES)," == *",${PROFILE},"* ]]; then
    env_put .env PERSONAL_PROFILES "$(profiles -)"
    echo "Took ${PROFILE} out of PERSONAL_PROFILES. Its sign-in in Authentik stays."
    changed=1
  else
    echo "PERSONAL_PROFILES does not name ${PROFILE} already."
  fi
else
  if [[ ",$(current PERSONAL_PROFILES)," != *",${PROFILE},"* ]]; then
    env_put .env PERSONAL_PROFILES "$(profiles +)"
    echo "Added ${PROFILE} to PERSONAL_PROFILES."
    changed=1
  elif [[ -n "${client}" && -z "$(current "${client}")" ]]; then
    echo "PERSONAL_PROFILES names ${PROFILE} already, and .env has no ${client} yet."
    changed=1
  else
    echo "PERSONAL_PROFILES names ${PROFILE} already."
  fi
fi

if [[ ${changed} -eq 1 ]]; then
  echo "Applying it: make reload."
  ./scripts/setup.sh --reload
fi
[[ ${OFF} -eq 1 ]] && exit 0
case "${PROFILE}" in
  circle)
    cat <<'NEXT'

On the personal VM, make circle turns Nametag on there. Its .env derives
NAMETAG_SSO_CLIENT_SECRET from its SSO_SEED, the same value as this .env's
PERSONAL_SSO_SEED, so nothing is copied unless that seed is not there yet.

Each partner's first sign-in needs email_verified: true on their account in
Authentik, under Directory, Users (personal/docs/02-install.md, section 8).
NEXT
    ;;
  nutrition)
    cat <<'NEXT'

On the personal VM, make nutrition turns openNutrition on there and loads its
food data. Nothing is copied: it has accounts of its own behind forward auth.

The first account made at nutrition.<DOMAIN> is its admin, so make yours
first, then invite your partner from its settings (personal/docs/02-install.md,
section 9).
NEXT
    ;;
  places)
    cat <<'NEXT'

On the personal VM, make places turns Dawarich on there. Its .env derives
DAWARICH_SSO_CLIENT_SECRET from its SSO_SEED, the same value as this .env's
PERSONAL_SSO_SEED, so nothing is copied unless that seed is not there yet.

Each partner signs in at places.<DOMAIN>, which makes their account. The key
their phone reports with is under Account, API access. On the VM, make places
ADMIN=<address> makes one of you its administrator (personal/docs/
02-install.md, section 10).

Homarr shows its tile once the media VM has heard of it. After a git pull
there, pipe this Pi's make vm-env VM=media into its make env-import, then run
make reload there (media/docs/02-install.md, section 3).
NEXT
    ;;
esac
