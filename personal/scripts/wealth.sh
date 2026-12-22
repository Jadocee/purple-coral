#!/usr/bin/env bash
# What Ghostfolio's administrator would otherwise set by hand, and each new
# account's currency (docs/decisions.md, "Ghostfolio in CURRENCY, its
# accounts made through Authentik alone"):
#
#   sign-up        on: Ghostfolio makes a partner's account at their first
#                  sign-in through Authentik only while it is. The gateway
#                  refuses the anonymous sign-up and the routes that issue a
#                  security token, so that sign-in is the one way in. Unset,
#                  as on a fresh install, it is on. Switched off in the admin
#                  page, it is turned on again, which Ghostfolio reads within
#                  a minute, as it keeps its settings that long
#                  (PropertyService at 3.108.0).
#   currencies     CURRENCY among those whose exchange rates Ghostfolio
#                  gathers, its admin page's Currencies. Ghostfolio reads
#                  them at its start, so adding one restarts it.
#   base currency  each account's, where its settings name none: Ghostfolio
#                  makes every account in USD, with a first account of its
#                  own in USD (createUser in services/user/user.service.ts at
#                  3.108.0). That account moves to CURRENCY too while it is
#                  still the user's only one, empty, with no activity and no
#                  balance.
#
# Each is a row in Ghostfolio's database, changed in one transaction, only
# where it differs. Run by setup.sh's stack step, and every five minutes by
# personal-wealth.timer, so a partner's first sign-in is in CURRENCY within
# minutes of it.
#
#   sudo ./scripts/wealth.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"
: "${CURRENCY:?CURRENCY must be set in .env}"

user="" db=""
for row in "${PERSONAL_DATABASES[@]}"; do
  IFS='|' read -r container _ u d _ _ <<<"${row}"
  [[ "${container}" == personal-ghostfolio-db ]] && { user="${u}" db="${d}"; break; }
done
[[ -n "${user}" ]] || { echo "PERSONAL_DATABASES in scripts/lib.sh names no personal-ghostfolio-db." >&2; exit 1; }
[[ "$(pm container inspect -f '{{.State.Running}}' personal-ghostfolio-db 2>/dev/null)" == true ]] ||
  { echo "personal-ghostfolio-db is not running, so Ghostfolio's settings were not checked: make up, then this again." >&2; exit 1; }

answer="$(pm exec -i personal-ghostfolio-db psql -X -q -t -A -v ON_ERROR_STOP=1 \
  -v "cur=${CURRENCY}" -U "${user}" -d "${db}" <<'SQL'
BEGIN;
WITH up AS (
  UPDATE "Property" SET value = 'true'
  WHERE key = 'IS_USER_SIGNUP_ENABLED' AND value IS DISTINCT FROM 'true'
  RETURNING 1
)
SELECT 'signup ' || count(*) FROM up;
WITH have AS (
  SELECT COALESCE((SELECT value::jsonb FROM "Property" WHERE key = 'CURRENCIES'), '[]'::jsonb) AS list
), up AS (
  INSERT INTO "Property" (key, value)
  SELECT 'CURRENCIES', (list || to_jsonb(:'cur'::text))::text FROM have
  WHERE :'cur' <> 'USD' AND NOT list ? :'cur'
  ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value
  RETURNING 1
)
SELECT 'currencies ' || count(*) FROM up;
WITH fresh AS (
  UPDATE "Settings"
  SET settings = COALESCE(settings, '{}'::jsonb) || jsonb_build_object('baseCurrency', :'cur'::text),
      "updatedAt" = now()
  WHERE NOT COALESCE(settings, '{}'::jsonb) ? 'baseCurrency'
  RETURNING "userId"
), moved AS (
  UPDATE "Account" a SET currency = :'cur', "updatedAt" = now()
  FROM fresh
  WHERE a."userId" = fresh."userId" AND a.currency = 'USD' AND :'cur' <> 'USD'
    AND (SELECT count(*) FROM "Account" x WHERE x."userId" = a."userId") = 1
    AND NOT EXISTS (SELECT 1 FROM "Order" o WHERE o."accountId" = a.id AND o."accountUserId" = a."userId")
    AND NOT EXISTS (SELECT 1 FROM "AccountBalance" b
                    WHERE b."accountId" = a.id AND b."userId" = a."userId" AND b.value <> 0)
  RETURNING 1
)
SELECT 'settings ' || (SELECT count(*) FROM fresh) || ' accounts ' || (SELECT count(*) FROM moved);
COMMIT;
SQL
)" || { echo "Ghostfolio's database refused the change above, and none of it was made." >&2; exit 1; }

read -r _ signup <<<"$(grep '^signup ' <<<"${answer}")"
read -r _ currencies <<<"$(grep '^currencies ' <<<"${answer}")"
read -r _ settings _ accounts <<<"$(grep '^settings ' <<<"${answer}")"
[[ "${signup:-}" =~ ^[0-9]+$ && "${currencies:-}" =~ ^[0-9]+$ && "${settings:-}" =~ ^[0-9]+$ ]] ||
  { echo "Ghostfolio's database answered '${answer}'." >&2; exit 1; }
(( signup == 0 )) || echo "Ghostfolio: sign-up was off, and is on again for its sign-in through Authentik: Ghostfolio reads it within a minute."
(( settings == 0 )) || echo "Ghostfolio: ${settings} account(s) given ${CURRENCY} as their base currency, ${accounts} first account(s) moved to it."
if (( currencies > 0 )); then
  echo "Ghostfolio: added ${CURRENCY} to its currencies. Restarting it, as it reads them at its start."
  stack_restart ghostfolio
fi
