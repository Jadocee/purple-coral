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
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/progress.sh
source "${ROOT}/../tools/progress.sh" ||
  { echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2; exit 1; }

STEPS=(packages preflight env validate storage host firewall stack household schedule backup)
declare -A WHAT=(
  [packages]="Podman and Debian's other packages at their floors (root)"
  [preflight]="the tools, and that .env describes this host"
  [env]="generate every empty secret in .env, never one a database already holds, and derive each sign-in secret from SSO_SEED"
  [validate]="scripts/validate.sh --install: .env and what it makes, printing only what fails"
  [storage]="partition a blank data disk from the host's HDD, or take one labelled podman, and mount it for the account's images and BACKUP_DEST (root)"
  [host]="the account and its Podman, the trees, bridge filtering, the networks and the OS baseline (root)"
  [firewall]="table inet personal, with a 120-second revert unless kept (root)"
  [stack]="pull the images, build the household job's, start everything COMPOSE_PROFILES enables, and set Wallos and Ghostfolio up (root)"
  [household]="with HOUSEHOLD_MIRROR=true, check that both budgets hold the shared model"
  [schedule]="the backup, off-VM copy, drill, smoke and household timers (root)"
  [backup]="an archive now, which smoke requires and the first drill reads (root)"
)
RELOAD_STEPS=(packages env validate storage host firewall stack household schedule)

mode=all from="" only="" dry=false
while (( $# )); do
  case "$1" in
    --list) for s in "${STEPS[@]}"; do printf '  %-10s %s\n' "${s}" "${WHAT[${s}]}"; done; exit 0 ;;
    --from) from="${2:?--from needs a step}"; shift ;;
    --only) only="${2:?--only needs a step}"; shift ;;
    --dry-run) dry=true ;;
    --reload) mode=reload ;;
    *) echo "unknown option: $1 (see --list)" >&2; exit 2 ;;
  esac
  shift
done

if [[ $EUID -eq 0 ]]; then
  echo "Run this as the operator, not with sudo: .env must stay yours, and the" >&2
  echo "steps that need root ask for it themselves." >&2
  exit 1
fi

as_root() { sudo "$@"; }

# --- steps ------------------------------------------------------------------
# First: every later step runs something this installs. A changed pin moves
# at the next make reload (../tools/host-packages.txt).
step_packages() {
  local tool
  tool="$(cd "${ROOT}/.." && pwd)/tools/host-packages.sh"
  if [[ ! -x "${tool}" ]]; then
    echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2
    return 1
  fi
  as_root "${tool}" "${ROOT}"
}

step_preflight() {
  local missing=()
  for tool in podman newuidmap nft python3 curl sudo ip age runuser loginctl; do
    command -v "${tool}" >/dev/null || missing+=("${tool}")
  done
  if (( ${#missing[@]} )); then
    echo "Missing: ${missing[*]}. The packages step installs them: ./scripts/setup.sh --only packages" >&2
    return 1
  fi
  if [[ ! -f .env ]]; then
    cp .env.example .env
    chmod 600 .env
    echo "Created .env from .env.example. Fill it in, then run this again." >&2
    return 1
  fi
  load_env .env
  # A file that agrees with itself can still describe another network.
  # Matched in the shell, not by ip into grep -q: under pipefail, grep leaving
  # at its first match can cost ip a SIGPIPE, which would refuse a sound host.
  if [[ "$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null)" != *" ${VM_PERSONAL_HOST}/"* ]]; then
    echo "${LAN_IF} does not hold ${VM_PERSONAL_HOST} on this host:" >&2
    ip -4 -br addr >&2
    echo "Every port binds to VM_PERSONAL_HOST and the firewall filters LAN_IF, so both must be this VM's." >&2
    return 1
  fi
  if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" ]] && ! command -v rclone >/dev/null; then
    echo "BACKUP_OFFBOX_REMOTE is set, and rclone, which copies each archive there, is missing: ./scripts/setup.sh --only packages installs it." >&2
    return 1
  fi
  echo "Preflight passed: $(podman --version), ${LAN_IF} holds ${VM_PERSONAL_HOST}."
}

# A secret bound to state a database already holds is never replaced: the
# database was made with the old one, or encrypted what it holds with it, and
# a new one would not open it. Anything else is generated when empty.
step_env() {
  load_env .env
  local changed=0
  gen() {
    python3 - "$1" <<'GEN'
import secrets, string, sys
kind = sys.argv[1]
alnum = string.ascii_letters + string.digits
if kind == "hex":
    print(secrets.token_hex(16))
elif kind == "hex32":
    print(secrets.token_hex(32))
else:
    print("".join(secrets.choice(alnum) for _ in range(int(kind))))
GEN
  }
  put() {
    env_put .env "$1" "$2"
    # load_env exported the empty value, and the model a later step reads in
    # this process, validate.sh's, takes its environment over .env, as
    # Compose did.
    export "$1=$2"
    changed=1
  }
  # Whether an app has left state at the path, asked as root and answered in
  # words: sudo exits 1 when it cannot authenticate, as test does for a
  # missing path, so no answer stops the step.
  state() {
    local answer
    answer="$(as_root sh -c "if $1; then echo yes; else echo no; fi" sh "$2")" || true
    case "${answer}" in
      yes|no) echo "${answer}" ;;
      *) echo "sudo failed, so whether $2 holds state is unknown. Nothing was generated over it." >&2
         return 1 ;;
    esac
  }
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
step_firewall() {
  if [[ "${mode}" == reload ]] && as_root ./scripts/firewall.sh --check; then
    return 0
  fi
  as_root ./scripts/firewall.sh
}
step_stack() {
  local stack="${ROOT}/../tools/stack.sh"
  as_root "${stack}" "${ROOT}" pull
  # The household job's, up-fetch's and Wallos's images, pulled from the
  # estate's registry where CI published them for exactly these files, else
  # built here (tools/images.sh), into the account's own images. No pin
  # names the jobs', so the pull passes over them. Every time, not once:
  # each one's tag names what it was built for or with, not its own code,
  # and a cached build that nothing changed takes seconds. Otherwise the
  # timer would build them in the middle of a run, or run code older than
  # the checkout.
  as_root ./scripts/household.sh build
  as_root "${ROOT}/../tools/images.sh" "${ROOT}"
  # The units, rendered from the stacks and .env into the account's: those of
  # services COMPOSE_PROFILES no longer enables stopped and removed, the rest
  # started, each restarted whose unit or environment changed, or that
  # started before its Podman's settings last did, and each waited for until
  # it is healthy (tools/stack.sh). A run of the household job is a one-off,
  # no unit's, and left to finish.
  local failed=0
  as_root "${stack}" "${ROOT}" up || failed=1
  # What each app would otherwise ask its first visitor for: Wallos's one
  # account, Ghostfolio's currency and sign-up, and openNutrition's food
  # data, while its profile is on (scripts/wallos.sh, scripts/wealth.sh and
  # scripts/nutrition.sh). Each is made even when another service never
  # turned healthy, or one of the others failed: the step fails all the
  # same, but a sign-up left open until the fault is found is one a stranger
  # can take.
  as_root ./scripts/wallos.sh || failed=1
  as_root ./scripts/wealth.sh || failed=1
  as_root ./scripts/nutrition.sh --seed || failed=1
  return "${failed}"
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
  as_root ./scripts/household.sh check || rc=$?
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
if [[ "${mode}" == reload ]]; then
  run=("${RELOAD_STEPS[@]}")
else
  run=("${STEPS[@]}")
fi
# Each name is looked for in a here-string, not piped from printf: grep -q
# leaving at its first match can cost printf a SIGPIPE, and under pipefail a
# step that exists would then read as unknown, now and then.
steps="$(printf '%s\n' "${run[@]}")"
if [[ -n "${only}" ]]; then
  grep -qxF -- "${only}" <<<"${steps}" || { echo "No step '${only}' (see --list)." >&2; exit 2; }
  run=("${only}")
elif [[ -n "${from}" ]]; then
  grep -qxF -- "${from}" <<<"${steps}" || { echo "No step '${from}' (see --list)." >&2; exit 2; }
  while [[ "${run[0]}" != "${from}" ]]; do run=("${run[@]:1}"); done
fi

# With FROM_PI=1 the Pi's make proxmox-vm runs this. It is what to run again
# after a failure, and it runs the smoke test next itself.
step_failed() {
  local again="./scripts/setup.sh --from ${s}"
  [[ "${mode}" != reload ]] || again+=" --reload"
  [[ "${FROM_PI:-}" != 1 ]] || again="make proxmox-vm VM=personal, on the Pi"
  progress_fail "stopped at ${s}"
  echo "Step '${s}' failed. Fix it, then: ${again}" >&2
}
progress_start "${#run[@]}"
for s in "${run[@]}"; do
  progress_step "${s}" "${WHAT[${s}]}"
  ${dry} && continue
  # Called bare: as a condition, set -e would be off for the whole step, and
  # a command failing part-way through it would pass unnoticed.
  trap step_failed EXIT
  "step_${s}"
  trap - EXIT
done
progress_end "done"
[[ -n "${only}" || "${FROM_PI:-}" == 1 ]] || ${dry} || echo "Next: sudo make smoke proves the result, and its daily timer runs it from now on."
