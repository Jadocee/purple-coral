#!/usr/bin/env bash
# Audiobookshelf, ready without a first visit, and signed in to through
# Authentik:
#
#   its account   until it has a root account, Audiobookshelf's /init makes
#                 one for whoever asks first (server/Server.js at v3.0.1).
#                 So the stack makes it before Audiobookshelf first serves
#                 anyone, on a one-off that publishes no port: the account
#                 AUDIOBOOKSHELF_ADMIN_USER, with AUDIOBOOKSHELF_ADMIN_PASSWORD,
#                 which reaches it in a request body from inside the one-off,
#                 by its standard input. A database with a root account is
#                 left alone, its account with it, whatever .env holds.
#   the rest      through its API, signed in as that account: with
#                 AUDIOBOOKSHELF_SSO_CLIENT_SECRET set, Authentik's OpenID
#                 client, which makes each household member's account at
#                 their first sign-in, with the role their groups give, and
#                 its own sign-in alone without. Covers and details kept
#                 under /metadata, as the books folder is read-only to it,
#                 and a Books library over Bookshelf's root, scanned, while
#                 it has no library at all. Sign-in is tested by following
#                 its button to its first redirect, as a browser would.
#
#   sudo ./scripts/audiobookshelf.sh --init    its account: make up, restart
#                                              and update run it before any
#                                              unit starts, as does the
#                                              stack step
#   sudo ./scripts/audiobookshelf.sh           the rest: make audiobooks, and
#                                              the audiobooks step
#   sudo ./scripts/audiobookshelf.sh --check   the rest compared, nothing
#                                              changed: make smoke
#
# With the audiobooks profile off it does nothing. Each request goes straight
# to the published port, past any proxy the environment names. Root: the
# stack is root's Podman.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

mode=converge
case "${1:-}" in
  "") ;;
  --init) mode=init ;;
  --check) mode=check ;;
  *) echo "usage: scripts/audiobookshelf.sh [--init|--check]" >&2; exit 2 ;;
esac

profile_on audiobooks || exit 0

if [[ -z "${AUDIOBOOKSHELF_ADMIN_USER:-}" || -z "${AUDIOBOOKSHELF_ADMIN_PASSWORD:-}" ]]; then
  echo "Audiobookshelf's account needs AUDIOBOOKSHELF_ADMIN_USER and AUDIOBOOKSHELF_ADMIN_PASSWORD in .env: ./scripts/setup.sh --only env generates the password." >&2
  exit 1
fi

if [[ "${mode}" == init ]]; then
  # Whether the database Audiobookshelf's unit would start on has a root
  # account, read by the image's own node (node:sqlite) in a container with
  # no network, as Audiobookshelf's user: "absent" without a database. It
  # keeps a rollback journal, which a reader needs no write to, so the
  # folder is mounted read-only.
  image="$(stack_image audiobookshelf)"
  # The image could not be had, or the profile was turned on by hand with no
  # make reload since, whose host step makes the folder.
  if ! pm image exists "${image}" || [[ ! -d "${CONFIG_ROOT}/audiobookshelf/config" ]]; then
    echo "Audiobookshelf is not on this host yet, as its image ${image} or ${CONFIG_ROOT}/audiobookshelf/config is missing: make reload builds the one, makes the other and gives Audiobookshelf its account before it serves" >&2
    exit 1
  fi
  # shellcheck disable=SC2016  # JavaScript, not the shell's
  state="$(pm run --rm --quiet --pull never --network none --user "${PUID}:${PGID}" --entrypoint node \
    --mount "type=bind,src=${CONFIG_ROOT}/audiobookshelf/config,dst=/config,ro=true" "${image}" -e '
      const path = "/config/absdatabase.sqlite";
      try { require("node:fs").statSync(path); } catch (e) { if (e.code === "ENOENT") { console.log("absent"); process.exit(0); } throw e; }
      const { DatabaseSync } = require("node:sqlite");
      const db = new DatabaseSync(path, { readOnly: true, timeout: 5000 });
      let row = null;
      try { row = db.prepare("SELECT 1 AS found FROM users WHERE type = ? LIMIT 1").get("root"); } catch (e) { if (!/no such table/.test(e.message)) throw e; }
      console.log(row ? "done" : "open");' 2>&1)" || {
    echo "whether ${CONFIG_ROOT}/audiobookshelf/config/absdatabase.sqlite has a root account could not be read, so Audiobookshelf is left as it is:" >&2
    printf '%s\n' "${state}" | sed 's/^/  /' >&2
    exit 1
  }
  case "${state}" in
    done) exit 0 ;;
    absent|open) ;;
    *) echo "whether ${CONFIG_ROOT}/audiobookshelf/config/absdatabase.sqlite has a root account read as '${state}', so Audiobookshelf is left as it is" >&2
       exit 1 ;;
  esac

  init_undo() {
    pm rm -f media-audiobookshelf-init >/dev/null 2>&1 || true
    if [[ "$1" == true ]]; then stack_up audiobookshelf >/dev/null 2>&1 || true; fi
  }
  was=false
  [[ "$(pm inspect -f '{{.State.Running}}' media-audiobookshelf 2>/dev/null)" == true ]] && was=true
  # shellcheck disable=SC2064  # whether it ran before this stopped it
  trap "init_undo ${was}" EXIT
  echo "      making Audiobookshelf's account on a one-off that publishes nothing"
  if [[ -e "$(stack_unit_dir)/media-audiobookshelf.container" ]]; then
    out="$(stack_down audiobookshelf 2>&1)" || { printf '%s\n' "${out}" >&2; exit 1; }
  fi
  out="$(STACK_RUN_AS=media-audiobookshelf-init stack_run -d -- audiobookshelf 2>&1)" || { printf '%s\n' "${out}" >&2; exit 1; }
  live='fetch("http://127.0.0.1:13378/healthcheck").then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))'
  for _ in $(seq 1 90); do
    pm exec media-audiobookshelf-init node -e "${live}" >/dev/null 2>&1 && break
    sleep 2
  done
  if ! pm exec media-audiobookshelf-init node -e "${live}" >/dev/null 2>&1; then
    echo "FAIL  the one-off Audiobookshelf did not answer /healthcheck within three minutes. Its last lines:" >&2
    pm logs --tail 20 media-audiobookshelf-init 2>&1 | sed 's/^/      /' >&2
    exit 1
  fi
  # The account's name and password, on the one-off's standard input.
  # shellcheck disable=SC2016  # JavaScript, not the shell's
  if ! out="$(ACCOUNT="${AUDIOBOOKSHELF_ADMIN_USER}" PASSWORD="${AUDIOBOOKSHELF_ADMIN_PASSWORD}" python3 -I -c '
import json, os
print(json.dumps({"newRoot": {"username": os.environ["ACCOUNT"], "password": os.environ["PASSWORD"]}}))' |
      pm exec -i media-audiobookshelf-init node --input-type=module -e '
        import { readFileSync } from "node:fs";
        const body = readFileSync(0, "utf8");
        const base = "http://127.0.0.1:13378";
        const status = await (await fetch(`${base}/status`)).json();
        if (status.isInit) { console.log("already done"); process.exit(0); }
        const response = await fetch(`${base}/init`, { method: "POST", headers: { "Content-Type": "application/json" }, body });
        if (!response.ok) {
          console.log(`HTTP ${response.status}: ${(await response.text()).slice(0, 200) || "no reason given"}`);
          process.exit(1);
        }
        console.log("done");' 2>&1)"; then
    echo "FAIL  Audiobookshelf refused its account: ${out}" >&2
    exit 1
  fi
  case "${out}" in
    done) echo "SET   Audiobookshelf's root account, ${AUDIOBOOKSHELF_ADMIN_USER}" ;;
    "already done") ;;
    *) echo "FAIL  Audiobookshelf's /init answered: ${out}" >&2; exit 1 ;;
  esac
  pm stop media-audiobookshelf-init >/dev/null
  for _ in $(seq 1 30); do
    pm container exists media-audiobookshelf-init || break
    sleep 1
  done
  # Started by its unit, which the stack step installs after this on a first
  # install, and waits for its health then.
  if [[ -e "$(stack_unit_dir)/media-audiobookshelf.container" ]]; then
    out="$(stack_up audiobookshelf 2>&1)" || { printf '%s\n' "${out}" >&2; exit 1; }
  fi
  trap - EXIT
  exit 0
fi

MODE="${mode}" BASE="http://${VM_MEDIA_HOST:?VM_MEDIA_HOST must be set in .env}:13378" \
  DOMAIN="${DOMAIN:?DOMAIN must be set in .env}" ACCOUNT="${AUDIOBOOKSHELF_ADMIN_USER}" \
  PASSWORD="${AUDIOBOOKSHELF_ADMIN_PASSWORD}" CLIENT_ID="${AUDIOBOOKSHELF_SSO_CLIENT_ID:-audiobookshelf}" \
  SECRET="${AUDIOBOOKSHELF_SSO_CLIENT_SECRET:-}" python3 -I - <<'PY'
import json, os, sys, urllib.error, urllib.parse, urllib.request

env = os.environ
CHECK = env["MODE"] == "check"
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))
failed = False
session = {}


class Stop(Exception):
    """A failure that ends the run, with what to do about it."""


class Unfollowed(urllib.request.HTTPRedirectHandler):
    """A redirect handed back, not followed."""

    def redirect_request(self, *args, **kwargs):
        return None


def say(tag, text):
    global failed
    failed = failed or tag == "FAIL"
    print("%-5s %s" % (tag, text), flush=True)


def call(method, path, body=None, headers=None):
    request = urllib.request.Request(env["BASE"] + path, method=method,
                                     headers={"Accept": "application/json", **(headers or {})},
                                     data=None if body is None else json.dumps(body).encode())
    if body is not None:
        request.add_header("Content-Type", "application/json")
    if session.get("access"):
        request.add_header("Authorization", "Bearer " + session["access"])
    with OPENER.open(request, timeout=60) as response:
        raw = response.read()
    try:
        return json.loads(raw) if raw.strip() else None
    except ValueError:
        return None


# Authentik's endpoints for the application access.yaml declares, slug
# audiobookshelf, each given, as Audiobookshelf reads no discovery document.
# Its own sign-in stays on beside it: this signs in with it, and the operator
# keeps a way in while Authentik is down.
AUTHENTIK = "https://auth.%s/application/o/" % env["DOMAIN"]
if env["SECRET"]:
    WANT = {
        "authActiveAuthMethods": ["local", "openid"],
        "authOpenIDIssuerURL": AUTHENTIK + "audiobookshelf/",
        "authOpenIDAuthorizationURL": AUTHENTIK + "authorize/",
        "authOpenIDTokenURL": AUTHENTIK + "token/",
        "authOpenIDUserInfoURL": AUTHENTIK + "userinfo/",
        "authOpenIDJwksURL": AUTHENTIK + "audiobookshelf/jwks/",
        "authOpenIDLogoutURL": AUTHENTIK + "audiobookshelf/end-session/",
        "authOpenIDClientID": env["CLIENT_ID"],
        "authOpenIDClientSecret": env["SECRET"],
        "authOpenIDTokenSigningAlgorithm": "RS256",
        "authOpenIDButtonText": "Sign in with Authentik",
        "authOpenIDAutoLaunch": False,
        # Each account is made at its first sign-in, matched after that by
        # Authentik's subject alone, never by a name or an address someone
        # could take. Its role is audiobookshelf_role's, which access.yaml
        # gives by group, and an account given none is turned away.
        "authOpenIDAutoRegister": True,
        "authOpenIDMatchExistingBy": None,
        "authOpenIDGroupClaim": "audiobookshelf_role",
        "authOpenIDAdvancedPermsClaim": None,
        # The phone apps' return, which Audiobookshelf allows by name.
        "authOpenIDMobileRedirectURIs": ["audiobookshelf://oauth"],
        # Unset, the return address it gives Authentik starts "undefined".
        "authOpenIDSubfolderForRedirectURLs": "",
    }
else:
    WANT = {"authActiveAuthMethods": ["local"], "authOpenIDClientSecret": None}
OPENID_KEYS = sorted(k for k in WANT if k.startswith("authOpenID"))


def differs(have):
    out = []
    for key, value in WANT.items():
        held = have.get(key)
        if key == "authActiveAuthMethods":
            held, value = sorted(held or []), sorted(value)
        elif key != "authOpenIDSubfolderForRedirectURLs" and held == "":
            held = None
        if held != value:
            out.append(key)
    return out


def sign_in():
    try:
        answer = call("POST", "/login", {"username": env["ACCOUNT"], "password": env["PASSWORD"]},
                      {"x-return-tokens": "true"}) or {}
    except urllib.error.HTTPError as exc:
        if exc.code == 401:
            raise Stop("Audiobookshelf refused AUDIOBOOKSHELF_ADMIN_USER with AUDIOBOOKSHELF_ADMIN_PASSWORD: the account"
                       " keeps the password it was made with, or was last given in Audiobookshelf's users page")
        if exc.code == 429:
            raise Stop("Audiobookshelf is turning sign-ins away, as more than ten failed in ten minutes: try again later")
        raise
    user = answer.get("user") or {}
    session.update(access=user.get("accessToken"), refresh=user.get("refreshToken"))
    if user.get("type") not in ("root", "admin"):
        raise Stop("AUDIOBOOKSHELF_ADMIN_USER is a %s in Audiobookshelf, not its root account or an administrator"
                   % (user.get("type") or "user"))
    return answer.get("serverSettings") or {}


def auth():
    """Whether sign-in is now as the stack gives it."""
    have = call("GET", "/api/auth-settings") or {}
    wrong = differs(have)
    if not wrong:
        say("OK", "Audiobookshelf signs in %s" % (
            "through Authentik's client, beside its own accounts" if env["SECRET"] else "with its own accounts alone"))
        return True
    if CHECK:
        say("FAIL", "Audiobookshelf's sign-in differs from what the stack gives it: %s: make audiobooks"
            % ", ".join(wrong))
        return False
    # Audiobookshelf builds its OpenID client when the method is turned on
    # and keeps it until it is turned off (server/auth/OidcAuthStrategy.js
    # at v3.0.1), so a setting changed while it is on is stored but not used.
    # Turned off first, the client is built again from what is stored.
    if "openid" in (have.get("authActiveAuthMethods") or []) and any(k in OPENID_KEYS for k in wrong):
        call("PATCH", "/api/auth-settings", {"authActiveAuthMethods": ["local"]})
    call("PATCH", "/api/auth-settings", WANT)
    kept = differs(call("GET", "/api/auth-settings") or {})
    if kept:
        say("FAIL", "Audiobookshelf kept its own value for %s, refusing the stack's" % ", ".join(kept))
        return False
    say("SET", "Audiobookshelf's sign-in: %s" % ", ".join(wrong))
    return True


def button():
    """Its Authentik button, followed as a browser at the gateway would: to
    Authentik's authorize endpoint, asking to return to the one address the
    client allows for the web, with this client's ID."""
    host = "audiobooks." + env["DOMAIN"]
    request = urllib.request.Request(env["BASE"] + "/auth/openid?callback=%2Flogin",
                                     headers={"Host": host, "X-Forwarded-Proto": "https"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), Unfollowed())
    try:
        with opener.open(request, timeout=60) as response:
            say("FAIL", "Audiobookshelf's Authentik button answered %d, not a redirect to Authentik" % response.status)
            return
    except urllib.error.HTTPError as exc:
        where = exc.headers.get("Location") or ""
        if exc.code not in (301, 302, 303, 307, 308):
            say("FAIL", "Audiobookshelf's Authentik button answered %d: is its OpenID client valid?" % exc.code)
            return
    target = urllib.parse.urlsplit(where)
    query = urllib.parse.parse_qs(target.query)
    wrong = []
    if "%s://%s%s" % (target.scheme, target.netloc, target.path) != WANT["authOpenIDAuthorizationURL"]:
        wrong.append("leads to %s://%s%s" % (target.scheme, target.netloc, target.path))
    if query.get("redirect_uri") != ["https://%s/auth/openid/callback" % host]:
        wrong.append("asks to return to %s" % ", ".join(query.get("redirect_uri") or ["nowhere"]))
    if query.get("client_id") != [WANT["authOpenIDClientID"]]:
        wrong.append("names the client %s" % ", ".join(query.get("client_id") or ["none"]))
    if wrong:
        say("FAIL", "Audiobookshelf's Authentik button " + "; ".join(wrong))
    else:
        say("OK", "Audiobookshelf's Authentik button leads to Authentik, to return to https://%s/auth/openid/callback"
            % host)


def storage(settings):
    """Covers and details under /metadata, never beside each book, which
    Audiobookshelf may not write."""
    wrong = sorted(k for k in ("storeCoverWithItem", "storeMetadataWithItem") if settings.get(k) is not False)
    if not wrong:
        say("OK", "Audiobookshelf keeps covers and details under /metadata")
    elif CHECK:
        say("FAIL", "Audiobookshelf would write %s beside each book, in a folder it may not write: make audiobooks"
            % " and ".join(wrong))
    else:
        call("PATCH", "/api/settings", {k: False for k in wrong})
        say("SET", "Audiobookshelf keeps covers and details under /metadata")


def library():
    libraries = (call("GET", "/api/libraries") or {}).get("libraries") or []
    reading = [l for l in libraries if any(f.get("fullPath") == "/data/media/books" for f in l.get("folders") or [])]
    if reading:
        say("OK", "Audiobookshelf's %s library reads /data/media/books" % reading[0].get("name"))
    elif libraries:
        say("note", "Audiobookshelf has libraries, none of them over /data/media/books, Bookshelf's root: one made by"
            " hand is left as it is")
    elif CHECK:
        say("FAIL", "Audiobookshelf has no library: make audiobooks")
    else:
        made = call("POST", "/api/libraries", {"name": "Books", "folders": [{"fullPath": "/data/media/books"}],
                                                "mediaType": "book", "icon": "audiobookshelf"}) or {}
        call("POST", "/api/libraries/%s/scan" % made["id"])
        say("SET", "Audiobookshelf's Books library, over /data/media/books, and its first scan")


def sign_out():
    if session.get("refresh"):
        try:
            call("POST", "/logout", {}, {"x-refresh-token": session["refresh"]})
        except (urllib.error.URLError, OSError):
            pass


try:
    try:
        status = call("GET", "/status") or {}
        if not status.get("isInit"):
            raise Stop("Audiobookshelf has no account yet: make up gives it one before it serves")
        storage(sign_in())
        if auth() and env["SECRET"]:
            button()
        library()
    finally:
        sign_out()
except Stop as exc:
    say("FAIL", str(exc))
except urllib.error.HTTPError as exc:
    say("FAIL", "Audiobookshelf answered %d to %s" % (exc.code, exc.url.replace(env["BASE"], "").split("?")[0]))
except (urllib.error.URLError, OSError, ValueError, KeyError) as exc:
    say("FAIL", "Audiobookshelf's API could not be used at %s: %s" % (env["BASE"], exc))
sys.exit(1 if failed else 0)
PY
