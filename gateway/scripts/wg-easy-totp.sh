#!/usr/bin/env bash
# Turns on TOTP for wg-easy's admin account and gives the account a new random
# password, shown once on this terminal and kept nowhere here, both through
# wg-easy's own API (docs/decisions.md, wg-easy's admin account has its TOTP
# on). The key is shown here as a QR code for an authenticator app, and a code
# from the app is checked against it before anything changes.
#
#   make wg-easy-totp
#   ./scripts/wg-easy-totp.sh
#
# It runs wg-easy-config.sh first, since TOTP refuses that script's login, so
# that wg-easy agrees with .env before it can. It signs in with
# WG_ADMIN_PASSWORD, or asks for the account's password where that no longer
# opens it. WG_ADMIN_PASSWORD stays in .env as it is: it opens nothing
# afterwards, and make smoke fails while it, or the copy in gw-wg-easy's
# environment, does.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

usage() { sed -n '2,/^[^#]/p' "${ROOT}/scripts/${0##*/}" | sed '$d' | sed 's/^# \?//'; }

case "${1:-}" in
  "") ;;
  -h|--help) usage; exit 0 ;;
  *) echo "Unknown argument: $1" >&2; usage >&2; exit 1 ;;
esac

: "${WG_ADMIN_PASSWORD:?WG_ADMIN_PASSWORD must be set in .env}"
if [[ ! -t 0 || ! -t 1 ]]; then
  echo "This shows a key and a password once, and asks for a code, on a terminal, and this is not one, so nothing was changed. Run make wg-easy-totp from a terminal." | fmt -w 80 >&2
  exit 1
fi
for tool in curl python3 openssl; do
  command -v "${tool}" >/dev/null || { echo "${tool} is required." >&2; exit 1; }
done

API="${WG_EASY_API:-http://127.0.0.1:51821/api}"
say() { printf '%s\n' "$*" | fmt -w 80; }

# admin's state in wg-easy's database, read-only: "on" while a code has
# confirmed its key, "off" while none has, or why it could not be read. Role 1
# is roles.ADMIN, as wg-easy-config.sh reads it, and the database is opened as
# it opens it, through no link wg-easy put in its volume.
totp_state() {
  python3 -I -B - "${ROOT}/../tools" "$(volume_path gw_wg_easy 2>/dev/null)" <<'STATE'
import os, sqlite3, sys
sys.path.insert(0, sys.argv[1])
import nofollow
db = os.path.join(sys.argv[2], "wg-easy.db")
try:
    con = nofollow.sqlite(sys.argv[2], "wg-easy.db")
    row = con.execute("select totp_verified from users_table where username = 'admin' and role = 1").fetchone()
except sqlite3.Error as exc:
    print("could not read %s: %s" % (db, exc))
    sys.exit(1)
except OSError as exc:
    print("could not read %s: %s" % (db, exc.strerror))
    sys.exit(1)
print("absent" if row is None else "on" if row[0] else "off")
STATE
}

state="$(totp_state)" || { echo "wg-easy's database: ${state}" >&2; exit 1; }
case "${state}" in
  on)
    say "admin's TOTP is already on, so nothing was changed. wg-easy refuses this script's login to a TOTP account, so a new password is set at https://vpn.${DOMAIN}, under Account, Password. sudo make smoke says whether WG_ADMIN_PASSWORD, or the copy in gw-wg-easy's environment, still opens the account."
    exit 0 ;;
  absent)
    say "wg-easy has no administrator named admin, so nothing was changed. wg-easy-config.sh names the setup it lacks." >&2
    exit 1 ;;
esac

echo "wg-easy first agrees with .env, while its login still works:"
if ! WG_EASY_TOTP_NEXT=1 ./scripts/wg-easy-config.sh; then
  echo "" >&2
  say "wg-easy-config.sh could not bring wg-easy to .env, and TOTP would then refuse its login, so nothing else was changed. Fix what it names, then run make wg-easy-totp again." >&2
  exit 1
fi
echo ""

# JSON for a request, from the environment alone: neither a password nor a
# code reaches an argument, where every local account could read it from /proc.
body() {
  python3 -I -c 'import json, os, sys
print(json.dumps({k: os.environ[v] if v.startswith("WGT_") else v
                  for k, v in (pair.split("=", 1) for pair in sys.argv[1:])}))' "$@"
}

# call USER_PASSWORD PATH: a POST of stdin's JSON as admin, by Basic
# authentication, which wg-easy takes until a code confirms the key. The
# credential reaches curl on a file descriptor, escaped for its config syntax.
# Prints the body and then the status on a line of its own.
call() {
  local cred="admin:${1//\\/\\\\}"
  cred="${cred//\"/\\\"}"
  curl -sS --max-time 20 -X POST -H 'Content-Type: application/json' \
    --config <(printf 'user = "%s"\n' "${cred}") --data-binary @- -w '\n%{http_code}' "${API}/$2"
}

# opens PASSWORD: whether it opens admin's account by wg-easy's password login,
# which answers 401 to a wrong one, success to the right one while TOTP is off,
# and 400 to one under 12 characters, which its schema refuses and so no account
# holds (server/database/repositories/user/types.ts at 15.5.0). Its session is
# a cookie, dropped here, so asking leaves nothing behind.
opens() {
  local reply
  reply="$(WGT_PW="$1" python3 -I -c 'import json, os
print(json.dumps({"username": "admin", "password": os.environ["WGT_PW"], "remember": False}))' |
           curl -sS --max-time 20 -H 'Content-Type: application/json' --data-binary @- -w '\n%{http_code}' \
             "${API}/auth/password" 2>/dev/null)" || return 2
  [[ "${reply##*$'\n'}" == 200 ]] && [[ "${reply%$'\n'*}" == *'"success"'* ]] && return 0
  [[ "${reply##*$'\n'}" == 401 ]] && return 1
  [[ "${reply##*$'\n'}" == 400 && "${reply%$'\n'*}" == *'"Validation Error"'* ]] && return 1
  return 2
}

current="${WG_ADMIN_PASSWORD}"
opens "${current}"
rc=$?
tries=0
while (( rc != 0 )); do
  if (( rc == 2 )); then
    say "wg-easy's password login did not answer as expected on ${API}, so TOTP stays off and admin keeps its password. Is gw-wg-easy running?" >&2
    exit 1
  fi
  if (( tries == 0 )); then
    say "WG_ADMIN_PASSWORD does not open admin's account, so its password was changed since the install. Give the one it has now. It is read without an echo, and kept nowhere."
  else
    echo "That password does not open it."
  fi
  if (( tries == 3 )); then
    say "Three passwords did not open admin's account, so TOTP stays off and admin keeps its password." >&2
    exit 1
  fi
  read -r -s -p "admin's password: " current
  echo ""
  tries=$((tries + 1))
  opens "${current}"
  rc=$?
done

reply="$(body type=setup | call "${current}" me/totp)" || reply=$'\n000'
if [[ "${reply##*$'\n'}" != 200 ]]; then
  say "wg-easy did not make a key (HTTP ${reply##*$'\n'}), so TOTP stays off and admin keeps its password." >&2
  exit 1
fi
reply="${reply%$'\n'*}"
key="$(python3 -I -c 'import json, sys; print(json.load(sys.stdin)["key"])' <<<"${reply}" 2>/dev/null)"
uri="$(python3 -I -c 'import json, sys; print(json.load(sys.stdin)["uri"])' <<<"${reply}" 2>/dev/null)"
if [[ ! "${key}" =~ ^[A-Z2-7]+=*$ || "${uri}" != otpauth://totp/* ]]; then
  say "wg-easy answered with no key this script could read, so TOTP stays off and admin keeps its password." >&2
  exit 1
fi

say "Add this key to an authenticator app, from the QR code or as text. It is shown this once."
echo ""
# qrencode's own margin, four modules, the quiet zone ISO/IEC 18004 asks for:
# a terminal's dark background beyond it is no part of the code.
if command -v qrencode >/dev/null; then
  printf '%s' "${uri}" | qrencode -t ANSIUTF8
else
  echo "  (qrencode is not installed, which make reload installs, so the key is given as text alone)"
fi
echo ""
echo "  Key  $(sed -E 's/=+$//; s/(.{4})/\1 /g; s/ $//' <<<"${key}")"
echo "  wg-easy, admin, SHA-1, 6 digits, every 30 seconds"
echo ""

# Whether CODE is one the key gives now, a step before or a step after, as
# wg-easy checks it (otpauth's TOTP.validate with window 1, verifyTotp at
# 15.5.0, RFC 6238).
code_fits() {
  WGT_KEY="${key}" WGT_CODE="$1" python3 -I -c '
import base64, hashlib, hmac, os, struct, time
key = base64.b32decode(os.environ["WGT_KEY"] + "=" * (-len(os.environ["WGT_KEY"]) % 8))
def at(step):
    digest = hmac.new(key, struct.pack(">Q", step), hashlib.sha1).digest()
    offset = digest[-1] & 15
    return "%06d" % ((struct.unpack(">I", digest[offset:offset + 4])[0] & 0x7FFFFFFF) % 1000000)
now = int(time.time()) // 30
raise SystemExit(0 if os.environ["WGT_CODE"] in {at(now + d) for d in (-1, 0, 1)} else 1)'
}

code=""
for (( i = 0; i < 5; i++ )); do
  read -r -p "The code the app shows now: " code
  if [[ "${code}" =~ ^[0-9]{6}$ ]] && code_fits "${code}"; then break; fi
  code=""
  echo "Not a code this key gives now. Check the app's clock and the key."
done
if [[ -z "${code}" ]]; then
  say "No code matched the key, so TOTP stays off and admin keeps its password. Remove the entry from the app, then run make wg-easy-totp again." >&2
  exit 1
fi

new="$(openssl rand -base64 24)" || { say "openssl could not make a password, so TOTP stays off and admin keeps its password." >&2; exit 1; }
reply="$(WGT_OLD="${current}" WGT_NEW="${new}" body currentPassword=WGT_OLD newPassword=WGT_NEW confirmPassword=WGT_NEW |
         call "${current}" me/password)" || reply=$'\n000'
if [[ "${reply##*$'\n'}" != 200 ]]; then
  echo "wg-easy refused the new password (HTTP ${reply##*$'\n'}), so admin keeps its password and TOTP stays off." >&2
  exit 1
fi

cat <<SHOWN

admin's new password, shown this once:

  ${new}

SHOWN
say "Keep it in your password manager now, beside the key: nothing here holds it."

# The code is checked again by wg-easy itself, and a fresh one is asked for
# while it refuses: the one above may have aged out of its window meanwhile.
for (( i = 0; i < 3; i++ )); do
  reply="$(WGT_CODE="${code}" body type=create code=WGT_CODE | call "${new}" me/totp)" || reply=$'\n000'
  [[ "${reply##*$'\n'}" == 200 ]] && break
  if (( i < 2 )); then read -r -p "wg-easy did not take that code. The code the app shows now: " code; fi
done
if [[ "${reply##*$'\n'}" != 200 ]]; then
  echo "" >&2
  say "wg-easy did not confirm a code (HTTP ${reply##*$'\n'}), so TOTP is still off, and admin's password is the one above. Remove the entry from the app, then run make wg-easy-totp again, giving that password when it asks: it shows a new key." >&2
  exit 1
fi

echo ""
say "TOTP is on: admin signs in at https://vpn.${DOMAIN} with the password above and a code from the app. wg-easy-config.sh and make reload no longer sign in, and name any value to set by hand instead. WG_ADMIN_PASSWORD in .env opens nothing now and stays as it is."
