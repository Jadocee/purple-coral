#!/usr/bin/env bash
# Gives akadmin, the superuser Authentik's bootstrap made from
# AUTHENTIK_BOOTSTRAP_PASSWORD, a new random password, shown once on this
# terminal and kept nowhere here. Then it puts a new random value in .env's
# AUTHENTIK_BOOTSTRAP_PASSWORD, one that opens nothing, so no copy of a
# password that works stays in .env or the worker's environment
# (docs/decisions.md, akadmin's password is changed by command, shown once).
#
#   make authentik-password
#   ./scripts/authentik-password.sh [--check]
#
# Each run replaces the password the last one showed. Run it after the
# install, before akadmin's first sign-in, and akadmin's password is never one
# that .env held. Authentik reads that line again only while no account is
# named akadmin, so the command changes nothing while none is.
#
# --check changes nothing, and needs no terminal. It exits 1 while
# AUTHENTIK_BOOTSTRAP_PASSWORD, as .env holds it or as the worker's
# environment does, opens an active akadmin, 2 when that cannot be told, and
# 0 otherwise. sudo make smoke runs it.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

usage() { sed -n '2,/^[^#]/p' "$0" | sed '$d' | sed 's/^# \?//'; }

check=0
case "${1:-}" in
  "") ;;
  --check) check=1 ;;
  -h|--help) usage; exit 0 ;;
  *) echo "Unknown argument: $1" >&2; usage >&2; exit 1 ;;
esac

# Bounded as invite.sh bounds its call, and for the same reasons. A password
# reaches the worker through podman exec's environment, never an argument,
# where every local account could read it from /proc while podman ran. The
# result is the last line ak shell prints after "<key>=".
ak_run() {
  ( timeout -k 10 200 podman exec -e AK_PASSWORD gw-authentik-worker \
      timeout -k 5 180 ak shell -c "$2" </dev/null 2>/dev/null |
    sed -n "s/^$1=//p" | tail -n1 ) 2>/dev/null
}

# A comparison alone: User.check_password writes only to upgrade a correct
# password's hash, and counts no failed attempt, which the password stage
# alone counts (authentik/core/models.py and authentik/stages/password at
# 2026.11.1). A password locked after failed sign-ins still counts as opening
# akadmin, as the next unlock lets it in.
CHECK_PY="$(cat <<'PY'
import os
from authentik.core.models import User

user = User.objects.filter(username="akadmin").first()
if user is None:
    print("CHECK=absent")
elif not user.is_active:
    print("CHECK=inactive")
else:
    copies = {}
    for name, value in (("env", os.environ.get("AK_PASSWORD", "")),
                        ("worker", os.environ.get("AUTHENTIK_BOOTSTRAP_PASSWORD", ""))):
        if value:
            copies.setdefault(value, []).append(name)
    opened = [n for value, names in copies.items() if user.check_password(value) for n in names]
    print("CHECK=%s" % (",".join(opened) or "closed"))
PY
)"

if (( check )); then
  result="$(AK_PASSWORD="${AUTHENTIK_BOOTSTRAP_PASSWORD:-}" ak_run CHECK "${CHECK_PY}")"
  case "${result}" in
    absent) echo "No account is named akadmin, so no bootstrap password opens one."; exit 0 ;;
    inactive) echo "akadmin is deactivated, so no password opens it."; exit 0 ;;
    closed) echo "Neither AUTHENTIK_BOOTSTRAP_PASSWORD in .env nor the copy in the worker's environment opens akadmin."; exit 0 ;;
    env|worker|env,worker)
      case "${result}" in
        env) who="AUTHENTIK_BOOTSTRAP_PASSWORD in .env" ;;
        worker) who="The copy of AUTHENTIK_BOOTSTRAP_PASSWORD in the worker's environment, which Dozzle and Vector can read," ;;
        *) who="AUTHENTIK_BOOTSTRAP_PASSWORD, in .env and in the worker's environment, which Dozzle and Vector can read," ;;
      esac
      echo "${who} opens akadmin, Authentik's superuser. make authentik-password, on a terminal, gives akadmin a password kept nowhere here." | fmt -w 80
      exit 1 ;;
    *) echo "Could not tell whether AUTHENTIK_BOOTSTRAP_PASSWORD opens akadmin: gw-authentik-worker is down, or ak shell failed." | fmt -w 80
       exit 2 ;;
  esac
fi

if [[ ! -t 1 ]]; then
  echo "akadmin's new password is shown once, on a terminal, and this output is not one, so nothing was changed. Run make authentik-password from a terminal." | fmt -w 80 >&2
  exit 1
fi

if ! new="$(openssl rand -base64 24)" || ! dead="$(openssl rand -base64 24)"; then
  echo "openssl could not make a password, so nothing was changed." >&2
  exit 1
fi

# PasswordDevice holds each password from 2026.11.0, and User.set_password
# raises (authentik/stages/password/models.py and authentik/core/models.py at
# 2026.11.1). Setting one keeps a lock already on the device, and the admin
# interface has no unlock, so it is lifted here as the API's unlock lifts it,
# with the same event (authentik/stages/password/api.py): the password the
# failed sign-ins were guessing is gone.
PASSWORD_PY="$(cat <<'PY'
import os
from django.db import transaction
from authentik.core.models import User
from authentik.events.models import Event, EventAction
from authentik.stages.password.models import PasswordDevice

user = User.objects.filter(username="akadmin").first()
if user is None:
    print("PASSWORD=absent")
else:
    password = os.environ["AK_PASSWORD"]
    with transaction.atomic():
        PasswordDevice.set_password(user, password)
        unlocked = PasswordDevice.objects.filter(user=user, locked_at__isnull=False).update(
            failed_attempts=0, locked_at=None)
    user = User.objects.get(pk=user.pk)
    if unlocked:
        Event.new(EventAction.AUTHENTICATOR_UNLOCKED, affected_user=user,
                  authenticator=PasswordDevice.objects.get(user=user)).save()
    if not user.check_password(password):
        print("PASSWORD=unchanged")
    else:
        print("PASSWORD=%s|%s" % ("active" if user.is_active else "inactive",
                                  "unlocked" if unlocked else "open"))
PY
)"

result="$(AK_PASSWORD="${new}" ak_run PASSWORD "${PASSWORD_PY}")"
case "${result}" in
  "")
    echo "Could not tell whether akadmin's password changed: gw-authentik-worker is down, or ak shell failed. .env is left as it is. Run make authentik-password again once the worker is up: each run sets a password of its own." | fmt -w 80 >&2
    exit 1 ;;
  absent)
    echo "No account is named akadmin, so there is no password to change, and .env is left as it is. Authentik's events blueprint makes akadmin again with AUTHENTIK_BOOTSTRAP_PASSWORD on an upgrade that changes it, so deactivate akadmin rather than delete or rename it (docs/decisions.md, akadmin comes from the bootstrap password, and is deactivated, never deleted)." | fmt -w 80 >&2
    exit 1 ;;
  unchanged)
    echo "Authentik did not take the new password, so akadmin keeps the one it had, and .env is left as it is." >&2
    exit 1 ;;
esac
IFS='|' read -r state lock <<<"${result}"

cat <<SHOWN
akadmin's new password, shown this once:

  ${new}

SHOWN
echo "Keep it in your password manager now: nothing here holds it. It signs in at https://auth.${DOMAIN}/ with akadmin's second factor, or enrols one at the first sign-in." | fmt -w 80
if [[ "${state}" == inactive ]]; then
  echo ""
  echo "akadmin is deactivated, and stays so: it opens nothing until it is activated again under Directory, Users." | fmt -w 80
fi
if [[ "${lock}" == unlocked ]]; then
  echo ""
  echo "Authentik had locked akadmin's password after failed sign-ins. The password they were guessing is gone, so the lock went with it, and Events, Logs records both." | fmt -w 80
fi

if ! why="$(env_put .env AUTHENTIK_BOOTSTRAP_PASSWORD "${dead}" 2>&1)"; then
  echo "" >&2
  echo "akadmin has the password above, but .env could not be written: $(tail -n 1 <<<"${why}"). AUTHENTIK_BOOTSTRAP_PASSWORD holds the value it held, which no longer opens akadmin. Put a new value there, the output of openssl rand -base64 24." | fmt -w 80 >&2
  exit 1
fi
echo ""
echo "AUTHENTIK_BOOTSTRAP_PASSWORD in .env is now a random value that opens nothing. The worker's environment keeps the one before, which opens nothing either, until make reload recreates it." | fmt -w 80
