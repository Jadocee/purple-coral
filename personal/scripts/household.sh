#!/usr/bin/env bash
# The household ledger's job (tools/household, docs/06-household.md), run
# once each time in the stack's account's rootless Podman, with personal_apps
# its only network, from the service the stacks declare (../tools/podman.sh,
# stack_run). Root, which hands the job its environment in a file only the
# account reads:
#
#   ./scripts/household.sh build               build personal-household:26.12.0
#                                              from tools/household's lock file,
#                                              and up-fetch's image from
#                                              tools/up-fetch's
#   ./scripts/household.sh identity            the job's own account in Actual,
#                                              actual-bot, its session in .env
#                                              as HOUSEHOLD_TOKEN, and its access
#                                              to each budget .env names. converge
#                                              runs it first, check compares it
#   ./scripts/household.sh converge            create what either budget lacks
#                                              of the model, and put back the
#                                              rules the job owns
#   ./scripts/household.sh check               report where either budget
#                                              differs from it, change nothing
#   ./scripts/household.sh mirror [--dry-run]  copy each partner's shares into
#                                              the other's IOU account, then
#                                              check the two agree. While
#                                              HOUSEHOLD_UP is true, fetch
#                                              and import Up's feed first
#   ./scripts/household.sh feeds [--dry-run]   fetch each fed partner's Up
#                                              transactions and import them,
#                                              and nothing else
#   ./scripts/household.sh balance             say who owes whom
#   ./scripts/household.sh rent [--show] [--dry-run]
#                                              where rent stands, kept in
#                                              rent.json for scripts/rent.sh
#                                              and in Actual as a schedule
#                                              and a dashboard page.
#                                              --show prints the book. While
#                                              HOUSEHOLD_UP is true, fetch
#                                              and import Up's feed first
#   ./scripts/household.sh bills [--show] [--dry-run]
#                                              every bill scheduled in Actual,
#                                              kept in bills.json for
#                                              scripts/bills.sh and in the
#                                              calendar the bills service
#                                              serves. --show prints the bills.
#                                              While HOUSEHOLD_UP is true,
#                                              fetch and import Up's feed first
#
# make household, make household-check, make mirror, make feeds, make settle,
# make rent and make bills run these. personal-household.timer runs mirror
# every 15 minutes while HOUSEHOLD_MIRROR is true, personal-rent.timer runs
# scripts/rent.sh each morning while HOUSEHOLD_RENT is true, and
# personal-bills.timer runs scripts/bills.sh while HOUSEHOLD_BILLS is true
# (scripts/schedule.sh). A failure, the two IOU accounts disagreeing
# included, reaches ALERT_URL through personal-alert@.service.
#
# Up's feed is two containers, by what each holds (docs/06-household.md,
# section 11): up-fetch, on personal_direct with the Up tokens and no Actual
# token, writes CONFIG_ROOT/household/feeds. Then the job, on personal_apps
# with Actual's token and no Up token, imports what is there. A fetch that
# fails is reported in the exit status, and the import and the mirror run all
# the same on what earlier fetches brought.
#
# The job starts nothing it depends on, as Compose's --no-deps did: Actual
# started for it, or restarted whenever .env has changed since the last make
# up, would have a timer restart the budget server every 15 minutes because
# someone edited .env and did not reload, a worse failure than the one it
# avoids. Actual must be running and healthy instead, which is checked
# first. The job's own
# exit status is this script's: 0, 1 for any failure or difference, 2 for a
# configuration that cannot work, 75 when another run held its lock
# throughout. Nothing it prints carries an amount or a payee but balance's
# answer and what rent --show and bills --show print, as the timer's journal
# keeps every line.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() {
  echo "usage: $0 build | identity | converge | check | mirror [--dry-run] | feeds [--dry-run] | balance | rent [--show] [--dry-run] | bills [--show] [--dry-run]" >&2
  exit 2
}
command="${1:-}"
(( $# )) && shift
case "${command}" in
  build|identity|converge|check|balance) (( $# == 0 )) || usage ;;
  mirror|feeds) [[ $# -eq 0 || ( $# -eq 1 && "$1" == --dry-run ) ]] || usage ;;
  rent|bills)
    (( $# <= 2 )) || usage
    for flag in "$@"; do
      [[ "${flag}" == --show || "${flag}" == --dry-run ]] || usage
    done
    [[ $# -lt 2 || "$1" != "$2" ]] || usage ;;
  *) usage ;;
esac
require_root
load_env "${ROOT}/.env"

say() { printf '%-5s %s\n' "$1" "$2"; }

# The job's image and up-fetch's, from the estate's registry where CI
# published them for exactly these files, else built here, in the account's
# own images (../tools/images.sh). Each build pulls its base image itself.
# The job's npm ci fetches the lock file's packages from npm's registry,
# better-sqlite3's prebuilt binary inside its own, and up-fetch's cargo
# fetches its crates from crates.io and Up's client from GitHub, as the
# account's own connections, which table inet personal holds to the
# resolvers and the internet, no other host at home, and Proxmox's firewall
# grants the internet like any egress.
build() { COMPOSE_PROFILES="jobs" "${ROOT}/../tools/images.sh" "${ROOT}"; }
if [[ "${command}" == build ]]; then
  build
  exit
fi

# The job's own account in Actual, made here rather than by a person through
# Authentik and a private window, as it was until 2026-12-01. It is written
# into Actual's account database, which a session token is checked against
# alone (account-db, validateSession, at actual-server 26.12.0), as the
# OpenID sign-in would have: actual-bot, an ordinary user, enabled, never an
# owner, and a session that never expires, its token generated here into
# .env as HOUSEHOLD_TOKEN. Only once Actual has an owner: the first account
# to sign in becomes the owner only while no named user exists
# (accounts/openid.ts), and an actual-bot made before would take that from
# the household. Then each budget .env names that the job cannot open is
# opened to it, as its owner's User Access Management would, and the joint
# budget to both partners. A budget nobody has made yet is the job's to make
# (converge). One the job made is handed to its partner, as Actual's
# transfer of ownership would, the job keeping its access, which Actual's own
# routes cannot do (converge.js): converge runs this again as it ends, with
# handover. A token .env already holds, from the old way, is kept when it is
# actual-bot's. The gateway keeps the name actual-bot in Authentik for an
# account no one can sign in as, so no one reaches Actual under it.
#
# The database is the stack's account's, so the account writes it: root
# writes only .env. With check, it compares and changes nothing. Exit 0, or 1
# on a failure, Actual having no owner yet among them.
identity() {
  local mode="$1" db="${CONFIG_ROOT}/actual/server-files/account.sqlite" new=0 rc=0
  [[ -f "${db}" ]] || { say FAIL "Actual has no account database at ${db}: make up, and wait for it to be healthy"; return 1; }
  if [[ -z "${HOUSEHOLD_TOKEN:-}" && "${mode}" == converge ]]; then
    HOUSEHOLD_TOKEN="$(python3 -I -c 'import uuid; print(uuid.uuid4())')"
    export HOUSEHOLD_TOKEN
    new=1
  fi
  # In the environment, never an argument, which every account could read.
  as_account python3 -I - "${db}" "${mode}" <<'PY' || rc=$?
import os, sqlite3, sys, time, uuid

db_path, mode = sys.argv[1:3]
check = mode == "check"
# The second pass, as converge ends: the account was said once already.
again = mode == "handover"
BOT = "actual-bot"
failed = 0


def say(level, msg):
    global failed
    print("%-5s %s" % (level, msg), flush=True)
    failed += level == "FAIL"


db = sqlite3.connect(db_path, timeout=30)
tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
if not {"users", "sessions", "files", "user_access"} <= tables:
    say("FAIL", "Actual's account database has no users, sessions or files tables: is Actual bootstrapped? make smoke says")
    sys.exit(1)
if not db.execute("SELECT 1 FROM users WHERE user_name <> '' AND owner = 1").fetchone():
    say("FAIL", "Actual has no owner yet, and the first account to sign in at https://budget.%s becomes it, so"
                " the job's own account waits until someone has (docs/06-household.md, section 3)"
                % (os.environ.get("DOMAIN") or "<domain>"))
    sys.exit(1)

row = db.execute("SELECT id, enabled, role, owner FROM users WHERE user_name = ?", (BOT,)).fetchone()
if row is None and check:
    say("FAIL", "Actual has no account %s for the job: make household makes it" % BOT)
    sys.exit(1)
if row is None:
    bot = str(uuid.uuid4())
    db.execute("INSERT INTO users (id, user_name, display_name, enabled, owner, role) VALUES (?, ?, ?, 1, 0, 'BASIC')",
               (bot, BOT, "Household job"))
    say("SET", "made %s, the job's own account in Actual, an ordinary user" % BOT)
else:
    bot, enabled, role, owner = row
    if not enabled:
        say("FAIL", "%s is disabled in Actual's User Directory, which takes the job's access away: enable it there"
                    " to give it back" % BOT)
        sys.exit(1)
    if role != "BASIC" or owner:
        say("FAIL", "%s is %s in Actual, where the job must be an ordinary user: it would open every budget on"
                    " the server" % (BOT, "the owner" if owner else "an administrator"))
        sys.exit(1)

token = os.environ.get("HOUSEHOLD_TOKEN", "").strip()
if not token:
    say("FAIL", "HOUSEHOLD_TOKEN is empty: make household makes the job's session and writes it to .env")
    sys.exit(1)
session = db.execute("SELECT user_id, expires_at FROM sessions WHERE token = ?", (token,)).fetchone()
if session is not None and session[0] != bot:
    say("FAIL", "HOUSEHOLD_TOKEN is the session of another account in Actual, not %s's: empty it in .env, and"
                " make household makes the job's own" % BOT)
    sys.exit(1)
if session is None and check:
    say("FAIL", "Actual has no session for HOUSEHOLD_TOKEN: make household makes it")
    sys.exit(1)
if session is None:
    db.execute("INSERT INTO sessions (token, expires_at, user_id, auth_method) VALUES (?, -1, ?, 'openid')",
               (token, bot))
    say("SET", "made the job's session in Actual, which never expires")
elif session[1] != -1 and session[1] <= time.time():
    if check:
        say("FAIL", "the job's session in Actual has expired: make household renews it")
        sys.exit(1)
    db.execute("UPDATE sessions SET expires_at = -1 WHERE token = ?", (token,))
    say("SET", "renewed the job's session in Actual, which now never expires")
elif not again:
    say("OK", "%s is the job's account in Actual, an ordinary user, and HOUSEHOLD_TOKEN its session" % BOT)
# The account and its session hold from here, whatever a budget says.
db.commit()

users = {name: uid for name, uid in db.execute("SELECT user_name, id FROM users WHERE user_name <> '' AND enabled = 1")}


def partner(key):
    name = os.environ.get("HOUSEHOLD_%s_USER" % key, "").strip()
    return name, users.get(name)


def grant(uid, who, file_id, name):
    if db.execute("SELECT 1 FROM files WHERE id = ? AND owner = ?", (file_id, uid)).fetchone() or \
            db.execute("SELECT 1 FROM user_access WHERE user_id = ? AND file_id = ?", (uid, file_id)).fetchone():
        if uid == bot and not again:
            say("OK", "the job may open %s" % name)
    elif check:
        say("FAIL", "%s may not open %s: make household gives %s access, as its owner's User Access Management"
                    " would" % (who, name, "it" if uid == bot else "them"))
    else:
        db.execute("INSERT INTO user_access (user_id, file_id) VALUES (?, ?)", (uid, file_id))
        say("SET", "gave %s access to %s, as its owner's User Access Management would" % (who, name))


for key in ("A", "B", "JOINT"):
    name = os.environ.get("HOUSEHOLD_%s_BUDGET" % key, "").strip()
    if not name:
        continue
    owner_key = key if key != "JOINT" else (os.environ.get("HOUSEHOLD_JOINT_OWNER", "").strip() or "A")
    user, uid = partner(owner_key)
    files = db.execute("SELECT id, owner FROM files WHERE name = ? AND NOT deleted", (name,)).fetchall()
    if uid and len(files) > 1:
        files = [f for f in files if f[1] in (uid, bot)] or files
    if not files:
        if not again:
            print("note  no budget named %s exists yet: converge makes it, once its owner has signed in to Actual"
                  % name, flush=True)
        continue
    if len(files) > 1:
        say("FAIL", "%d budgets are named %s in Actual: rename all but one, or name its owner in .env"
                    % (len(files), name))
        continue
    file_id, owner = files[0]
    if owner == bot and not uid:
        say("FAIL", "the job made %s, and holds it until HOUSEHOLD_%s_USER names an account that has signed in to"
                    " Actual, to hand it over" % (name, owner_key))
    elif owner == bot and check:
        say("FAIL", "the job still owns %s: make household hands it to %s" % (name, user))
    elif owner == bot:
        # The job's own access is given next, in the same transaction, so
        # nothing sees the file without it.
        db.execute("UPDATE files SET owner = ? WHERE id = ?", (uid, file_id))
        say("SET", "handed %s to %s, who owns it now, as Actual's transfer of ownership would" % (name, user))
    grant(bot, "the job", file_id, name)
    if key == "JOINT":
        other_user, other = partner("B" if owner_key == "A" else "A")
        if other:
            grant(other, other_user, file_id, name)
        elif not again:
            print("note  %s is not open to the other partner, who has no account in Actual named in .env yet"
                  % name, flush=True)
db.commit()
sys.exit(4 if failed else 0)
PY
  # 4: the account and its session hold, and a budget does not.
  if (( new )) && (( rc == 0 || rc == 4 )); then
    if env_put "${ROOT}/.env" HOUSEHOLD_TOKEN "${HOUSEHOLD_TOKEN}"; then
      say SET "wrote the job's session token to .env as HOUSEHOLD_TOKEN"
    else
      say FAIL "could not write HOUSEHOLD_TOKEN to .env, so the next run makes the job another session"
      return 1
    fi
  fi
  (( rc == 4 )) && return 1
  return "${rc}"
}
if [[ "${command}" == identity ]]; then
  identity converge
  exit
fi

# What each command needs, as the job itself checks it, so that a missing
# value is named here without starting a container. Every command opens both
# budgets by name with the bot's token, which converge makes first when .env
# has none. Converge builds the rules, which name the accounts, the split and
# the settlement text. The mirror starts at the cut-over date, and first
# splits what the rules left whole on those accounts by that split. The rent
# book starts from the last statement and the reference on each payment. The
# bills need nothing more: the budgets they are read from default to the
# joint one, or A's. The job then checks each value's shape.
need=(HOUSEHOLD_A_NAME HOUSEHOLD_A_BUDGET HOUSEHOLD_B_NAME HOUSEHOLD_B_BUDGET)
[[ "${command}" == converge ]] || need+=(HOUSEHOLD_TOKEN)
case "${command}" in
  converge|check)
    need+=(HOUSEHOLD_SPLIT HOUSEHOLD_A_ACCOUNTS HOUSEHOLD_A_SETTLE_MATCH HOUSEHOLD_B_ACCOUNTS HOUSEHOLD_B_SETTLE_MATCH) ;;
  mirror) need+=(HOUSEHOLD_SINCE HOUSEHOLD_SPLIT HOUSEHOLD_A_ACCOUNTS HOUSEHOLD_B_ACCOUNTS) ;;
  rent) need+=(HOUSEHOLD_RENT_REFERENCE HOUSEHOLD_RENT_STATEMENT HOUSEHOLD_RENT_OWING HOUSEHOLD_RENT_WEEKLY) ;;
esac
missing=()
for var in "${need[@]}"; do
  [[ -n "${!var:-}" ]] || missing+=("${var}")
done
if (( ${#missing[@]} )); then
  section=3
  [[ "${command}" == rent ]] && section=13
  [[ "${command}" == bills ]] && section=14
  say FAIL "${command} needs ${missing[*]} in .env: docs/06-household.md, section ${section}, says where each comes from" >&2
  exit 2
fi
fetch=false
if [[ "${command}" == feeds || ( "${command}" =~ ^(mirror|rent|bills)$ && "${HOUSEHOLD_UP:-false}" == true ) ]]; then
  fetch=true
  if [[ -z "${HOUSEHOLD_A_UP_TOKEN:-}${HOUSEHOLD_B_UP_TOKEN:-}" ]]; then
    say FAIL "Up's feed needs HOUSEHOLD_A_UP_TOKEN or HOUSEHOLD_B_UP_TOKEN in .env: docs/06-household.md, section 11, says where each comes from" >&2
    exit 2
  fi
fi

# A stopped container keeps the last health it had, so its state is read first.
state="$(pm inspect -f '{{if .State.Running}}{{if .State.Health}}{{.State.Health.Status}}{{else}}running{{end}}{{else}}{{.State.Status}}{{end}}' personal-actual 2>/dev/null || true)"
if [[ "${state}" != healthy ]]; then
  say FAIL "personal-actual is ${state:-not there}, so the household job has nothing to reach: make up, and wait for it to be healthy" >&2
  exit 1
fi

# The job's account, session and access first, then the job, which reads the
# token converge may just have written.
if [[ "${command}" == converge || "${command}" == check ]]; then
  identity "${command}" || exit 1
fi

# The job's image and up-fetch's, built first if either is missing, as
# Compose built them.
images="$(COMPOSE_PROFILES="jobs" python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --format json |
  python3 -I -c 'import json, sys; s = json.load(sys.stdin)["services"]; print(s["household"]["image"], s["up-fetch"]["image"])')"
for image in ${images}; do
  pm image exists "localhost/${image}" || { build >&2; break; }
done

fetched=0
if [[ "${fetch}" == true ]]; then
  # host-prep.sh makes the feeds' tree. This makes it for an install from
  # before the feed, by the stack's account, which up-fetch writes as: root
  # would follow a link the account left there.
  feeds="${CONFIG_ROOT}/household/feeds"
  [[ -d "${feeds}" ]] || as_account install -d -m 0750 "${feeds}"
  # up-fetch is never pulled: its image is built here, by make household.
  stack_run up-fetch || fetched=$?
fi
# The calendar's folder, which the bills service serves read only, made by
# the stack's account for an install from before it, as host-prep.sh makes
# it for one after.
if [[ "${command}" == bills ]]; then
  calendar="${CONFIG_ROOT}/household/calendar"
  [[ -d "${calendar}" ]] || as_account install -d -m 0750 "${calendar}"
fi

args=("${command}" "$@")
[[ "${command}" == check ]] && args=(converge --check)
# No terminal, so the output is the same lines under make and under the
# timer.
ran=0
stack_run household "${args[@]}" || ran=$?
# A budget converge made, handed to its partner, whatever else failed.
if [[ "${command}" == converge ]]; then
  identity handover || (( ran )) || ran=1
fi
# The job's status first, then the fetch's: a fetch that failed fails the
# run, though the job's own work went on.
(( ran )) && exit "${ran}"
exit "${fetched}"
