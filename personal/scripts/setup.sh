#!/usr/bin/env bash
# The install order, and the only place it exists. Run as the operator, not
# as root: the steps that need root escalate one by one, so .env stays the
# operator's, and the stack is the service account's, rootless, never root's.
#
#   ./scripts/setup.sh                 every step, in order
#   ./scripts/setup.sh --list          the steps
#   ./scripts/setup.sh --from STEP     resume after fixing something
#   ./scripts/setup.sh --only STEP     run one step
#   ./scripts/setup.sh --dry-run       print what would run
#   ./scripts/setup.sh --reload        apply a changed .env to the running stack
#
# Exits 0 with every step done, 1 where a step stopped the run, 2 for an
# option or a step it does not know, and 3 where it went on past the stack,
# household or backup step, which its last lines name with what tries each
# again (../tools/setup-vm.sh).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/setup-vm.sh
source "${STACK_TOOLS}/setup-vm.sh"

STEPS=(packages preflight env validate storage host firewall stack household schedule backup)
declare -A WHAT=(
  [packages]="Podman and Debian's other packages at their floors (root)"
  [preflight]="the tools, and that .env describes this host"
  [env]="generate every empty secret in .env, never one a database already holds, and derive each sign-in secret from SSO_SEED"
  [validate]="scripts/validate.sh --install: .env and what it makes, printing only what fails"
  [storage]="partition a blank data disk from the host's HDD, or take one labelled podman, and mount it for the account's images and BACKUP_DEST (root)"
  [host]="the account and its Podman, the trees, bridge filtering, the networks and the OS baseline (root)"
  [firewall]="table inet personal, with a 120-second revert unless kept (root)"
  [stack]="pull the images, build the household job's, archive the data where an image in place is about to move, start everything COMPOSE_PROFILES enables, and set each app up (root)"
  [household]="with HOUSEHOLD_MIRROR=true, check that both budgets hold the shared model"
  [schedule]="the backup, off-VM copy, drill, smoke and household timers (root)"
  [backup]="an archive now, which smoke requires and the first drill reads (root)"
)
RELOAD_STEPS=(packages env validate storage host firewall stack household schedule)
LATE=(household backup)

# --- steps ------------------------------------------------------------------
# First: every later step runs something this installs. A changed pin moves
# at the next make reload (../tools/host-packages.txt).
step_packages() { as_root "${STACK_TOOLS}/host-packages.sh" "${ROOT}"; }

step_preflight() { preflight podman newuidmap nft python3 curl sudo ip age rclone runuser loginctl; }

# A secret bound to state a database already holds is never replaced: the
# database was made with the old one, or encrypted what it holds with it, and
# a new one would not open it. Anything else is generated when empty.
step_env() {
  load_env .env
  local changed=0
  # A secret a database took, or encrypted its data with, when it was made:
  # generated only while that database's data directory is empty. Each is
  # needed whether or not its service runs, as the model reads every stack
  # file.
  bound() {
    local key="$1" dir="$2" kind="$3" why="$4" held
    [[ -z "${!key:-}" ]] || return 0
    held="$(state '[ -n "$(ls -A "$1" 2>/dev/null)" ]' "${CONFIG_ROOT}/${dir}")" || return 1
    if [[ "${held}" == yes ]]; then
      echo "${CONFIG_ROOT}/${dir} holds a database, and ${key} is empty: ${why}" >&2
      echo "Put the old value back from the .env it was made with. Each archive holds one, encrypted" >&2
      echo "(docs/05-operations.md, Backups). Or remove that directory to start the database afresh." >&2
      return 1
    fi
    put "${key}" "$(gen "${kind}")"
    echo "generated ${key}"
  }
  unbound() {
    local key="$1" kind="$2"
    [[ -z "${!key:-}" ]] || return 0
    put "${key}" "$(gen "${kind}")"
    echo "generated ${key}"
  }

  # Hex, as it sits inside Ghostfolio's DATABASE_URL, where anything else
  # would need escaping.
  bound GHOSTFOLIO_DB_PASSWORD ghostfolio-db hex \
    "Postgres took it when it made the database, and no other opens it."
  bound GHOSTFOLIO_ACCESS_TOKEN_SALT ghostfolio-db hex32 \
    "Ghostfolio hashed each account's security token with it, and another refuses every one."
  unbound GHOSTFOLIO_REDIS_PASSWORD hex
  unbound GHOSTFOLIO_JWT_SECRET 48
  # Inbox Zero's, only while its profile is on: it is an install of its own
  # (make inbox), and .env holds nothing of it until then. Its database's
  # account, and the key and salt it encrypts each mailbox's Google tokens
  # with, are bound to its database. The rest sign sessions, or join its
  # containers to each other, and may change.
  if profile_on inbox; then
    bound INBOX_ZERO_DB_PASSWORD inbox-zero-db hex \
      "Postgres took it when it made the database, and no other opens it."
    bound INBOX_ZERO_EMAIL_ENCRYPT_SECRET inbox-zero-db hex32 \
      "Inbox Zero encrypted each mailbox's Google tokens with it, and another opens none: each mailbox would need linking again."
    bound INBOX_ZERO_EMAIL_ENCRYPT_SALT inbox-zero-db hex \
      "Inbox Zero derived the key for each mailbox's Google tokens with it, and another opens none."
    unbound INBOX_ZERO_AUTH_SECRET 48
    unbound INBOX_ZERO_INTERNAL_API_KEY hex32
    unbound INBOX_ZERO_CRON_SECRET hex32
    unbound INBOX_ZERO_PUBSUB_TOKEN hex32
    unbound INBOX_ZERO_KV_TOKEN hex32
    unbound INBOX_ZERO_CACHE_PASSWORD hex
    # The gateway's client for it, which access.yaml fixes, so an install
    # from before it signs in through Authentik from this reload on. Its
    # secret is derived below, with the others.
    if [[ "${INBOX_ZERO_SSO_CLIENT_ID:-}" != inbox_zero ]]; then
      put INBOX_ZERO_SSO_CLIENT_ID inbox_zero
      echo "set INBOX_ZERO_SSO_CLIENT_ID to inbox_zero, the gateway's client"
    fi
  fi
  # Nametag's, only while its profile is on (make circle). Its database's
  # account is bound to its database. The session key and the secret its
  # scheduled calls present may change.
  if profile_on circle; then
    bound NAMETAG_DB_PASSWORD nametag-db hex \
      "Postgres took it when it made the database, and no other opens it."
    unbound NAMETAG_AUTH_SECRET 48
    unbound NAMETAG_CRON_SECRET hex32
  fi
  # openGym's client ID, which access.yaml fixes too, and which a .env from
  # before its sign-in lacks.
  if profile_on gym && [[ -z "${OPENGYM_SSO_CLIENT_ID:-}" ]]; then
    put OPENGYM_SSO_CLIENT_ID opengym
    echo "set OPENGYM_SSO_CLIENT_ID to opengym, the gateway's client"
  fi
  # openNutrition's, only while its profile is on (make nutrition): its
  # database's account, bound to its database.
  if profile_on nutrition; then
    bound OPENNUTRITION_DB_PASSWORD opennutrition-db hex \
      "Postgres took it when it made the database, and no other opens it."
  fi
  # Dawarich's, only while its profile is on (make places). Its database's
  # account is bound to its database, as is the key it signs its sessions
  # with and encrypts the keys it holds for other services with. Its cache's
  # password joins the two containers, and may change.
  if profile_on places; then
    bound DAWARICH_DB_PASSWORD dawarich-db hex \
      "Postgres took it when it made the database, and no other opens it."
    bound DAWARICH_SECRET_KEY_BASE dawarich-db hex32 \
      "Dawarich encrypted the keys it holds for other services with it, and another opens none of them."
    unbound DAWARICH_CACHE_PASSWORD hex
    if [[ -z "${DAWARICH_SSO_CLIENT_ID:-}" ]]; then
      put DAWARICH_SSO_CLIENT_ID dawarich
      echo "set DAWARICH_SSO_CLIENT_ID to dawarich, the gateway's client"
    fi
  fi
  # The bills' calendar's secret address, only while its profile is on
  # (docs/06-household.md, section 14). A new one ends every phone's
  # subscription, so one already set is kept.
  if profile_on bills; then
    unbound HOUSEHOLD_BILLS_CALENDAR_TOKEN hex32
  fi

  # Each OpenID client's secret, derived from SSO_SEED, the gateway's
  # PERSONAL_SSO_SEED, as the gateway derives its own copy: the seed is the
  # one value copied, once, and every client added later follows from it
  # (../tools/sso-secret.py). A secret already set is kept. While the seed
  # is empty and a secret is too, it is asked for on a terminal, without
  # echo, and reaches .env through the environment. Without a terminal the
  # step goes on, and validate.sh says what is missing.
  local keys rc=0 value
  keys="$(python3 -I ../tools/sso-secret.py vm .env personal)" || rc=$?
  if (( rc == 3 )) && [[ -t 0 ]]; then
    echo "Each app here signs in through Authentik by a client of the gateway's, and both sides derive its"
    echo "secret from one seed: PERSONAL_SSO_SEED in the gateway's .env, which its make vm-env carries here"
    echo "through make env-import (docs/02-install.md, section 3). Or paste it now."
    while :; do
      read -r -s -p "SSO_SEED: " value || { echo; return 1; }
      echo
      [[ "${value}" =~ ^[A-Za-z0-9._~-]{32,}$ ]] && break
      echo "  Not that: it is 32 or more of A-Z a-z 0-9 . _ ~ -, as the gateway makes it. Again."
    done
    env_put .env SSO_SEED "${value}"
    rc=0
    keys="$(python3 -I ../tools/sso-secret.py vm .env personal)" || rc=$?
  fi
  case "${rc}" in
    0) ;;
    3) echo "SSO_SEED is empty, and so is a client secret it would derive: validate.sh names each." ;;
    *) return 1 ;;
  esac
  if [[ -n "${keys}" ]]; then
    while IFS= read -r value; do echo "derived ${value} from SSO_SEED"; done <<<"${keys}"
    # The model a later step reads in this process takes its environment
    # over .env, so the derived values go into it as well.
    load_env .env
    changed=1
  fi

  chmod 600 .env
  (( changed )) || echo "Every secret is already set."
}

step_validate() { ./scripts/validate.sh --install; }
step_storage() { as_root "${ROOT}/../tools/data-disk.sh" "${ROOT}"; }
step_host() { as_root ./scripts/host-prep.sh; }
step_firewall() { unless_in_force ./scripts/firewall.sh; }
step_stack() {
  local stack="${ROOT}/../tools/stack.sh" rc=0
  # An image that cannot be had, or a service that does not come up, costs
  # itself alone (tools/stack.sh): the step does all it can, then exits 3.
  setup_try as_root "${stack}" "${ROOT}" pull || rc=3
  # The household job's, up-fetch's and Wallos's images, pulled from the
  # estate's registry where CI published them for exactly these files, else
  # built here (tools/images.sh), into the account's own images. No pin
  # names the jobs', so the pull passes over them. Every time, not once:
  # each one's tag names what it was built for or with, not its own code,
  # and a cached build that nothing changed takes seconds. Otherwise the
  # timer would build them in the middle of a run, or run code older than
  # the checkout.
  setup_try as_root ./scripts/household.sh build || rc=3
  setup_try as_root "${ROOT}/../tools/images.sh" "${ROOT}" || rc=3
  # Several apps migrate their data as a new release starts, and none can go
  # back (docs/05-operations.md, Updating). So an archive comes before the
  # first start of any other image than the one in place, whichever command
  # brought it. While none can be made, what would move stays as it is.
  local moving keep=""
  moving="$(as_root "${stack}" "${ROOT}" moving)" || return 1
  moving="$(paste -sd ' ' <<<"${moving}")"
  if [[ -n "${moving}" && "${NO_BACKUP:-}" == 1 ]]; then
    echo "Moving with no archive first, as NO_BACKUP=1 asks: ${moving}."
  elif [[ -n "${moving}" ]]; then
    echo "An archive first, as each of these moves to another image: ${moving}."
    if ! setup_try as_root ./scripts/backup.sh; then
      echo "No archive was made, so each of those stays on the image it has. Mend what the backup names and run" >&2
      echo "this again, or, where a new image is what mends it, run it with NO_BACKUP=1." >&2
      keep="${moving}" rc=3
    fi
  fi
  # The units, rendered from the stacks and .env into the account's: those of
  # services COMPOSE_PROFILES no longer enables stopped and removed, the rest
  # started, each restarted whose unit or environment changed, or that
  # started before its Podman's settings last did, and each waited for until
  # it is healthy (tools/stack.sh). A run of the household job is a one-off,
  # no unit's, and left to finish.
  setup_try as_root env STACK_KEEP="${keep}" "${stack}" "${ROOT}" up ||
    { (( $? == 3 )) || return 1; rc=3; }
  # What each app would otherwise ask its first visitor for, or an
  # administrator: Wallos's one account, Ghostfolio's currency and sign-up,
  # openNutrition's food data, and Dawarich's administrator and its
  # database's extension, the last two while their profiles are on
  # (scripts/wallos.sh, scripts/wealth.sh, scripts/nutrition.sh and
  # scripts/places.sh). Each is made even when another service never turned
  # healthy, or one of the others failed, as a sign-up left open until the
  # fault is found is one a stranger can take.
  setup_try as_root ./scripts/wallos.sh || rc=3
  setup_try as_root ./scripts/wealth.sh || rc=3
  setup_try as_root ./scripts/nutrition.sh --seed || rc=3
  setup_try as_root ./scripts/places.sh --settle || rc=3
  return "${rc}"
}
# The mirror copies each partner's shares through rules and accounts the
# converge made. On budgets without them it has nothing right to copy. The
# check changes nothing, and make household, which does, is the operator's to
# run: it writes into both partners' budgets.
step_household() {
  load_env .env
  if [[ "${HOUSEHOLD_MIRROR:-false}" != true ]]; then
    echo "HOUSEHOLD_MIRROR is not true, so there is no mirror to prepare (docs/06-household.md)."
    return 0
  fi
  local rc=0
  setup_try as_root ./scripts/household.sh check || rc=$?
  case "${rc}" in
    0) ;;
    2) echo "HOUSEHOLD_MIRROR is true, and .env lacks what the line above names (docs/06-household.md)." >&2
       return 1 ;;
    *) echo "The mirror needs both budgets to hold the shared model, and the check above says they do" >&2
       echo "not, or could not ask. make household makes what is missing in both and corrects the" >&2
       echo "rules it owns, deleting nothing. make household-check then says whether they agree." >&2
       return 1 ;;
  esac
}
step_schedule() { as_root ./scripts/schedule.sh; }
# smoke.sh fails while BACKUP_DEST holds no archive, and the first night's is
# up to a day away: without this, the first make smoke after an install
# would fail on it. Not a --reload step, which changes nothing worth an archive.
step_backup() { as_root ./scripts/backup.sh; }

# --- run --------------------------------------------------------------------
setup_run "$@"
