#!/usr/bin/env bash
# autobrr's one account, and the key the estate reads autobrr with:
#
#   the account  autobrr's onboarding makes it for whoever opens autobrr
#                first, while it holds none (internal/http/auth.go at
#                v1.94.0), so the stack makes it before autobrr first
#                serves anyone: AUTOBRR_USER, with AUTOBRR_PASSWORD, by
#                autobrrctl's create-user on a one-off that joins no
#                network, which reads the password from its standard input
#                when that is not a terminal (cmd/autobrrctl/main.go).
#                autobrr holds one account at most (internal/database/
#                user.go at v1.94.0), so one that exists is left alone,
#                its password with it, whatever .env holds.
#   the key      AUTOBRR_API_KEY, with filters:read, indexers:read,
#                feeds:read and releases:read and no more: make seeding
#                reads the first three, and Homarr's autobrr widget reads
#                its filters and release statistics (packages/integrations/
#                src/stats/providers/autobrr.ts at Homarr v2.17.1). autobrr
#                makes every key itself and shows it once (internal/api/
#                service.go), so a key that is empty, refused or short of a
#                scope is replaced by one made as the account through
#                autobrr's own API, named estate, and any older key named
#                estate is deleted.
#
#   sudo ./scripts/autobrr-account.sh        the account: make up, restart
#                                            and update run it before any
#                                            unit starts, as does the stack
#                                            step
#   sudo ./scripts/autobrr-account.sh --key  the key: the stack step runs it
#                                            once autobrr serves
#
# With the autobrr profile off it does nothing. The password reaches autobrr
# on a standard input or in a request body from inside this process, never
# an argument, and each request goes straight to the published port, past
# any proxy the environment names. Root: the stack is root's Podman.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

mode=account
case "${1:-}" in
  "") ;;
  --key) mode=key ;;
  *) echo "usage: scripts/autobrr-account.sh [--key]" >&2; exit 2 ;;
esac

profile_on autobrr || exit 0
# The published port from this host, which never crosses the forward chain.
api="http://${VM_MEDIA_HOST:?VM_MEDIA_HOST must be set in .env}:7474/api"

if [[ "${mode}" == account ]]; then
  if [[ -z "${AUTOBRR_USER:-}" || -z "${AUTOBRR_PASSWORD:-}" ]]; then
    echo "autobrr's account needs AUTOBRR_USER and AUTOBRR_PASSWORD in .env: ./scripts/setup.sh --only env generates the password." >&2
    exit 1
  fi
  # 503 with this answer once an account exists, 204 while none does
  # (canOnboard in internal/http/auth.go).
  state="$(curl -s --noproxy '*' -m 10 "${api}/auth/onboard" 2>/dev/null)" || state=""
  [[ "${state}" == *"already registered"* ]] && exit 0
  # Not serving, or serving its onboarding, which stops before the one-off
  # writes the account. Its unit starts it again, in the up that follows.
  if [[ -e "$(stack_unit_dir)/media-autobrr.container" ]]; then
    stack_down autobrr >/dev/null 2>&1 || true
  fi
  # The image's entrypoint is autobrr itself, so the one-off names its tool.
  if out="$(STACK_RUN_AS=media-autobrr-account stack_run -i --entrypoint /usr/local/bin/autobrrctl -- autobrr \
              --config /config create-user "${AUTOBRR_USER}" 2>&1 <<<"${AUTOBRR_PASSWORD}")"; then
    echo "made autobrr's account, ${AUTOBRR_USER}"
  elif [[ "${out}" != *"only 1 user account is supported"* ]]; then
    echo "autobrr's account was not made:" >&2
    printf '%s\n' "${out}" | sed 's/^/  /' >&2
    exit 1
  fi
  exit 0
fi

ENV_FILE="${ROOT}/.env" API="${api}" KEY="${AUTOBRR_API_KEY:-}" ACCOUNT="${AUTOBRR_USER:-}" \
  PASSWORD="${AUTOBRR_PASSWORD:-}" python3 -I - <<'PY'
import json, os, sys, urllib.error, urllib.request

env = os.environ
NAME = "estate"
# Each scope, with a read it alone allows (internal/http/filter.go,
# indexer.go, feed.go and release.go).
PROBES = (("filters:read", "/filters"), ("indexers:read", "/indexer"), ("feeds:read", "/feeds"),
          ("releases:read", "/release/stats"))
SCOPES = [scope for scope, _ in PROBES]
LISTED = ", ".join(SCOPES[:-1]) + " and " + SCOPES[-1]
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


class Stop(Exception):
    """A failure, with what to do about it."""


def say(tag, text):
    print("%-5s %s" % (tag, text), flush=True)


def call(method, path, body=None, headers=None):
    request = urllib.request.Request(env["API"] + path, method=method, headers=dict(headers or {}),
                                     data=None if body is None else json.dumps(body).encode())
    if body is not None:
        request.add_header("Content-Type", "application/json")
    with OPENER.open(request, timeout=30) as response:
        raw = response.read()
        return response, (json.loads(raw) if raw.strip() else None)


def write_env(key, value):
    # In place, so the file keeps its owner and mode.
    path = env["ENV_FILE"]
    with open(path) as f:
        lines = f.read().splitlines()
    for n, line in enumerate(lines):
        if line.startswith(key + "="):
            lines[n] = "%s=%s" % (key, value)
            break
    else:
        lines.append("%s=%s" % (key, value))
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")


def lacking(key):
    """The scopes the key lacks, or None where autobrr knows no such key."""
    short = []
    for scope, path in PROBES:
        try:
            call("GET", path, headers={"X-API-Token": key})
        except urllib.error.HTTPError as exc:
            if exc.code == 401:
                return None
            if exc.code != 403:
                raise
            short.append(scope)
    return short


def sign_in(why):
    try:
        response, _ = call("POST", "/auth/login", {"username": env["ACCOUNT"], "password": env["PASSWORD"]})
    except urllib.error.HTTPError as exc:
        if exc.code == 403:
            say("note", "%s, and autobrr refused AUTOBRR_USER with AUTOBRR_PASSWORD, as it does where its password"
                " was changed in autobrr, so no key was made: put that account's own in .env and make reload, or"
                " make a key in autobrr's Settings, API keys with %s and put it in AUTOBRR_API_KEY" % (why, LISTED))
            return None
        if exc.code == 429:
            raise Stop("autobrr refuses sign-ins from this host for now, after failed ones: make reload again in %s"
                       " seconds" % exc.headers.get("Retry-After", "a few hundred"))
        raise
    cookies = [c.split(";", 1)[0] for c in response.headers.get_all("Set-Cookie") or []
               if c.startswith("autobrr_user_session=")]
    if not cookies:
        raise Stop("autobrr signed AUTOBRR_USER in without a session cookie")
    return {"Cookie": cookies[0]}


def converge():
    key = env["KEY"]
    short = lacking(key) if key else None
    if key and short == []:
        say("OK", "AUTOBRR_API_KEY is accepted, with %s" % LISTED)
        return
    why = ("AUTOBRR_API_KEY is empty" if not key else "autobrr knows no key AUTOBRR_API_KEY" if short is None
           else "AUTOBRR_API_KEY lacks " + " and ".join(short))
    if not (env["ACCOUNT"] and env["PASSWORD"]):
        raise Stop("%s, and AUTOBRR_USER or AUTOBRR_PASSWORD is empty, so no key can be made:"
                   " ./scripts/setup.sh --only env generates the password" % why)
    session = sign_in(why)
    if session is None:
        return
    try:
        _, made = call("POST", "/keys", {"name": NAME, "scopes": SCOPES}, session)
        if not isinstance(made, dict) or not made.get("key"):
            raise Stop("autobrr made no key when asked")
        write_env("AUTOBRR_API_KEY", made["key"])
        say("SET", "AUTOBRR_API_KEY in .env, autobrr's key %s with %s, as %s" % (NAME, LISTED, why))
        _, keys = call("GET", "/keys", headers=session)
        # By id, which Store returns (internal/database/api.go): never the key
        # just made, and none at all without one.
        new = made.get("id")
        older = [k for k in keys or [] if isinstance(new, int) and isinstance(k.get("id"), int)
                 and k.get("name") == NAME and k["id"] != new]
        for k in older:
            call("DELETE", "/keys/%d" % k["id"], headers=session)
        if older:
            say("SET", "deleted %d older key(s) named %s" % (len(older), NAME))
        # Short of a scope, the key it replaced exists, and was made by hand
        # unless one of those was it.
        if short and lacking(key) is not None:
            say("note", "the key AUTOBRR_API_KEY held before still works: delete it in autobrr's Settings, API keys")
    finally:
        try:
            call("POST", "/auth/logout", headers=session)
        except (urllib.error.URLError, OSError):
            pass


failed = False
try:
    converge()
except urllib.error.HTTPError as exc:
    failed = True
    say("FAIL", "autobrr answered HTTP %d to %s" % (exc.code, exc.url.replace(env["API"], "")))
except (urllib.error.URLError, OSError, ValueError, KeyError) as exc:
    failed = True
    say("FAIL", "autobrr's API could not be used: %s" % exc)
except Stop as exc:
    failed = True
    say("FAIL", str(exc))
sys.exit(1 if failed else 0)
PY
