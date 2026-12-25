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
# option or a step it does not know, and 3 where it went on past the stack or
# backup step, which its last lines name with what tries each again
# (../tools/setup-vm.sh).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/setup-vm.sh
source "${STACK_TOOLS}/setup-vm.sh"

# The media VM's order without its VPN and media steps: nothing here is
# seeded before it starts, and no app is configured through its API after.
STEPS=(packages preflight env validate storage host firewall stack schedule backup)
declare -A WHAT=(
  [packages]="Podman and Debian's other packages at their floors (root)"
  [preflight]="the tools, and that .env describes this host"
  [env]="generate every empty secret and password in .env, and changedetection.io's hash"
  [validate]="scripts/validate.sh --install: .env and what it makes, printing only what fails"
  [storage]="partition a blank data disk from the host's HDD, or take one labelled podman, and mount it for the account's images and BACKUP_DEST (root)"
  [host]="the account and its Podman, the trees, bridge filtering, the networks and the OS baseline (root)"
  [firewall]="table inet apps, with a 120-second revert unless kept (root)"
  [stack]="pull the images, build BentoPDF's, start everything COMPOSE_PROFILES enables, and make ConvertX's account (root)"
  [schedule]="the backup, drill and smoke timers, and the off-box push once configured (root)"
  [backup]="the first archive, which make smoke and its daily timer look for (root)"
)
RELOAD_STEPS=(packages env validate storage host firewall stack schedule)
LATE=(backup)

# --- steps ------------------------------------------------------------------
# First: every later step runs something this installs. A changed pin moves
# at the next make reload (../tools/host-packages.txt).
step_packages() { as_root "${STACK_TOOLS}/host-packages.sh" "${ROOT}"; }

step_preflight() { preflight podman newuidmap nft python3 curl sudo ip runuser loginctl; }

# Both secrets here sign something short-lived and are bound to nothing an
# app has stored: SEARXNG_SECRET signs the image proxy's links, and a new one
# breaks only the thumbnails of a results page already open.
# CONVERTX_JWT_SECRET signs ConvertX's sign-in cookie, and a new one signs
# everyone out. So each is generated whenever it is empty, without the check
# media/ makes for a secret an app's state was created with. A secret
# added here later that IS bound to state: a database password, a key that
# encrypts stored data: must stop instead, as media's step_env does, naming
# the way out. The passwords lose nothing either: ConvertX's is only its
# first account's, which an account made before keeps its own of
# (convertx-account.sh), and changedetection.io takes its hash afresh at
# every start.
step_env() {
  load_env .env
  local changed=0

  local key
  for key in SEARXNG_SECRET CONVERTX_JWT_SECRET; do
    [[ -z "${!key:-}" ]] || continue
    put "${key}" "$(gen hex32)"
    echo "generated ${key}"
  done

  # ConvertX's first account, which convertx-account.sh makes from these as
  # soon as ConvertX serves. The address is only the account's name.
  [[ -n "${CONVERTX_EMAIL:-}" ]] ||
    { put CONVERTX_EMAIL "household@${DOMAIN:?DOMAIN must be set in .env}"; echo "set CONVERTX_EMAIL to ${CONVERTX_EMAIL}"; }
  [[ -n "${CONVERTX_PASSWORD:-}" ]] || { put CONVERTX_PASSWORD "$(gen 24)"; echo "generated CONVERTX_PASSWORD"; }

  # changedetection.io's password, which it takes as SALTED_PASS
  # (stacks/extras.yaml) in its own form: a 32-byte salt, then pbkdf2_hmac's
  # SHA-256 of the password over that salt in 100,000 rounds, in base64
  # (User.check_password in flask_app.py at 0.71.5). Each sign-in is bound to
  # the hash itself (password_fingerprint there), so it is made again only
  # where it no longer matches CHANGEDETECTION_PASSWORD, and a reload that
  # changes neither signs nobody out. Where .env holds neither, a password
  # set in changedetection.io's Settings is kept: its hash is copied from the
  # datastore, root's to read, and the password stays the one the household
  # chose. Only where there is none is one generated. The datastore is the
  # app's account's, so it could put a link or a FIFO there: it is read as
  # ../tools/nofollow.py reads a container's file.
  local hash before
  if [[ -z "${CHANGEDETECTION_PASSWORD:-}" && -z "${CHANGEDETECTION_SALTED_PASS:-}" ]]; then
    hash="$(as_root python3 -I -B - "${ROOT}/../tools" "${CONFIG_ROOT:?CONFIG_ROOT must be set in .env}" \
      changedetection changedetection.json <<'HELD' || true
import base64, json, sys
sys.path.insert(0, sys.argv[1])
import nofollow
try:
    held = json.loads(nofollow.read(*sys.argv[2:]))["settings"]["application"]["password"]
    if isinstance(held, str) and len(base64.b64decode(held, validate=True)) == 64:
        print(held)
except (OSError, ValueError, KeyError, TypeError):
    pass
HELD
)"
    if [[ -n "${hash}" ]]; then
      put CHANGEDETECTION_SALTED_PASS "${hash}"
      echo "kept the password set in changedetection.io's Settings: CHANGEDETECTION_SALTED_PASS holds its hash"
    else
      put CHANGEDETECTION_PASSWORD "$(gen 24)"
      echo "generated CHANGEDETECTION_PASSWORD"
    fi
  fi
  if [[ -n "${CHANGEDETECTION_PASSWORD:-}" ]]; then
    before="${CHANGEDETECTION_SALTED_PASS:-}"
    # Both in the environment, never as arguments.
    hash="$(SALT_PASSWORD="${CHANGEDETECTION_PASSWORD}" SALT_HELD="${before}" python3 -I - <<'SALT'
import base64, hashlib, hmac, os, secrets
password = os.environ["SALT_PASSWORD"].encode()
def key(salt):
    return hashlib.pbkdf2_hmac("sha256", password, salt, 100000)
try:
    held = base64.b64decode(os.environ["SALT_HELD"], validate=True)
except ValueError:
    held = b""
if not (len(held) == 64 and hmac.compare_digest(held[32:], key(held[:32]))):
    salt = secrets.token_bytes(32)
    print(base64.b64encode(salt + key(salt)).decode())
SALT
)"
    if [[ -n "${hash}" ]]; then
      put CHANGEDETECTION_SALTED_PASS "${hash}"
      if [[ -n "${before}" ]]; then
        echo "made CHANGEDETECTION_SALTED_PASS again from CHANGEDETECTION_PASSWORD, which it no longer matched: everyone signs in to changedetection.io again"
      else
        echo "made CHANGEDETECTION_SALTED_PASS from CHANGEDETECTION_PASSWORD"
      fi
    fi
  fi

  chmod 600 .env
  (( changed )) || echo "Every secret and password is already set."
}

step_validate() { ./scripts/validate.sh --install; }
step_storage() { as_root "${ROOT}/../tools/data-disk.sh" "${ROOT}"; }
step_host() { as_root ./scripts/host-prep.sh; }
step_firewall() { unless_in_force ./scripts/firewall.sh; }
step_stack() {
  # Resumed with --from, no earlier step has read .env into this process.
  load_env .env
  local stack="${ROOT}/../tools/stack.sh" rc=0
  # An image that cannot be had, or a service that does not come up, costs
  # itself alone (tools/stack.sh): the step does all it can, then exits 3.
  setup_try as_root "${stack}" "${ROOT}" pull || rc=3
  # The images made here over upstream's (images/): pulled from the estate's
  # registry where CI published them for exactly these files and this
  # .env's DOMAIN, else built here (tools/images.sh), into the account's
  # own images. The pull above passes over them. Every time, not once: a tag
  # names the upstream release, not the packages or the origin it was built
  # with, and a pull or a build that nothing changed takes seconds.
  setup_try as_root "${ROOT}/../tools/images.sh" "${ROOT}" || rc=3
  # The units, rendered from the stacks and .env into the account's: those of
  # services COMPOSE_PROFILES no longer enables stopped and removed, the rest
  # started, each restarted whose unit or environment changed, or that
  # started before its Podman's settings last did, and each waited for until
  # it is healthy (tools/stack.sh).
  setup_try as_root "${stack}" "${ROOT}" up || { (( $? == 3 )) || return 1; rc=3; }
  # ConvertX gives its first account to whoever opens it first and refuses
  # every one after (stacks/extras.yaml), so it is made here the moment
  # ConvertX serves, even when another service never turned healthy, so it is
  # not left to a stranger until the fault is found.
  setup_try ./scripts/convertx-account.sh || rc=3
  return "${rc}"
}
step_schedule() { as_root ./scripts/schedule.sh; }
# smoke.sh fails while BACKUP_DEST holds no archive from the last 26 hours,
# and the timer's first is tonight's. Not a reload step: a running stack has
# one.
step_backup() { as_root ./scripts/backup.sh --first; }

# --- run --------------------------------------------------------------------
setup_run "$@"
