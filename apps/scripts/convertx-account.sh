#!/usr/bin/env bash
# ConvertX's one account. Nobody needs it to convert, as each browser the
# gateway lets in is given an identity of its own, but ConvertX gives its
# first account to whoever opens /setup first, while it holds none, and with
# ACCOUNT_REGISTRATION false refuses every one after (src/pages/user.tsx at
# v0.20.0). It has no command that makes one, and makes its database as it
# starts, so this makes the account the moment ConvertX serves:
# CONVERTX_EMAIL, with CONVERTX_PASSWORD, by the same form its first visitor
# would send. An account that exists is left alone, its password with it,
# whatever .env holds: smoke.sh says when the two differ.
#
#   ./scripts/convertx-account.sh   make up, make update, make restart and
#                                   setup's stack step run it once the stack
#                                   is up
#
# With the profile convert off it does nothing. The password reaches ConvertX
# in a request body from inside this process, never an argument, and goes
# straight to the published port, past any proxy the environment names.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

profile_on convert || exit 0
if [[ -z "${CONVERTX_EMAIL:-}" || -z "${CONVERTX_PASSWORD:-}" ]]; then
  echo "ConvertX's account needs CONVERTX_EMAIL and CONVERTX_PASSWORD in .env: ./scripts/setup.sh --only env sets both." >&2
  exit 1
fi

URL="http://${VM_APPS_HOST:?VM_APPS_HOST must be set in .env}:8085" EMAIL="${CONVERTX_EMAIL}" \
  PASSWORD="${CONVERTX_PASSWORD}" python3 -I - <<'PY'
import os, sys, time, urllib.error, urllib.parse, urllib.request

env = os.environ


class Keep(urllib.request.HTTPRedirectHandler):
    """Reads each redirect as an answer, without following it."""

    def redirect_request(self, *args, **kwargs):
        return None


opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), Keep)


def visit(method, path, form=None):
    """The status ConvertX answers with, and the path it redirects to, if any."""
    data = None if form is None else urllib.parse.urlencode(form).encode()
    request = urllib.request.Request(env["URL"] + path, data=data, method=method)
    try:
        with opener.open(request, timeout=30) as response:
            return response.status, ""
    except urllib.error.HTTPError as exc:
        if 300 <= exc.code < 400:
            return exc.code, urllib.parse.urlsplit(exc.headers.get("Location") or "").path
        raise


def fail(text):
    print("ConvertX's account was not made: " + text, file=sys.stderr)
    sys.exit(1)


# /setup answers its form while ConvertX holds no account, and sends the
# visitor to /login once it does (src/pages/user.tsx at v0.20.0). The stack
# has waited for it to answer its health check, and a restart is given a
# minute.
deadline = time.monotonic() + 60
while True:
    try:
        code, where = visit("GET", "/setup")
        break
    except urllib.error.HTTPError as exc:
        fail("ConvertX answered /setup with HTTP %d" % exc.code)
    except (urllib.error.URLError, OSError) as exc:
        if time.monotonic() > deadline:
            fail("ConvertX did not answer at %s: %s" % (env["URL"], getattr(exc, "reason", exc)))
        time.sleep(3)
if where.endswith("/login"):
    sys.exit(0)
if code != 200 or where:
    fail("ConvertX answered /setup with %d%s, neither its form nor its sign-in"
         % (code, " to " + where if where else ""))
try:
    code, where = visit("POST", "/register", {"email": env["EMAIL"], "password": env["PASSWORD"]})
except urllib.error.HTTPError as exc:
    fail("ConvertX answered HTTP %d to the account" % exc.code)
except (urllib.error.URLError, OSError) as exc:
    fail("ConvertX could not be reached: %s" % getattr(exc, "reason", exc))
# Its new account signed in, and sent home. Anyone else's, made a moment
# before, sends this one to sign in instead.
if code == 302 and where.endswith("/"):
    print("made ConvertX's account, %s" % env["EMAIL"])
elif where.endswith("/login"):
    fail("ConvertX took another account a moment before, from whoever opened it first: put that account's"
         " address and password in .env, and smoke.sh then signs in with them")
else:
    fail("ConvertX answered %d%s" % (code, " to " + where if where else ""))
PY
