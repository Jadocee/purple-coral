#!/usr/bin/env bash
# The first runs that would otherwise go to whoever opened each app first,
# and the keys apps make for themselves, from .env straight after the
# jellyfin step, before the downloads and dashboard steps read them:
#
#   Seerr        (requests) its setup answers anyone until it is complete,
#                and makes the first Jellyfin administrator to sign in its
#                owner (server/routes/auth.ts at v3.5.2). This signs in as
#                JELLYFIN_ADMIN_USER with JELLYFIN_ADMIN_PASSWORD, naming
#                Jellyfin at http://jellyfin:8096, which also makes Seerr a
#                Jellyfin key of its own, named Seerr. Seerr sends each
#                Jellyfin password typed at it to the address it was given
#                first, so one that holds another is left as it is, sent
#                nothing, and fails. SEERR_API_KEY is adopted from Seerr's
#                settings where .env holds none or Seerr refuses it, and by
#                it each film and series library Jellyfin holds is enabled
#                and the setup completed. Each Jellyfin key named Seerr but
#                the one those settings hold, a reset Seerr's, is removed.
#   Jellystat    (stats) its account and its Jellyfin are set by whoever
#                asks first while either is missing (backend/routes/auth.js
#                at 1.1.12). This makes the account JELLYSTAT_USER with
#                JELLYSTAT_PASSWORD, then gives Jellystat Jellyfin at
#                http://jellyfin:8096 by a key of its own, named Jellystat.
#                JELLYSTAT_API_KEY is made as that account, named estate,
#                where .env holds none or Jellystat refuses it, and every
#                older key named estate is removed.
#   Tdarr        (tdarr) admin's password TDARR_ADMIN_PASSWORD where it is
#                still the key, as a server made before 3.12.00 has it.
#                Then the libraries Movies and Shows at /data/media/movies
#                and /data/media/tv, with the transcode cache at /temp,
#                while Tdarr holds no library. Each takes the settings
#                Tdarr's page gives a new library at 3.14.00
#                (static/js/main.*.js), which neither scan nor watch the
#                folder, so nothing is transcoded until the household
#                chooses how.
#   Dispatcharr  (iptv) its setup makes the first administrator for whoever
#                opens it first (apps/accounts/api_views.py at v0.35.1).
#                This makes DISPATCHARR_USER with DISPATCHARR_PASSWORD. One
#                that exists is left alone, its password with it.
#   Bazarr       (subtitles) makes its key as it first starts, under auth in
#                its settings. BAZARR_API_KEY is adopted from there where
#                .env holds none or Bazarr refuses it.
#   Janitorr     (janitorr) started once the keys it reads exist:
#                JELLYFIN_API_KEY, and SEERR_API_KEY and JELLYSTAT_API_KEY
#                with those profiles on. The stack step holds it back while
#                one is empty. Its Jellyfin account is the jellyfin step's.
#                It reads its configuration as it starts, so where
#                config-render has changed it since, the stack restarts it.
#
#   sudo ./scripts/firstrun.sh
#
# An app whose setup is complete keeps its account and settings as they
# are, and one that cannot be set up fails alone, with the rest set up all
# the same. Each password and key reaches an app in a request body or header
# from inside this process, or on a standard input, never an argument, and
# each request goes straight to the published port, past any proxy the
# environment names. Root: the stack is root's Podman.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

failed=0
running() { [[ "$(pm inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == true ]]; }

# Jellystat keeps what its page sends, CryptoJS's SHA3 of the password, which
# is Keccak-512 and not hashlib's SHA3, so its own library makes it, from a
# standard input.
js_hash=""
jellystat_hash() {
  if [[ -z "${JELLYSTAT_USER:-}" || -z "${JELLYSTAT_PASSWORD:-}" ]]; then
    echo "FAIL  Jellystat's account needs JELLYSTAT_USER and JELLYSTAT_PASSWORD in .env: ./scripts/setup.sh --only env generates the password" >&2
    return 1
  fi
  js_hash="$(printf '%s' "${JELLYSTAT_PASSWORD}" | pm exec -i media-jellystat node -e '
let s = "";
process.stdin.on("data", (d) => { s += d; });
process.stdin.on("end", () => { process.stdout.write(require("crypto-js").SHA3(s).toString()); });')" || js_hash=""
  [[ "${js_hash}" =~ ^[0-9a-f]{128}$ ]] && return 0
  echo "FAIL  Jellystat's own crypto-js did not hash JELLYSTAT_PASSWORD: is media-jellystat the pinned image?" >&2
  return 1
}

# An app that is not running is left out, and no other's setup waits for it:
# each stays open to whoever reaches it first until it is done here.
apps=()
for p in requests stats tdarr iptv subtitles; do
  profile_on "${p}" || continue
  c="$(case "${p}" in requests) echo media-seerr ;; stats) echo media-jellystat ;;
       tdarr) echo media-tdarr ;; iptv) echo media-dispatcharr ;; subtitles) echo media-bazarr ;; esac)"
  if ! running "${c}"; then
    echo "FAIL  ${c} is not running, so it is not set up: make up" >&2
    failed=1
  elif [[ "${p}" == stats ]] && ! jellystat_hash; then
    failed=1
  else
    apps+=("${p}")
  fi
done

if (( ${#apps[@]} )); then
  HOST="${VM_MEDIA_HOST:?VM_MEDIA_HOST must be set in .env}" APPS="${apps[*]}" ENV_FILE="${ROOT}/.env" \
    CONFIG_ROOT="${CONFIG_ROOT:?CONFIG_ROOT must be set in .env}" \
    JF_ADMIN="${JELLYFIN_ADMIN_USER:-}" JF_PASSWORD="${JELLYFIN_ADMIN_PASSWORD:-}" JF_KEY="${JELLYFIN_API_KEY:-}" \
    SEERR_KEY="${SEERR_API_KEY:-}" JS_USER="${JELLYSTAT_USER:-}" JS_HASH="${js_hash}" \
    JS_KEY="${JELLYSTAT_API_KEY:-}" TDARR_KEY="${TDARR_API_KEY:-}" TDARR_PASSWORD="${TDARR_ADMIN_PASSWORD:-}" \
    DA_USER="${DISPATCHARR_USER:-}" DA_PASSWORD="${DISPATCHARR_PASSWORD:-}" BAZARR_KEY="${BAZARR_API_KEY:-}" \
    TOOLS="${ROOT}/../tools" python3 -I -B - <<'PY' || failed=1
import json, os, re, sys, time, urllib.error, urllib.parse, urllib.request

env = os.environ
sys.path.insert(0, env["TOOLS"])
import nofollow
apps = set(env["APPS"].split())
failed = False
JELLYFIN_CLIENT = 'MediaBrowser Client="estate", Device="media VM", DeviceId="estate-firstrun", Version="1.0"'


class Fail(Exception):
    pass


def say(tag, text):
    print("%-5s %s" % (tag, text), flush=True)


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


def app_file(*parts):
    # An app's account owns all below its folder, so it could put a link or a
    # FIFO where root reads: the file is read as ../tools/nofollow.py reads a
    # container's.
    return nofollow.read(env["CONFIG_ROOT"], *parts).decode("utf-8")


class App:
    """One app's API at its published port."""

    def __init__(self, name, base, headers=None):
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        self.name, self.base, self.headers = name, base, dict(headers or {})

    def call(self, method, path, body=None, headers=None, wait=0):
        # The stack step waits for each healthcheck, and Jellystat has none,
        # so the first call to each waits a while for the app to answer, and
        # says so once that takes longer than an app's start.
        began, told = time.monotonic(), False

        def again():
            nonlocal told
            waited = time.monotonic() - began
            if waited >= wait:
                return False
            if waited >= 20 and not told:
                told = True
                say("note", "%s does not answer yet: waiting for it, up to %d minutes" % (self.name, wait // 60))
            time.sleep(3)
            return True

        sent = {"Content-Type": "application/json", "Accept": "application/json", **self.headers, **(headers or {})}
        throttled = False
        while True:
            request = urllib.request.Request(self.base + path, method=method, headers=sent,
                                             data=None if body is None else json.dumps(body).encode())
            try:
                with self.opener.open(request, timeout=60) as response:
                    raw = response.read()
                    try:
                        return json.loads(raw) if raw.strip() else None
                    except ValueError:
                        return raw.decode(errors="replace")
            except urllib.error.HTTPError as exc:
                if exc.code in (502, 503, 504) and again():
                    continue
                if exc.code == 429 and not throttled:
                    # Dispatcharr takes three sign-ins a minute from one
                    # address (LoginRateThrottle), so a rerun waits its turn.
                    throttled = True
                    retry = exc.headers.get("Retry-After") or ""
                    time.sleep(min(int(retry) if retry.isdigit() else 60, 65))
                    continue
                raise
            except (urllib.error.URLError, ConnectionError, TimeoutError):
                if again():
                    continue
                raise


def revoke_jellyfin_keys(app, keep=None):
    """Removes each Jellyfin key named app but keep, and counts them."""
    jellyfin = App("Jellyfin", "http://%s:8096" % env["HOST"], {"Authorization": 'MediaBrowser Token="%s"' % env["JF_KEY"]})
    gone = 0
    for old in (jellyfin.call("GET", "/Auth/Keys") or {}).get("Items", []):
        if old.get("AppName") == app and old.get("AccessToken") and old["AccessToken"] != keep:
            jellyfin.call("DELETE", "/Auth/Keys/" + urllib.parse.quote(old["AccessToken"], safe=""))
            gone += 1
    return gone


def jellyfin_admin():
    if not (env["JF_ADMIN"] and env["JF_PASSWORD"]):
        raise Fail("Seerr's setup signs in as Jellyfin's administrator, and .env holds no JELLYFIN_ADMIN_USER with"
                   " JELLYFIN_ADMIN_PASSWORD: put that account's in .env, then make firstrun")
    return env["JF_ADMIN"], env["JF_PASSWORD"]


def seerr_settings():
    """The key Seerr answers to, the Jellyfin its settings name and the key it
    holds there."""
    path = os.path.join(env["CONFIG_ROOT"], "seerr", "settings.json")
    try:
        settings = json.loads(app_file("seerr", "settings.json"))
        jf = settings.get("jellyfin") or {}
        at = "http%s://%s:%s%s" % ("s" if jf.get("useSsl") else "", jf["ip"], jf.get("port"), jf.get("urlBase") or "") \
            if jf.get("ip") else ""
        return (settings.get("main") or {}).get("apiKey") or "", at, jf.get("apiKey") or ""
    except OSError as exc:
        raise Fail("%s could not be read: %s" % (path, exc.strerror))
    except (ValueError, AttributeError) as exc:
        raise Fail("%s could not be read: %s" % (path, exc))


def seerr_claim(seerr):
    # The address goes with the password every time, since Seerr refuses one
    # that names it once it holds an address, whoever gave that: the password
    # then reaches this VM's Jellyfin or none.
    admin, password = jellyfin_admin()
    try:
        seerr.call("POST", "/auth/jellyfin", {"username": admin, "password": password, "email": "", "serverType": 2,
                                              "hostname": "jellyfin", "port": 8096, "useSsl": False, "urlBase": ""})
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            raise Fail("Seerr refused JELLYFIN_ADMIN_USER with JELLYFIN_ADMIN_PASSWORD (HTTP %d): its setup takes"
                       " Jellyfin's administrator, so put that account's own in .env" % exc.code)
        # Someone came first, with an address or with Plex, and the settings
        # say which.
        if exc.code != 500 or not re.search(b"already configured|login is disabled", exc.read()):
            raise


def seerr_key(seerr, found):
    """Seerr's API by SEERR_API_KEY, or by the key its settings hold, adopted
    in its place."""
    key = env["SEERR_KEY"]
    if key:
        by_key = App("Seerr", seerr.base, {"X-Api-Key": key})
        try:
            by_key.call("GET", "/settings/main")
            say("OK", "SEERR_API_KEY is accepted")
            return by_key
        except urllib.error.HTTPError as exc:
            if exc.code not in (401, 403):
                raise
            say("note", "SEERR_API_KEY is refused, so Seerr's own is adopted in its place")
    if not re.fullmatch(r"[A-Za-z0-9+/=]{20,}", found):
        raise Fail("Seerr's settings hold no key, so no SEERR_API_KEY could be adopted")
    if found == key:
        raise Fail("Seerr refuses the key its own settings hold, so SEERR_API_KEY is left as it is")
    write_env("SEERR_API_KEY", found)
    say("SET", "SEERR_API_KEY in .env, adopted from Seerr's settings")
    return App("Seerr", seerr.base, {"X-Api-Key": found})


def seerr():
    seerr = App("Seerr", "http://%s:5055/api/v1" % env["HOST"])
    complete = (seerr.call("GET", "/settings/public", wait=180) or {}).get("initialized")
    found, at, held = seerr_settings()
    if not (complete or at):
        seerr_claim(seerr)
        found, at, held = seerr_settings()
    if at not in ("http://jellyfin:8096", "http://%s:8096" % env["HOST"]):
        folder = os.path.join(env["CONFIG_ROOT"], "seerr")
        raise Fail("Seerr's settings name %s, where this VM's is http://jellyfin:8096, so no password was sent to it."
                   " Whoever came to Seerr's setup first owns it, and each Jellyfin password typed at it goes to the"
                   " address it holds. To start it again from nothing: sudo systemctl stop media-seerr, sudo mv %s"
                   " %s.old, then make reload. If you gave it that address, put jellyfin and 8096 in Seerr's Settings,"
                   " Jellyfin, then make firstrun" % ("the Jellyfin %.200r" % at if at else "no Jellyfin", folder, folder))
    # A Seerr reset and set up again leaves its earlier key in Jellyfin.
    if held and env["JF_KEY"]:
        gone = revoke_jellyfin_keys("Seerr", keep=held)
        if gone:
            say("SET", "removed %d Jellyfin key(s) named Seerr that Seerr no longer holds" % gone)
    by_key = seerr_key(seerr, found)
    if complete:
        say("OK", "Seerr's setup is complete, and its owner and settings are left as they are")
        return
    # The key acts as Seerr's owner, who began the setup, by hand or here.
    owner = (by_key.call("GET", "/auth/me") or {}).get("jellyfinUsername")
    libraries = by_key.call("POST", "/settings/jellyfin/library/sync") or []
    for library in libraries:
        if not library.get("enabled"):
            by_key.call("PUT", "/settings/jellyfin/library/" + urllib.parse.quote(library["id"], safe=""),
                        {"enabled": True})
    if not (by_key.call("POST", "/settings/initialize") or {}).get("initialized"):
        raise Fail("Seerr did not complete its setup when asked")
    say("SET", "Seerr's setup, owned by Jellyfin's %s, with %s" % (
        owner, ", ".join(l.get("name", "?") for l in libraries) or "no library Jellyfin holds yet"))


def jellystat():
    stat = App("Jellystat", "http://%s:3000" % env["HOST"])
    user, hashed = env["JS_USER"], env["JS_HASH"]
    state = (stat.call("GET", "/auth/isConfigured", wait=180) or {}).get("state")
    if state not in (0, 1, 2):
        raise Fail("Jellystat answered its configuration state with %r" % state)
    token = None
    if state < 2:
        # The account first: with none, Jellystat stores Jellyfin's details
        # in a row the account's insert then collides with.
        if not env["JF_KEY"]:
            raise Fail("Jellystat's key for Jellyfin is made with JELLYFIN_API_KEY, which is empty: make jellyfin makes"
                       " it, then make firstrun")
        jellyfin = App("Jellyfin", "http://%s:8096" % env["HOST"], {"Authorization": 'MediaBrowser Token="%s"' % env["JF_KEY"]})
        token = stat.call("POST", "/auth/createuser", {"username": user, "password": hashed})["token"]
        # Jellystat holds no key yet, so any named Jellystat is a run's that
        # stopped short, or a reset Jellystat's, used by nothing
        # (ApiKeyController.cs, RevokeKey).
        revoke_jellyfin_keys("Jellystat")
        jellyfin.call("POST", "/Auth/Keys?app=Jellystat")
        made = [k for k in (jellyfin.call("GET", "/Auth/Keys") or {}).get("Items", [])
                if k.get("AppName") == "Jellystat" and k.get("AccessToken")]
        if not made:
            raise Fail("Jellyfin made no key named Jellystat when asked")
        try:
            newest = max(made, key=lambda k: k.get("DateCreated") or "")["AccessToken"]
            stat.call("POST", "/auth/configSetup", {"JF_HOST": "http://jellyfin:8096", "JF_API_KEY": newest})
        except urllib.error.HTTPError as exc:
            raise Fail("Jellystat could not reach Jellyfin at http://jellyfin:8096 with its key (HTTP %d)" % exc.code)
        if (stat.call("GET", "/auth/isConfigured") or {}).get("state") != 2:
            raise Fail("Jellystat is not configured after its setup")
        say("SET", "Jellystat's account %s, and Jellyfin at http://jellyfin:8096 by its key Jellystat" % user)
    else:
        say("OK", "Jellystat's setup is complete, and its account and Jellyfin are left as they are")
    key = env["JS_KEY"]
    if key:
        try:
            App("Jellystat", stat.base, {"x-api-token": key}).call("GET", "/api/keys")
            say("OK", "JELLYSTAT_API_KEY is accepted")
            return
        except urllib.error.HTTPError as exc:
            if exc.code not in (401, 403, 404):
                raise
            say("note", "JELLYSTAT_API_KEY is refused, so another is made in its place")
    if token is None:
        try:
            token = stat.call("POST", "/auth/login", {"username": user, "password": hashed})["token"]
        except urllib.error.HTTPError as exc:
            if exc.code != 401:
                raise
            raise Fail("Jellystat refused JELLYSTAT_USER with JELLYSTAT_PASSWORD, so no key could be made: put its own"
                       " in .env, or a key from Jellystat's Settings, API Keys in JELLYSTAT_API_KEY")
    keys = App("Jellystat", stat.base, {"Authorization": "Bearer " + token})
    before = {k.get("key") for k in keys.call("GET", "/api/keys") or [] if k.get("name") == "estate"}
    made = [k for k in keys.call("POST", "/api/keys", {"name": "estate"}) or []
            if k.get("name") == "estate" and k.get("key") not in before]
    if len(made) != 1:
        raise Fail("Jellystat made no key named estate when asked")
    write_env("JELLYSTAT_API_KEY", made[0]["key"])
    say("SET", "JELLYSTAT_API_KEY in .env, Jellystat's key estate")
    for old in before:
        keys.call("DELETE", "/api/keys", {"key": old})
    if before:
        say("SET", "removed %d older key(s) named estate" % len(before))


def tdarr_library(name, folder, priority):
    # The library Tdarr's page adds at 3.14.00 (static/js/main.*.js), with
    # its name, folder, cache and time.
    days = ("Sun", "Mon", "Tue", "Wed", "Thur", "Fri", "Sat")
    plugins = ("Tdarr_Plugin_MC93_MigzImageRemoval", True), ("Tdarr_Plugin_lmg1_Reorder_Streams", True), \
              ("Tdarr_Plugin_MC93_Migz1FFMPEG_CPU", True), ("Tdarr_Plugin_MC93_Migz1FFMPEG", False), \
              ("Tdarr_Plugin_a9he_New_file_size_check", True)
    return {
        "name": name, "folder": folder, "foldersToIgnore": "", "foldersToIgnoreCaseInsensitive": False,
        "folderWatchScanInterval": 30, "scannerThreadCount": 2, "cache": "/temp", "output": "",
        "folderToFolderConversion": False, "folderToFolderConversionDeleteSource": False,
        "folderToFolderRecordHistory": True, "copyIfConditionsMet": False, "container": ".mkv",
        "containerFilter": "mkv,mp4,mov,m4v,mpg,mpeg,avi,flv,webm,wmv,vob,evo,iso,m2ts,ts",
        "createdAt": int(time.time() * 1000), "folderWatching": False, "useFsEvents": False,
        "scheduledScanFindNew": False, "processLibrary": True, "processTranscodes": True,
        "processHealthChecks": True, "scanOnStart": False, "exifToolScan": True, "mediaInfoScan": True,
        "ffprobeShowData": False, "isDirectoryLibrary": False, "closedCaptionScan": False, "scanButtons": True,
        "scanFound": "", "navItemSelected": "navSourceFolder",
        "pluginIDs": [{"_id": "plugin%d" % (n + 1), "id": p, "checked": on, "source": "Community", "priority": n,
                       "InputsDB": {}} for n, (p, on) in enumerate(plugins)],
        "pluginCommunity": True, "handbrake": True, "ffmpeg": False, "handbrakescan": True, "ffmpegscan": False,
        "preset": '-Z "Very Fast 1080p30"',
        "decisionMaker": {
            "settingsPlugin": True, "settingsFlows": False, "settingsVideo": False, "videoExcludeSwitch": True,
            "video_codec_names_exclude": [{"codec": "hevc", "checked": False}, {"codec": "h264", "checked": True}],
            "video_size_range_include": {"min": 0, "max": 100000},
            "video_height_range_include": {"min": 0, "max": 3000},
            "video_width_range_include": {"min": 0, "max": 4000},
            "settingsAudio": False, "audioExcludeSwitch": True,
            "audio_codec_names_exclude": [{"codec": "mp3", "checked": True}, {"codec": "aac", "checked": False}],
            "audio_size_range_include": {"min": 0, "max": 10}},
        "schedule": [{"_id": "%s:%02d-%02d" % (d, h, (h + 1) % 24), "checked": True} for d in days for h in range(24)],
        "totalHealthCheckCount": 0, "totalTranscodeCount": 0, "sizeDiff": 0, "holdNewFiles": False,
        "holdFor": 3600, "holdForDisplayUnit": "hours", "pluginStackOverview": True, "filterResolutionsSkip": "",
        "filterCodecsSkip": "", "filterContainersSkip": "", "filterHardlinked": False,
        "processPluginsSequentially": True, "priority": priority}


def tdarr_login(tdarr, password):
    """admin's session token for this password, or None where Tdarr refuses it."""
    try:
        return (tdarr.call("POST", "/public/auth/login", {"username": "admin", "password": password}, wait=180)
                or {}).get("token")
    except urllib.error.HTTPError as exc:
        if exc.code == 401:
            return None
        raise


def tdarr_admin(tdarr):
    # Before 3.12.00 Tdarr made admin with the seeded key as its password, so
    # whoever holds the key, every script here among them, could sign in as
    # admin. It now takes seededAdminPassword, and a server made before is
    # given it here, by admin's own request (auth/reset-password at 3.14.00).
    if not env["TDARR_PASSWORD"]:
        raise Fail("Tdarr's admin needs TDARR_ADMIN_PASSWORD in .env: ./scripts/setup.sh --only env generates it")
    if tdarr_login(tdarr, env["TDARR_PASSWORD"]):
        say("OK", "Tdarr's admin signs in with TDARR_ADMIN_PASSWORD, not the key")
        return
    token = tdarr_login(tdarr, env["TDARR_KEY"])
    if not token:
        say("note", "Tdarr's admin takes neither TDARR_ADMIN_PASSWORD nor the key: its password was changed in"
                    " Tdarr, and is left as it is")
        return
    tdarr.call("POST", "/auth/reset-password", {"oldPassword": env["TDARR_KEY"], "password": env["TDARR_PASSWORD"]},
               {"Authorization": "Bearer " + token})
    if not tdarr_login(tdarr, env["TDARR_PASSWORD"]) or tdarr_login(tdarr, env["TDARR_KEY"]):
        raise Fail("Tdarr's admin still signs in with the key, or not with TDARR_ADMIN_PASSWORD, after the change")
    say("SET", "Tdarr's admin password to TDARR_ADMIN_PASSWORD, so the key no longer signs in as admin")


def tdarr():
    tdarr = App("Tdarr", "http://%s:8265/api/v2" % env["HOST"], {"x-api-key": env["TDARR_KEY"]})
    tdarr_admin(tdarr)

    def db(mode, doc=None, obj=None):
        # A docID present must be a string, so getAll sends none.
        data = {"collection": "LibrarySettingsJSONDB", "mode": mode}
        if doc is not None:
            data.update(docID=doc, obj=obj)
        return tdarr.call("POST", "/cruddb", {"data": data}, wait=180 if mode == "getAll" else 0)

    have = db("getAll") or []
    if have:
        folders = {(l.get("folder") or "").rstrip("/") for l in have}
        for name, folder in (("Movies", "/data/media/movies"), ("Shows", "/data/media/tv")):
            if folder in folders:
                say("OK", "a Tdarr library holds %s" % folder)
            else:
                say("note", "no Tdarr library holds %s: add one in Tdarr if it was not removed on purpose" % folder)
        return
    alphabet = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_-"
    for n, (name, folder) in enumerate((("Movies", "/data/media/movies"), ("Shows", "/data/media/tv"))):
        doc = "".join(alphabet[b % 64] for b in os.urandom(10))
        db("insert", doc, dict(tdarr_library(name, folder, n), _id=doc))
    held = {(l.get("folder") or "").rstrip("/") for l in db("getAll") or []}
    if not {"/data/media/movies", "/data/media/tv"} <= held:
        raise Fail("Tdarr holds no library at /data/media/movies or /data/media/tv after adding them")
    say("SET", "Tdarr's libraries Movies and Shows, with the transcode cache at /temp, unscanned")


def dispatcharr():
    disp = App("Dispatcharr", "http://%s:9191/api/accounts" % env["HOST"])
    user, password = env["DA_USER"], env["DA_PASSWORD"]
    if not (user and password):
        raise Fail("Dispatcharr's account needs DISPATCHARR_USER and DISPATCHARR_PASSWORD in .env:"
                   " ./scripts/setup.sh --only env generates the password")
    status = disp.call("GET", "/initialize-superuser/", wait=300) or {}
    if not status.get("superuser_exists"):
        made = disp.call("POST", "/initialize-superuser/", {"username": user, "password": password}) or {}
        if not made.get("superuser_exists"):
            raise Fail("Dispatcharr made no administrator when asked: %s" % (made.get("error") or made))
        say("SET", "Dispatcharr's administrator %s" % user)
        return
    try:
        disp.call("POST", "/token/", {"username": user, "password": password})
        say("OK", "Dispatcharr's administrator %s signs in with DISPATCHARR_PASSWORD" % user)
    except urllib.error.HTTPError as exc:
        if exc.code not in (400, 401):
            raise
        say("note", "Dispatcharr holds an administrator, and DISPATCHARR_USER with DISPATCHARR_PASSWORD does not sign"
            " in: one made or changed in Dispatcharr stays as it is, and belongs in .env too")


def bazarr():
    key = env["BAZARR_KEY"]
    if key:
        try:
            App("Bazarr", "http://%s:6767/api" % env["HOST"], {"X-API-KEY": key}).call("GET", "/system/status", wait=180)
            say("OK", "BAZARR_API_KEY is accepted")
            return
        except urllib.error.HTTPError as exc:
            if exc.code != 401:
                raise
            say("note", "BAZARR_API_KEY is refused, so Bazarr's own is adopted in its place")
    # Bazarr makes its key as it first starts, and keeps the one it answers
    # to under auth in its settings.
    path = os.path.join(env["CONFIG_ROOT"], "bazarr", "config", "config.yaml")
    try:
        text = app_file("bazarr", "config", "config.yaml")
    except OSError as exc:
        raise Fail("%s could not be read, so no BAZARR_API_KEY could be adopted: %s" % (path, exc.strerror))
    found = re.search(r"^auth:[ \t]*\n(?:[ \t]+.*\n)*?[ \t]+apikey:[ \t]*(['\"]?)([0-9a-f]{32})\1[ \t]*$", text, re.M)
    if not found:
        raise Fail("%s holds no key, so no BAZARR_API_KEY could be adopted" % path)
    if found.group(2) == key:
        raise Fail("Bazarr refuses the key its own settings hold, so BAZARR_API_KEY is left as it is")
    write_env("BAZARR_API_KEY", found.group(2))
    say("SET", "BAZARR_API_KEY in .env, adopted from Bazarr's settings")


for profile, run in (("requests", seerr), ("stats", jellystat), ("tdarr", tdarr), ("iptv", dispatcharr),
                     ("subtitles", bazarr)):
    if profile not in apps:
        continue
    try:
        run()
    except Fail as exc:
        failed = True
        say("FAIL", str(exc))
    except urllib.error.HTTPError as exc:
        failed = True
        say("FAIL", "%s answered HTTP %d to %s" % (run.__name__.capitalize(), exc.code, urllib.parse.urlsplit(exc.url).path))
    except (urllib.error.URLError, OSError, ValueError, KeyError, TypeError) as exc:
        failed = True
        say("FAIL", "%s's API could not be used: %s" % (run.__name__.capitalize(), exc))
sys.exit(1 if failed else 0)
PY
fi

# Janitorr reads a key from each app it cleans up after, and its
# configuration cannot be rendered until each is in .env, so the stack step
# leaves it stopped until then. The up below renders it again, then starts
# Janitorr, or restarts it where the render has changed since it started:
# a key or password made or replaced since (STACK_RENDERED in lib.sh).
if profile_on janitorr; then
  load_env "${ROOT}/.env"
  waiting=()
  [[ -n "${JELLYFIN_API_KEY:-}" ]] || waiting+=(JELLYFIN_API_KEY)
  if profile_on requests && [[ -z "${SEERR_API_KEY:-}" ]]; then waiting+=(SEERR_API_KEY); fi
  if profile_on stats && [[ -z "${JELLYSTAT_API_KEY:-}" ]]; then waiting+=(JELLYSTAT_API_KEY); fi
  if (( ${#waiting[@]} )); then
    echo "FAIL  Janitorr waits for ${waiting[*]}, so it is neither started nor restarted" >&2
    failed=1
  else
    before=""
    if running media-janitorr; then
      before="$(pm inspect -f '{{.State.StartedAt.Unix}}' media-janitorr 2>/dev/null)" || before=""
    fi
    if ! "${ROOT}/../tools/stack.sh" "${ROOT}" up janitorr; then
      echo "FAIL  Janitorr could not be brought up with the keys .env holds" >&2
      failed=1
    elif [[ -z "${before}" ]]; then
      echo "SET   Janitorr started, now that every key it reads is in .env"
    elif [[ "$(pm inspect -f '{{.State.StartedAt.Unix}}' media-janitorr 2>/dev/null)" != "${before}" ]]; then
      echo "SET   Janitorr restarted, since its configuration changed after it started"
    else
      echo "OK    Janitorr runs with the keys .env holds"
    fi
  fi
fi
exit "${failed}"
