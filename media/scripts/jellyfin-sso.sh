#!/usr/bin/env bash
# Jellyfin's sign-in through the Authentik on the Pi, by the SSO plugin:
#   the plugin     - the release pinned below, refused unless its SHA-256 matches,
#                    and held to its assemblies' pin once installed
#   the provider   - Authentik's OpenID provider, the plugin's only one, and the
#                    groups that may sign in
#   the accounts   - every one named sso- is the plugin's, none linked to
#                    Authentik takes an empty password, and none is local but
#                    the administrator and Janitorr's
#   the button     - "Sign in with Authentik" on Jellyfin's login page
#   Quick Connect  - how a television or phone app signs in: it shows a code,
#                    approved from a browser session Authentik opened
#   the frame      - checked alone, as the gateway decides it: the plugin's page
#                    after Authentik frames Jellyfin's web client to finish a
#                    browser's sign-in, which a refused frame stops
#
#   sudo ./scripts/jellyfin-sso.sh           install and converge
#   sudo ./scripts/jellyfin-sso.sh --check   report drift, change nothing
#   sudo ./scripts/jellyfin-sso.sh --seal    the accounts alone: each the plugin
#                                            made since gets its random password.
#                                            media-sso.timer runs it every 15
#                                            minutes, so nobody runs make sso
#                                            after a first sign-in
#
# With JELLYFIN_SSO_CLIENT_SECRET empty it does nothing and says so: Jellyfin
# keeps its own logins.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=converge
case "${1:-}" in
  --check) mode=check ;;
  --seal) mode=seal ;;
  '') ;;
  *) echo "usage: $0 [--check | --seal]" >&2; exit 2 ;;
esac

# Root even for --check: the plugin lives under CONFIG_ROOT, which is 0750.
require_root
load_env "${ROOT}/.env"

# The pin. A new release is a decision: read its changelog, then move the
# version and both hashes together: the archive's, and its assemblies' as
# plugin_assemblies in scripts/lib.sh takes it, which a converge prints when
# it differs. check-tags.sh reports when one exists.
SSO_VERSION=4.0.0.4
SSO_SHA256=c09f16ba31059a434ddd7f811e4f9608d4b4c4514cc80a5bf1ca33bee61e1107
SSO_ASSEMBLIES=9fc787ccb40db27faf91b6f3cf299b66f20ff24108b3f719bb6e08f7e853da86
SSO_GUID=505ce9d1-d916-42fa-86ca-673ef241d7df
# The name the plugin gives as the authentication provider of an account it
# makes (SSOController.cs, CreateCanonicalLinkAndUserIfNotExist). Jellyfin has
# no provider by that name, so it refuses every password for such an account.
SSO_PROVIDER=Jellyfin.Plugin.SSO_Auth.Api.SSOController
# Jellyfin's own, which reads and sets the stored password.
JELLYFIN_PROVIDER=Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider
SSO_URL="https://github.com/9p4/jellyfin-plugin-sso/releases/download/v${SSO_VERSION}/sso-authentication_${SSO_VERSION}.zip"

if [[ -z "${JELLYFIN_SSO_CLIENT_SECRET:-}" ]]; then
  echo "skip  Jellyfin single sign-on is not configured (JELLYFIN_SSO_CLIENT_SECRET is empty): Jellyfin keeps its own logins"
  exit 0
fi
for var in JELLYFIN_SSO_CLIENT_ID JELLYFIN_SSO_CLIENT_SECRET JELLYFIN_API_KEY \
           JELLYFIN_SSO_USER_GROUP JELLYFIN_SSO_ADMIN_GROUP; do
  [[ -n "${!var:-}" ]] || { echo "${var} is empty. Single sign-on needs it (docs/02-install.md)" >&2; exit 1; }
done
# Bash reads a variable's value as an expression in arithmetic, a command
# substituted in a subscript included, and a leading 0 as octal.
SSO_WAIT="${SSO_WAIT:-900}"
if [[ ! "${SSO_WAIT}" =~ ^(0|[1-9][0-9]{0,8})$ ]]; then
  echo "SSO_WAIT must be a whole number of seconds" >&2
  exit 2
fi

plugins="${CONFIG_ROOT}/jellyfin/data/plugins"
endpoint="https://auth.${DOMAIN}/application/o/jellyfin/"
fail=0

if [[ "$(pm inspect -f '{{.State.Running}}' media-jellyfin 2>/dev/null)" != true ]]; then
  echo "FAIL  media-jellyfin is not running: make up" >&2
  exit 1
fi

# --- the plugin files -----------------------------------------------------------
# Left to the converge in --seal, which changes no file and restarts nothing.
installed=0
[[ "${mode}" == seal ]] ||
  jellyfin_plugin "${mode}" "${plugins}" "SSO Authentication" "${SSO_VERSION}" "${SSO_SHA256}" \
    "${SSO_URL}" SSO-Auth.dll "${SSO_ASSEMBLIES}" || installed=$?
case "${installed}" in
  0) ;;
  10)
    echo "      restarting Jellyfin to load it"
    stack_restart jellyfin >/dev/null
    jellyfin_wait_healthy ;;
  *)
    [[ "${mode}" == check ]] || exit 1
    fail=1 ;;
esac

# --- what Jellyfin has made of it ------------------------------------------------
# The plugin's Add replaces a provider's whole configuration, CanonicalLinks
# included, the map from each Authentik account to its Jellyfin user, so a
# rewrite carries the links it read, or every user would sign in as a stranger.
api_out="$(API="http://${VM_MEDIA_HOST}:8096" KEY="${JELLYFIN_API_KEY}" MODE="${mode}" \
  GUID="${SSO_GUID}" VERSION="${SSO_VERSION}" PROVIDER="${SSO_PROVIDER}" JELLYFIN="${JELLYFIN_PROVIDER}" ENDPOINT="${endpoint}" \
  CLIENT_ID="${JELLYFIN_SSO_CLIENT_ID}" CLIENT_SECRET="${JELLYFIN_SSO_CLIENT_SECRET}" \
  USERS="${JELLYFIN_SSO_USER_GROUP}" ADMINS="${JELLYFIN_SSO_ADMIN_GROUP}" JANITORR="${JANITORR_JELLYFIN_USER:-}" \
  START="https://media.${DOMAIN}/sso/OID/start/authentik" DB="${CONFIG_ROOT}/jellyfin/data/data/jellyfin.db" \
  python3 -I - <<'PY'
import json, os, re, secrets, sqlite3, stat, sys, threading, time, urllib.error, urllib.parse, urllib.request

env = os.environ
check = env["MODE"] == "check"
seal_only = env["MODE"] == "seal"
failed = False
said = False

# Jellyfin answers 503 for a while after it starts, even once /health passes,
# and this runs straight after restarting it to load the plugin.
def call(method, path, body=None):
    global said
    deadline = time.monotonic() + 120
    while True:
        request = urllib.request.Request(
            env["API"] + path, method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": 'MediaBrowser Token="%s"' % env["KEY"],
                     "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request, timeout=20) as response:
                raw = response.read()
            return json.loads(raw) if raw.strip() else None
        except urllib.error.HTTPError as exc:
            if exc.code != 503 or time.monotonic() > deadline:
                raise
        except (urllib.error.URLError, ConnectionError):
            if time.monotonic() > deadline:
                raise
        if not said:
            print("      Jellyfin is not answering yet. Waiting up to two minutes for its API", file=sys.stderr)
            said = True
        time.sleep(5)

def say(tag, text):
    print("%-5s %s" % (tag, text))

def drift(text):
    global failed
    if check:
        failed = True
        say("FAIL", "%s: make sso" % text)
        return False
    return True

def lower(d):
    return {str(k).lower(): v for k, v in (d or {}).items()}

def uid(value):
    return str(value or "").replace("-", "").lower()

def open_files():
    files = {}
    for n in os.listdir("/proc/self/fd"):
        try:
            st = os.stat(int(n))
        except OSError:
            continue
        files[int(n)] = (st.st_dev, st.st_ino)
    return files

def passwords():
    # Whether each account, by ID, has a password of its own: Users.Password in
    # Jellyfin's database, NULL or empty meaning none. The API cannot say:
    # Jellyfin 12 reports a password for every account (UserDto.HasPassword),
    # and 10.11 for every one the plugin marked (InvalidAuthProvider). The file
    # is read, never written, and only if it, and its -wal and -shm where they
    # exist, are plain files, and it is the very one SQLite opened: Jellyfin's
    # account owns the tree, and SQLite itself opens neither of the two through
    # a link. A read that does not finish is given up on. Returns the map, or
    # None and why.
    path, got = env["DB"], {}
    def read():
        try:
            if os.geteuid() != 0:
                raise OSError("only root may read it")
            st = os.lstat(path)
            if not stat.S_ISREG(st.st_mode):
                raise OSError("it is not a plain file")
            for side in (path + "-wal", path + "-shm"):
                try:
                    if not stat.S_ISREG(os.lstat(side).st_mode):
                        raise OSError("%s is not a plain file" % os.path.basename(side))
                except FileNotFoundError:
                    pass
            before = open_files()
            db = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(path), uri=True, timeout=10)
            try:
                rows = db.execute("SELECT Id, Password FROM Users").fetchall()
                if (st.st_dev, st.st_ino) not in [f for n, f in open_files().items() if n not in before]:
                    raise OSError("it was replaced while it was read")
            finally:
                db.close()
            got["map"] = {uid(i): bool(p) for i, p in rows}
        except FileNotFoundError:
            got["why"] = "it does not exist"
        except (OSError, sqlite3.Error) as exc:
            got["why"] = str(exc)
    worker = threading.Thread(target=read, daemon=True)
    worker.start()
    worker.join(30)
    if "map" in got:
        return got["map"], None
    return None, got.get("why") or "reading it did not finish within 30 seconds"

def seal(user, policy, has):
    # Gives a linked account without a password of its own a random one, then
    # marks it as the plugin's. Jellyfin sets a password only through the
    # account's current provider, so for that moment it names Jellyfin's. A
    # password nobody knows outlasts a later save on the user page. Setting it
    # signs out the account's devices, any an empty password let in among them.
    # Sealed means the database then holds a password. Whatever happens, the
    # account ends marked.
    try:
        if has is False:
            if policy.get("AuthenticationProviderId") != env["JELLYFIN"]:
                policy["AuthenticationProviderId"] = env["JELLYFIN"]
                call("POST", "/Users/%s/Policy" % user["Id"], policy)
            call("POST", "/Users/Password?userId=%s" % user["Id"], {"NewPw": secrets.token_urlsafe(48)})
            now, why = passwords()
            if now is None:
                return "%s could not be read after setting it (%s)" % (env["DB"], why)
            if not now.get(uid(user["Id"])):
                return "Jellyfin did not keep the password set for it"
            say("SET", "a random password for %s, which signs out its devices" % user.get("Name"))
        return None
    finally:
        if policy.get("AuthenticationProviderId") != env["PROVIDER"]:
            policy["AuthenticationProviderId"] = env["PROVIDER"]
            call("POST", "/Users/%s/Policy" % user["Id"], policy)

def converge():
    global failed
    plugins = call("GET", "/Plugins") or []

    guid = env["GUID"].replace("-", "").lower()
    mine = [p for p in plugins if str(p.get("Id", "")).replace("-", "").lower() == guid]
    if not mine:
        failed = True
        say("FAIL", "Jellyfin has not loaded the SSO plugin: sudo ../tools/stack.sh . logs jellyfin")
    elif mine[0].get("Version") != env["VERSION"] or mine[0].get("Status") != "Active":
        failed = True
        say("FAIL", "Jellyfin reports the SSO plugin as %s %s, not %s Active"
            % (mine[0].get("Version"), mine[0].get("Status"), env["VERSION"]))
    else:
        say("OK", "Jellyfin runs the SSO plugin %s" % env["VERSION"])

    if mine and not failed:
        # On Jellyfin 10.11.11 and 12.2 the plugin's own mark is lost as it
        # makes an account, which is then left with no password at all
        # (AGENTS.md section 5). defaultProvider is saved at every sign-in, so
        # naming the plugin there marks the account before its first sign-in
        # returns.
        want = {
            "oidEndpoint": env["ENDPOINT"], "oidClientId": env["CLIENT_ID"], "oidSecret": env["CLIENT_SECRET"],
            "enabled": True, "enableAuthorization": True,
            "enableAllFolders": True, "enabledFolders": [],
            "roles": sorted({env["USERS"], env["ADMINS"]}), "adminRoles": [env["ADMINS"]],
            "enableFolderRoles": False, "folderRoleMapping": [],
            "enableLiveTvRoles": False, "liveTvRoles": [], "liveTvManagementRoles": [],
            "enableLiveTv": True, "enableLiveTvManagement": False,
            "roleClaim": "groups", "oidScopes": [],
            "defaultUsernameClaim": "preferred_username", "schemeOverride": "https",
            "defaultProvider": env["PROVIDER"],
            # The plugin page's "(Insecure)" switches, each a check of the
            # discovery document left undone (SSOController.cs, Policy.Discovery).
            "disableHttps": False, "doNotValidateEndpoints": False, "doNotValidateIssuerName": False,
        }
        configs = call("GET", "/sso/OID/Get") or {}
        have = lower(configs.get("authentik"))
        wrong = sorted(k for k, v in want.items() if have.get(k.lower()) != v)
        if seal_only:
            pass
        elif not wrong:
            say("OK", "the authentik provider points at %s for %s" % (env["ENDPOINT"], ", ".join(want["roles"])))
        elif drift("the authentik provider differs from .env in: %s" % ", ".join(wrong)):
            body = dict(want, newPath=have.get("newpath", True), canonicalLinks=have.get("canonicallinks") or {})
            call("POST", "/sso/OID/Add/authentik", body)
            links = len(body["canonicalLinks"])
            say("SET", "the authentik provider (%s), keeping %d linked account%s"
                % (", ".join(wrong), links, "" if links == 1 else "s"))

        # The plugin signs in through any provider enabled on its page, by its
        # name, and one without roles admits everyone its identity provider
        # does (SSOController.cs, OidPost and SamlPost). Only Authentik asks
        # for the second factor.
        others = ["OpenID " + k for k, c in configs.items() if k != "authentik" and lower(c).get("enabled")]
        others += ["SAML " + k for k, c in (call("GET", "/sso/SAML/Get") or {}).items() if lower(c).get("enabled")]
        if seal_only:
            pass
        elif others:
            failed = True
            say("FAIL", "the SSO plugin also signs in through %s, around Authentik: delete %s on the plugin's page"
                % (", ".join(sorted(others)), "it" if len(others) == 1 else "them"))
        else:
            say("OK", "the SSO plugin signs in through Authentik and no other provider")

        # The Authentik user bob signs in as sso-bob, and the plugin takes any
        # Jellyfin account of that name, ignoring case. An unmarked one it has
        # not linked is a local account it would hand over. A linked one lacks
        # the mark if made or taken over before it, and loses it when saved on
        # the dashboard's user page, which writes Jellyfin's default provider
        # back. Renamed there, it keeps its link. Without a password of its own
        # it then takes an empty one, and the plugin makes each without one.
        # A converge therefore gives each linked account without one a random
        # password, read from Jellyfin's database. One it cannot read is never
        # called sealed, and fails --check. A linked account with a password
        # and another name may be the administrator, linked on the plugin's page.
        linked = {uid(v) for v in (have.get("canonicallinks") or {}).values()}
        users = call("GET", "/Users") or []
        stored, why = passwords()
        unsure = []
        strays = False
        local = []
        for user in users:
            name, policy = user.get("Name") or "", user.get("Policy") or {}
            this = uid(user.get("Id"))
            has = None if stored is None else stored.get(this)
            if this in linked and has is None:
                unsure.append(name)
            if policy.get("AuthenticationProviderId") == env["PROVIDER"]:
                if this in linked and has is False and not check:
                    lost = seal(user, policy, has)
                    if lost:
                        failed = True
                        say("FAIL", "%s has no password of its own, and none was kept: %s" % (name, lost))
                continue
            if not name.upper().startswith("SSO-"):
                if this not in linked and not policy.get("IsDisabled"):
                    local.append(user)
                if this not in linked or has is not False:
                    strays = strays or (this in linked and has is None)
                    continue
            strays = True
            if this not in linked:
                failed = True
                say("FAIL", "the local Jellyfin account %s would let Authentik's %s sign in as it: "
                    "no local account may be named sso-, so rename or delete it" % (name, name[4:].lower()))
            elif drift("%s, linked to Authentik, also signs in with %s" % (
                    name, {True: "a password", False: "an empty password"}.get(has, "a password, or an empty one"))):
                lost = seal(user, policy, has)
                if lost:
                    failed = True
                    say("FAIL", "%s signs in through Authentik only, and has no password of its own: %s" % (name, lost))
                else:
                    say("SET", "%s signs in through Authentik only" % name)
        if not strays:
            say("OK", "every account named sso- is the plugin's, and none linked to Authentik takes an empty password")

        # A local account signs in with a password, around Authentik's second
        # factor. One administrator stays, for the day Authentik is down, and
        # Janitorr's account is a program's (AGENTS.md section 5).
        janitorr = env["JANITORR"].lower()
        people = [u for u in local if not janitorr or u["Name"].lower() != janitorr]
        bare = [u["Name"] for u in local if stored is not None and stored.get(uid(u["Id"])) is False]
        unsure += [u["Name"] for u in local if stored is None or uid(u["Id"]) not in stored]
        if len(people) > 1:
            failed = True
            say("FAIL", "%s are local accounts, which sign in around Authentik: keep one administrator, delete the "
                "rest, and invite each person through the gateway's make invite" % ", ".join(u["Name"] for u in people))
        elif people and not (people[0].get("Policy") or {}).get("IsAdministrator"):
            failed = True
            say("FAIL", "%s is a local account, which signs in around Authentik, and not an administrator: delete it, "
                "and invite its person through the gateway's make invite" % people[0]["Name"])
        if bare:
            failed = True
            say("FAIL", "the local account%s %s take%s an empty password: set one, or delete %s"
                % ("s" if len(bare) > 1 else "", ", ".join(bare), "" if len(bare) > 1 else "s",
                   "them" if len(bare) > 1 else "it"))
        if (len(people) <= 1 and all((u.get("Policy") or {}).get("IsAdministrator") for u in people) and not bare
                and not any(u["Name"] in unsure for u in local)):
            held = (["the administrator " + u["Name"] for u in people] +
                    ["Janitorr's " + u["Name"] for u in local if u not in people])
            say("OK", "no account is local but %s, with a password" % " and ".join(held) if held
                else "no account is local: each signs in through Authentik")
        if unsure:
            failed = True
            say("FAIL", "cannot tell whether %s %s a password of %s own: %s" % (
                ", ".join(sorted(set(unsure))), "has" if len(set(unsure)) == 1 else "have",
                "its" if len(set(unsure)) == 1 else "their",
                "%s could not be read (%s)" % (env["DB"], why) if stored is None
                else "Jellyfin's database did not list %s when it was read, so run this again"
                % ("it" if len(set(unsure)) == 1 else "them")))

        if seal_only:
            return
        brand = call("GET", "/System/Configuration/branding") or {}
        button = ('<form action="%s"><button class="raised block emby-button button-submit">'
                  'Sign in with Authentik</button></form>' % env["START"])
        css = "a.raised.emby-button { padding: 0.9em 1em; color: inherit !important; }\n.disclaimerContainer { display: block; }"
        # Every button written here, whatever DOMAIN it was written for: a
        # changed DOMAIN replaces the button rather than adding one.
        pre, post = button.split(env["START"])
        ours = re.compile(re.escape(pre) + r'[^"]*/sso/OID/start/authentik' + re.escape(post) + r"\n?")
        disclaimer = brand.get("LoginDisclaimer") or ""
        found = [m.strip() for m in ours.findall(disclaimer)]
        shown = found == [button]
        styled = ".disclaimerContainer { display: block; }" in (brand.get("CustomCss") or "")
        if shown and styled:
            say("OK", "the login page offers Sign in with Authentik")
        elif drift("the login page offers Sign in with Authentik more than once" if button in found and not shown
                   else "the login page does not offer Sign in with Authentik"):
            if not shown:
                brand["LoginDisclaimer"] = "\n".join(x for x in (button, ours.sub("", disclaimer)) if x)
            if not styled:
                brand["CustomCss"] = "\n".join(x for x in (brand.get("CustomCss") or "", css) if x)
            call("POST", "/System/Configuration/branding", brand)
            say("SET", "the Sign in with Authentik button on the login page")

        conf = call("GET", "/System/Configuration") or {}
        if conf.get("QuickConnectAvailable") is True:
            say("OK", "Quick Connect is on, so television and phone apps can sign in")
        elif drift("Quick Connect is off, and television and phone apps cannot sign in through Authentik"):
            conf["QuickConnectAvailable"] = True
            call("POST", "/System/Configuration", conf)
            say("SET", "Quick Connect on")


try:
    converge()
except urllib.error.HTTPError as exc:
    failed = True
    hint = {401: ". JELLYFIN_API_KEY is refused: make jellyfin makes another",
            503: ". Jellyfin is still starting: run this again once make ps shows it healthy"}
    say("FAIL", "Jellyfin answered HTTP %d to %s%s" % (exc.code, exc.url.replace(env["API"], ""), hint.get(exc.code, "")))
except (urllib.error.URLError, OSError, ValueError) as exc:
    failed = True
    say("FAIL", "Jellyfin's API could not be used: %s" % exc)

print("RESULT=%s" % ("fail" if failed else "ok"))
PY
)" || { printf '%s\n' "${api_out}"; exit 1; }
printf '%s\n' "${api_out}" | grep -v '^RESULT=' || true
[[ "${api_out}" == *RESULT=ok* ]] || fail=1
[[ "${mode}" != seal ]] || exit "${fail}"

# --- Authentik, from where Jellyfin sits --------------------------------------------
# The browser only carries the redirect. The code is exchanged server to server,
# so Jellyfin itself must reach Authentik through the Pi: the firewall's
# exception for its fixed address. Discovery is what it asks first.
#
# On an install the gateway may still be coming up, or Authentik still running
# its first migrations, so a converge waits up to SSO_WAIT seconds for what
# can clear by itself, and says what stands in the way meanwhile. What cannot
# clear by itself ends the wait at once. A check asks once.

# One attempt, as "ok", "wait <cause>" or "stop <cause>".
discovery() {
  local out rc=0 code body issuer
  out="$(timeout -k 10 30 podman exec media-jellyfin curl -sS -m 10 -w '\n%{http_code}' \
         "${endpoint}.well-known/openid-configuration" 2>&1)" || rc=$?
  code="${out##*$'\n'}"
  body="${out%$'\n'*}"
  case "${rc}" in
    0) ;;
    6)  echo "wait auth.${DOMAIN} does not resolve from Jellyfin: DNS_SERVERS, or AdGuard's *.${DOMAIN} rewrite on the Pi"; return ;;
    7)  echo "wait nothing accepts a connection at auth.${DOMAIN}:443: the gateway is down"; return ;;
    # This VM's forward chain drops, never rejects, so a stale exception for
    # Jellyfin shows as a timeout.
    28) echo "wait auth.${DOMAIN} did not answer within 10 seconds: this VM's firewall drops Jellyfin's request unless its exception for Jellyfin is loaded as .env renders it (make firewall-check), or the gateway is not answering"; return ;;
    35|60) echo "wait Jellyfin does not trust the certificate auth.${DOMAIN} presents: the gateway's wildcard may still be being issued"; return ;;
    124|137) echo "wait Jellyfin's request was still open after 30 seconds"; return ;;
    *)  echo "wait Jellyfin could not ask: $(grep -m1 -E '^(curl: |Error)' <<<"${out}" || echo "exit ${rc}")"; return ;;
  esac
  case "${code}" in
    200) ;;
    404)
      if [[ "${body}" == "404 page not found"* ]]; then
        echo "wait the gateway has no route for auth.${DOMAIN} yet: Traefik adds it once authentik-server runs"
      else
        echo "wait Authentik answers, and has no application jellyfin yet: the gateway's authentik step declares it, on install and on make reload"
      fi
      return ;;
    403) echo "stop the gateway refused Jellyfin's address with 403: this VM must be inside the gateway's LAN_SUBNET, and not banned by its CrowdSec"; return ;;
    502|503|504) echo "wait the gateway answers ${code}: Authentik is starting, or down"; return ;;
    *)   echo "wait Authentik answered HTTP ${code}"; return ;;
  esac
  issuer="$(python3 -c 'import json, sys; print(json.load(sys.stdin).get("issuer", ""))' <<<"${body}" 2>/dev/null || true)"
  if [[ "${issuer}" == "${endpoint}" ]]; then
    echo ok
  else
    echo "stop the discovery document names the issuer ${issuer:-nothing}, not ${endpoint}: DOMAIN differs between this .env and the gateway's"
  fi
}

began=${SECONDS}
said=$(( SECONDS - 60 ))
last=""
result="$(discovery)"
if [[ "${mode}" != check ]]; then
  while [[ "${result}" == wait* ]] && (( SECONDS - began < SSO_WAIT )); do
    if [[ "${result}" != "${last}" ]] || (( SECONDS - said >= 60 )); then
      echo "      waiting for Authentik ($(( (SECONDS - began) / 60 ))m of $(( (SSO_WAIT + 59) / 60 ))): ${result#wait }"
      last="${result}"
      said=${SECONDS}
    fi
    sleep 10
    result="$(discovery)"
  done
fi
if [[ "${result}" == ok ]]; then
  echo "OK    Jellyfin reaches Authentik's discovery document at ${endpoint}"
else
  echo "FAIL  Jellyfin cannot read ${endpoint}.well-known/openid-configuration: ${result#* }"
  if [[ "${result}" == wait* && "${mode}" != check ]]; then
    echo "      still so after $(( (SSO_WAIT + 59) / 60 ))m. make sso tries again"
  fi
  fail=1
fi

# --- The page after Authentik --------------------------------------------------------
# The plugin's page frames this Jellyfin's web client at media.${DOMAIN} and
# waits for it to write the session, so the gateway must let that origin frame
# itself. Its jellyfin router's chain sends X-Frame-Options: SAMEORIGIN for it,
# where every other route sends DENY, which would leave every browser's
# sign-in on that page. Asked from Jellyfin, as discovery was, once Authentik
# answers.
if [[ "${result}" == ok ]]; then
  frame_url="https://media.${DOMAIN}/web/index.html"
  frame_rc=0
  frame_out="$(timeout -k 10 30 podman exec media-jellyfin curl -sS -m 10 -o /dev/null -D - -w '%{http_code}' \
               "${frame_url}" 2>&1)" || frame_rc=$?
  frame_code="${frame_out##*$'\n'}"
  frame_xfo="$(grep -i -m1 '^x-frame-options:' <<<"${frame_out}" | cut -d: -f2- | tr -d ' \r' | tr '[:lower:]' '[:upper:]' || true)"
  frame_csp="$(grep -i -m1 '^content-security-policy:' <<<"${frame_out}" | grep -io "frame-ancestors[^;]*" | tr -d '\r' || true)"
  frame_why=""
  if [[ "${frame_xfo}" == *DENY* ]]; then
    frame_why="X-Frame-Options: DENY"
  elif [[ "${frame_csp,,}" == *"'none'"* ]]; then
    frame_why="Content-Security-Policy: ${frame_csp}"
  fi
  if [[ ${frame_rc} -ne 0 ]]; then
    echo "FAIL  Jellyfin could not ask ${frame_url}: $(grep -m1 -E '^curl: ' <<<"${frame_out}" || echo "exit ${frame_rc}")"
    fail=1
  elif [[ "${frame_code}" != 200 ]]; then
    echo "FAIL  the gateway answered HTTP ${frame_code} to ${frame_url}"
    fail=1
  elif [[ -n "${frame_why}" ]]; then
    echo "FAIL  the gateway refuses every frame of ${frame_url} (${frame_why}), so every browser's sign-in stops on the plugin's page after Authentik: its jellyfin router must be on chain-internal-sameorigin, which make reload on the Pi renders"
    fail=1
  else
    echo "OK    the gateway lets the plugin's page frame Jellyfin at media.${DOMAIN}, as a browser's sign-in needs"
  fi
fi

exit "${fail}"
