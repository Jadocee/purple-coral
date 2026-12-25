#!/usr/bin/env bash
# Jellyfin's first run, which its wizard would otherwise give whoever opens
# it first, and the key every other script here signs in with:
#
#   the wizard     while Jellyfin has not completed it, its startup API
#                  answers anyone (Policies.FirstTimeSetupOrElevated in
#                  StartupController.cs at v12.4), so this runs straight after
#                  the stack step starts Jellyfin. It names the first account
#                  JELLYFIN_ADMIN_USER, admin where empty, with
#                  JELLYFIN_ADMIN_PASSWORD, generated where empty and written
#                  into .env before Jellyfin is given it, sets the metadata's
#                  country and language from .env, and completes the wizard.
#                  A wizard a stopped run began, its account taking .env's
#                  password, carries on. One begun by hand is refused.
#                  That account is the one local administrator, the way in
#                  while Authentik is down (docs/03-services.md, Jellyfin).
#   the libraries  Movies, Shows and Music at /data/media/movies,
#                  /data/media/tv and /data/media/music, added in the run that
#                  completes the wizard. Afterwards each is only reported, so
#                  one removed on purpose stays removed.
#   Aurral's       with the aurral profile on, /data/media/aurral, where
#   folder         Aurral keeps what it downloads and writes its playlists,
#                  added to the library that holds /data/media/music in any
#                  run that finds it missing, so Jellyfin plays Aurral's
#                  music beside Lidarr's.
#   the key        JELLYFIN_API_KEY, made as the administrator under the name
#                  estate where .env holds none, Jellyfin refuses it or the
#                  wizard ran in this run, which leaves an earlier install's
#                  key in .env unknown to Jellyfin, and written into .env.
#                  Any older key named estate is revoked, and the session
#                  signed out.
#   Janitorr's     with the janitorr profile on, the local account Janitorr
#   account        deletes as (DELETE /Items/{id} in MediaServerUserClient.kt
#                  at v1.8.0): JANITORR_JELLYFIN_USER with
#                  JANITORR_JELLYFIN_PASSWORD, made where Jellyfin holds
#                  none and given .env's password again where Jellyfin
#                  refuses it. Hidden, not an administrator, able to delete
#                  media and refused downloads (POLICY below). Its playback
#                  is off as well, which Jellyfin's apps honour and its
#                  stream endpoints do not (GetPlayAccess in BaseItem.cs at
#                  v12.4), so the password guards the library as any
#                  account's does.
#
#   sudo ./scripts/jellyfin-setup.sh
#
# A Jellyfin whose wizard is complete keeps its account, its settings and its
# libraries as they are. Each password and key reaches Jellyfin in a request
# body or header from inside this process, never an argument, and goes
# straight to the published port, past any proxy the environment names.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

if [[ "$(pm inspect -f '{{.State.Running}}' media-jellyfin 2>/dev/null)" != true ]]; then
  echo "FAIL  media-jellyfin is not running: make up" >&2
  exit 1
fi
jellyfin_wait_healthy

API="http://${VM_MEDIA_HOST:?VM_MEDIA_HOST must be set in .env}:8096" ENV_FILE="${ROOT}/.env" \
  KEY="${JELLYFIN_API_KEY:-}" ADMIN="${JELLYFIN_ADMIN_USER:-}" PASSWORD="${JELLYFIN_ADMIN_PASSWORD:-}" \
  COUNTRY="${JELLYFIN_METADATA_COUNTRY:-}" LANGUAGE="${JELLYFIN_METADATA_LANGUAGE:-}" \
  JANITORR="$(profile_on janitorr && echo yes || echo no)" AURRAL="$(profile_on aurral && echo yes || echo no)" \
  J_USER="${JANITORR_JELLYFIN_USER:-}" \
  J_PASSWORD="${JANITORR_JELLYFIN_PASSWORD:-}" \
  python3 -I - <<'PY'
import json, os, secrets, string, sys, time, urllib.error, urllib.parse, urllib.request

env = os.environ
failed = False
CLIENT = 'MediaBrowser Client="estate", Device="media VM", DeviceId="estate-jellyfin-setup", Version="1.0"'
LIBRARIES = (("Movies", "movies", "/data/media/movies"), ("Shows", "tvshows", "/data/media/tv"),
             ("Music", "music", "/data/media/music"))
# Janitorr's account deletes what its schedules name, and needs no more.
# EnableMediaPlayback only hides the play controls, and the rest refuse.
POLICY = {"IsAdministrator": False, "IsHidden": True, "IsDisabled": False, "EnableAllFolders": True,
          "EnableContentDeletion": True, "EnableMediaPlayback": False, "EnableContentDownloading": False,
          "EnableLiveTvAccess": False, "EnableLiveTvManagement": False, "EnablePublicSharing": False,
          "EnableSharedDeviceControl": False, "EnableRemoteControlOfOtherUsers": False,
          "EnableCollectionManagement": False, "EnableSubtitleManagement": False}
OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def say(tag, text):
    print("%-5s %s" % (tag, text), flush=True)


def call(method, path, body=None, token=None, auth=None):
    # Jellyfin answers 503 for a while after it starts, even once /health
    # passes.
    deadline = time.monotonic() + 120
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = 'MediaBrowser Token="%s"' % token
    elif auth:
        headers["Authorization"] = auth
    while True:
        request = urllib.request.Request(env["API"] + path, method=method, headers=headers,
                                         data=None if body is None else json.dumps(body).encode())
        try:
            with OPENER.open(request, timeout=30) as response:
                raw = response.read()
                return json.loads(raw) if raw.strip() else None
        except urllib.error.HTTPError as exc:
            if exc.code == 503 and time.monotonic() < deadline:
                time.sleep(3)
                continue
            raise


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


def wizard():
    admin = env["ADMIN"] or "admin"
    password = env["PASSWORD"]
    if admin.lower().startswith("sso-"):
        raise SystemExit("JELLYFIN_ADMIN_USER begins sso-, which the SSO plugin would take over: name it otherwise")
    if not env["ADMIN"]:
        write_env("JELLYFIN_ADMIN_USER", admin)
    if not password:
        alnum = string.ascii_letters + string.digits
        password = "".join(secrets.choice(alnum) for _ in range(32))
        write_env("JELLYFIN_ADMIN_PASSWORD", password)
        say("SET", "JELLYFIN_ADMIN_PASSWORD in .env, generated for the administrator %s" % admin)
    # The account first, so a wizard begun by hand is refused before any of
    # its settings are changed.
    call("GET", "/Startup/User")
    resumed = False
    try:
        call("POST", "/Startup/User", {"Name": admin, "Password": password})
    except urllib.error.HTTPError as exc:
        if exc.code != 403:
            raise
        # A run of this step that stopped before the wizard completed has
        # given the account .env's password already, and Jellyfin accepts it.
        try:
            check = call("POST", "/Users/AuthenticateByName", {"Username": admin, "Pw": password},
                         auth=CLIENT.replace("estate-jellyfin-setup", "estate-wizard-check"))
        except urllib.error.HTTPError as again:
            if again.code != 401:
                raise
            raise SystemExit("Jellyfin's first account already has a password, and its wizard is not complete:"
                             " someone began the wizard by hand. Finish it at https://media.<DOMAIN>, then put"
                             " that account in JELLYFIN_ADMIN_USER and JELLYFIN_ADMIN_PASSWORD")
        call("POST", "/Sessions/Logout", token=check["AccessToken"])
        resumed = True
        say("OK", "Jellyfin's first account %s signs in with JELLYFIN_ADMIN_PASSWORD, from a run that stopped before"
            " the wizard completed, so this one carries on" % admin)
    conf = call("GET", "/Startup/Configuration") or {}
    if env["COUNTRY"]:
        conf["MetadataCountryCode"] = env["COUNTRY"]
    if env["LANGUAGE"]:
        conf["PreferredMetadataLanguage"] = env["LANGUAGE"]
    call("POST", "/Startup/Configuration", conf)
    metadata = "%s, %s" % (conf.get("PreferredMetadataLanguage") or "Jellyfin's default language",
                           conf.get("MetadataCountryCode") or "Jellyfin's default country")
    if resumed:
        say("SET", "the metadata in %s, as the wizard carries on" % metadata)
    else:
        say("SET", "Jellyfin's administrator %s, and the metadata in %s" % (admin, metadata))
    return admin, password


def sign_in(admin, password):
    try:
        result = call("POST", "/Users/AuthenticateByName", {"Username": admin, "Pw": password}, auth=CLIENT)
    except urllib.error.HTTPError as exc:
        if exc.code == 401:
            raise SystemExit("Jellyfin refused JELLYFIN_ADMIN_USER with JELLYFIN_ADMIN_PASSWORD: put the"
                             " administrator's own in .env, or make a key in Dashboard, API Keys, and put it in"
                             " JELLYFIN_API_KEY")
        raise
    return result["AccessToken"]


def libraries(token, add):
    global failed
    have = call("GET", "/Library/VirtualFolders", token=token) or []
    names = {(f.get("Name") or "").lower() for f in have}
    paths = {p.rstrip("/") for f in have for p in (f.get("Locations") or [])}
    for name, kind, path in LIBRARIES:
        if path in paths:
            say("OK", "a library holds %s" % path)
        elif not add:
            say("note", "no library holds %s: add one in Dashboard, Libraries, if it was not removed on purpose" % path)
        elif name.lower() in names:
            failed = True
            say("FAIL", "a library named %s holds another path, so %s was not added: rename it, then this again"
                % (name, path))
        else:
            query = urllib.parse.urlencode({"name": name, "collectionType": kind, "paths": path,
                                            "refreshLibrary": "false"})
            call("POST", "/Library/VirtualFolders?" + query, {"LibraryOptions": {}}, token=token)
            say("SET", "the library %s at %s" % (name, path))
    if env["AURRAL"] == "yes":
        aurral(token)


def aurral(token):
    path = "/data/media/aurral"
    have = call("GET", "/Library/VirtualFolders", token=token) or []
    held = {f.get("Name"): {p.rstrip("/") for p in (f.get("Locations") or [])} for f in have}
    if any(path in paths for paths in held.values()):
        say("OK", "a library holds %s, Aurral's" % path)
        return
    music = next((name for name, paths in held.items() if "/data/media/music" in paths), None)
    if music is None:
        say("note", "no library holds /data/media/music, so Aurral's %s joined none: add it to one in Dashboard,"
            " Libraries" % path)
        return
    call("POST", "/Library/VirtualFolders/Paths?refreshLibrary=true", {"Name": music, "PathInfo": {"Path": path}},
         token=token)
    say("SET", "Aurral's %s in the library %s" % (path, music))


def janitorr(token):
    name, password = env["J_USER"], env["J_PASSWORD"]
    if not (name and password):
        raise SystemExit("Janitorr's Jellyfin account needs JANITORR_JELLYFIN_USER and JANITORR_JELLYFIN_PASSWORD in"
                         " .env: ./scripts/setup.sh --only env generates them")
    if name.lower().startswith("sso-") or name.lower() == (env["ADMIN"] or "admin").lower():
        raise SystemExit("JANITORR_JELLYFIN_USER names the administrator or begins sso-: give Janitorr a name of its own")
    users = call("GET", "/Users", token=token) or []
    user = next((u for u in users if (u.get("Name") or "").lower() == name.lower()), None)
    if user is None:
        user = call("POST", "/Users/New", {"Name": name, "Password": password}, token=token)
        say("SET", "Janitorr's Jellyfin account %s" % name)
    else:
        try:
            check = call("POST", "/Users/AuthenticateByName", {"Username": name, "Pw": password},
                         auth=CLIENT.replace("estate-jellyfin-setup", "estate-janitorr-check"))
            call("POST", "/Sessions/Logout", token=check["AccessToken"])
            say("OK", "Janitorr's Jellyfin account %s signs in with JANITORR_JELLYFIN_PASSWORD" % name)
        except urllib.error.HTTPError as exc:
            if exc.code != 401:
                raise
            # As an administrator's key, Jellyfin takes a new password without
            # the old (UserController.cs, UpdateUserPassword).
            call("POST", "/Users/%s/Password" % user["Id"], {"CurrentPw": "", "NewPw": password}, token=token)
            say("SET", "Janitorr's Jellyfin account %s takes JANITORR_JELLYFIN_PASSWORD again" % name)
    policy = (call("GET", "/Users/" + user["Id"], token=token) or {}).get("Policy") or {}
    wrong = sorted(k for k, v in POLICY.items() if policy.get(k) != v)
    if wrong:
        policy.update(POLICY)
        call("POST", "/Users/%s/Policy" % user["Id"], policy, token=token)
        say("SET", "Janitorr's account %s may read and delete media, and nothing more: %s" % (name, ", ".join(wrong)))
    else:
        say("OK", "Janitorr's account %s may read and delete media, and nothing more" % name)


try:
    info = call("GET", "/System/Info/Public") or {}
    fresh = info.get("StartupWizardCompleted") is not True
    if fresh:
        admin, password = wizard()
    else:
        admin, password = env["ADMIN"], env["PASSWORD"]
        say("OK", "Jellyfin's wizard is complete, and its account and settings are left as they are")
    key = env["KEY"]
    if key and fresh:
        # Before its wizard completes, Jellyfin answers anyone, so any key
        # would pass the check below, and it holds none yet: a key in .env
        # is an earlier install's, as make reinstall leaves it.
        key = ""
        say("note", "JELLYFIN_API_KEY is an earlier install's, as this Jellyfin is new and holds no key,"
            " so another is made in its place")
    elif key:
        try:
            call("GET", "/System/Info", token=key)
            say("OK", "JELLYFIN_API_KEY is accepted")
        except urllib.error.HTTPError as exc:
            if exc.code != 401:
                raise
            key = ""
            say("note", "JELLYFIN_API_KEY is refused, so another is made in its place")
    session = None
    if fresh or not key:
        if not (admin and password):
            raise SystemExit("JELLYFIN_API_KEY is empty or refused, and .env holds no administrator to make one as:"
                             " make one in Dashboard, API Keys, and put it in JELLYFIN_API_KEY, or put the"
                             " administrator's name and password in JELLYFIN_ADMIN_USER and JELLYFIN_ADMIN_PASSWORD")
        session = sign_in(admin, password)
    libraries(session or key, fresh)
    if fresh:
        call("POST", "/Startup/Complete", token=session)
        say("SET", "Jellyfin's wizard complete")
    if not key:
        call("POST", "/Auth/Keys?app=estate", token=session)
        made = [k for k in (call("GET", "/Auth/Keys", token=session) or {}).get("Items", [])
                if k.get("AppName") == "estate" and k.get("AccessToken")]
        if not made:
            raise SystemExit("Jellyfin made no key named estate when asked")
        key = max(made, key=lambda k: k.get("DateCreated") or "")["AccessToken"]
        write_env("JELLYFIN_API_KEY", key)
        say("SET", "JELLYFIN_API_KEY in .env, Jellyfin's key estate")
        # Every other key named estate, one this replaced, is used by nothing
        # here now (ApiKeyController.cs, RevokeKey).
        for old in made:
            if old["AccessToken"] != key:
                call("DELETE", "/Auth/Keys/" + urllib.parse.quote(old["AccessToken"], safe=""), token=session)
        if len(made) > 1:
            say("SET", "revoked %d older key(s) named estate" % (len(made) - 1))
    if env["JANITORR"] == "yes":
        janitorr(key)
    if session:
        call("POST", "/Sessions/Logout", token=session)
except urllib.error.HTTPError as exc:
    failed = True
    hint = {401: ": the session or key was refused"}
    say("FAIL", "Jellyfin answered HTTP %d to %s%s" % (exc.code, exc.url.replace(env["API"], ""), hint.get(exc.code, "")))
except (urllib.error.URLError, OSError, ValueError, KeyError) as exc:
    failed = True
    say("FAIL", "Jellyfin's API could not be used: %s" % exc)
except SystemExit as exc:
    failed = True
    say("FAIL", str(exc))
sys.exit(1 if failed else 0)
PY
