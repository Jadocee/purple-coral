#!/usr/bin/env bash
# The download side's wiring, as config/static/downloads/downloads.yaml
# declares it, through each app's own API:
#
#   the login of Prowlarr and each *arr, ARR_USER with ARR_PASSWORD, where an
#     app has none yet. With Forms required from .env (section 5) and no
#     account, an app's page admits no one and its host settings take no
#     change, so this comes first. A login that exists is left alone, its
#     password with it, whatever .env holds.
#   qBittorrent's categories, each saving under /data/torrents, with
#     automatic torrent management on and its default save path there, and
#     the file names it never downloads.
#   qBittorrent's working hours: its alternative speed limits,
#     QBITTORRENT_WORK_UP_LIMIT and QBITTORRENT_WORK_DOWN_LIMIT from .env,
#     and its scheduler, which holds it to them on the days and between the
#     times working_hours gives.
#   each *arr's root folder, hardlinks and completed download handling on,
#     and its qBittorrent client, signed in by qBittorrent's API key, sending
#     to its category and removing a torrent once it is imported or failed.
#   Prowlarr's application for each *arr that runs, its own qBittorrent
#     client, its FlareSolverr proxy with the flaresolverr profile on, and
#     the declared indexers, tagged declared, which Prowlarr hands every *arr
#     with their priority and minimum seeders. A definition of the estate's
#     own, from config/static/prowlarr, is read again first.
#   each *arr's release profile for an indexer whose releases it refuses by
#     words, and its Jellyfin connection once JELLYFIN_API_KEY exists.
#   Profilarr's login, its profile database at the declared branch, and its
#     Sonarr and Radarr, synced with the declared quality profiles, with the
#     profilarr profile on.
#   Seerr's Radarr and Sonarr, with the requests profile on, once Seerr's own
#     setup is done and SEERR_API_KEY exists, and its local sign-in.
#   Bazarr's login, its Sonarr and Radarr, a language profile for each new
#     series and film, and its providers, with the subtitles profile on, once
#     BAZARR_API_KEY exists.
#   qui's instance, qBittorrent by its API key with the downloads at
#     qBittorrent's own path, and its orphan scan's grace and auto-cleanup,
#     with the qui profile on.
#   SABnzbd, with the usenet profile on: its login, its folders under
#     /data/usenet, the extensions it refuses, a category for each of
#     qBittorrent's, and the household's news servers from .env, over TLS
#     with the certificate checked strictly. Then each *arr's SABnzbd client
#     and Prowlarr's, by its API key, in the same categories.
#   slskd, with the soulseek profile on, which its rendered configuration
#     declares, so nothing is set there: whether it is signed in to Soulseek,
#     and that it shares nothing and keeps its own settings out of reach.
#
# What the file does not name is left alone: another category, root folder or
# client, an indexer made in Prowlarr's UI, another release profile or
# connection, or another server in Seerr. An indexer tagged declared that the
# file no longer names is removed. Each app tests what it is given as it saves
# it, the client against qBittorrent, an application against its *arr,
# Jellyfin's connection against Jellyfin, so a save that fails names what
# failed and changes nothing.
#
# An indexer is tested against its site, through the tunnel, and kept whatever
# its site answers. Nobody here can mend a site that is down or that Cloudflare
# keeps Prowlarr from, and Prowlarr asks it again by itself, so it is a note
# and never a failure. An account or a setting the site refuses is one.
#
# Converging exits 0 with all of it in place, 1 where something on this VM is
# wrong, and 3 where all that is missing waits for something outside that did
# not answer, such as Profilarr's database on GitHub. The last lines name each
# again. --check exits 0 or 1.
#
#   ./scripts/downloads.sh              converge
#   ./scripts/downloads.sh --check      compare, change nothing. What make smoke runs
#   ./scripts/downloads.sh --expected   check the declaration alone, asking no app.
#                                       What validate.sh runs
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=converge
case "${1:-}" in
  --check) mode=check ;;
  --expected) mode=expected ;;
  '') ;;
  *) echo "usage: $0 [--check | --expected]" >&2; exit 2 ;;
esac
load_env "${ROOT}/.env"

# The data directories host-prep.sh makes, as the containers see them.
dirs="$(DATA_ROOT=/data CONFIG_ROOT=/config media_dirs | grep '^/data/')"

MODE="${mode}" DECL="${ROOT}/config/static/downloads/downloads.yaml" STACK="${ROOT}/stacks/vpn.yaml" DIRS="${dirs}" \
FORKS="${ROOT}/config/static/prowlarr" SLSKD_TEMPLATE="${ROOT}/config/templates/slskd/slskd.yml.tmpl" python3 - <<'PY'
import datetime, glob, json, os, re, sys, time, urllib.error, urllib.parse, urllib.request, zoneinfo
import yaml

env = os.environ
check = env["MODE"] == "check"
decl = yaml.safe_load(open(env["DECL"], encoding="utf-8")) or {}
host = env.get("VM_MEDIA_HOST", "")
profiles = {p.strip() for p in env.get("COMPOSE_PROFILES", "").split(",") if p.strip()}
# What is not in place: through a fault here, or for want of an answer from
# outside. And what is in place, whose site does not answer.
failed, waiting, silent = [], [], []

ARRS = {
    "sonarr": dict(port=8989, api="v3", key="SONARR_API_KEY", title="Sonarr", kind="Sonarr",
                   category="tvCategory", imported="tvImportedCategory", search="tvSearchParams"),
    "radarr": dict(port=7878, api="v3", key="RADARR_API_KEY", title="Radarr", kind="Radarr",
                   category="movieCategory", imported="movieImportedCategory", search="movieSearchParams"),
    "lidarr": dict(port=8686, api="v1", key="LIDARR_API_KEY", title="Lidarr", kind="Lidarr",
                   category="musicCategory", imported="musicImportedCategory", search="musicSearchParams"),
    # Bookshelf is Readarr's fork, and keeps Readarr's names for its client's
    # fields and for Prowlarr's application.
    "bookshelf": dict(port=8787, api="v1", key="BOOKSHELF_API_KEY", title="Bookshelf", kind="Readarr",
                      category="musicCategory", imported="musicImportedCategory", search="bookSearchParams"),
}
PROWLARR = dict(port=9696, api="v1", key="PROWLARR_API_KEY", title="Prowlarr")
CLIENT = "qBittorrent"
FLARESOLVERR = "FlareSolverr"
JELLYFIN = "Jellyfin"
MASKED = "********"
# The *arrs whose libraries Jellyfin serves, and whose Emby / Jellyfin
# connection, MediaBrowser, tells it of each change to their files.
JELLYFIN_ARRS = ("sonarr", "radarr", "lidarr")
JELLYFIN_EVENTS = ("onDownload", "onReleaseImport", "onUpgrade", "onRename", "onSeriesDelete", "onEpisodeFileDelete",
                   "onEpisodeFileDeleteForUpgrade", "onMovieDelete", "onMovieFileDelete", "onMovieFileDeleteForUpgrade",
                   "onAlbumDelete", "onArtistDelete", "onTrackRetag")
# Release profiles keep a name in Sonarr and Radarr alone. Lidarr's and
# Bookshelf's are known by the indexer they are given for.
NAMED_PROFILES = ("sonarr", "radarr")
SEERR = dict(port=5055, title="Seerr")
PROFILARR = dict(port=6868, title="Profilarr")
BAZARR = dict(port=6767, title="Bazarr")
QUI = dict(port=7476, title="qui")
SAB = dict(port=8085, title="SABnzbd")
SAB_CLIENT = "SABnzbd"
SLSKD = dict(port=5030, title="slskd")
# Seerr's media server type for Jellyfin (server/constants/server.ts).
SEERR_JELLYFIN = 2
# qBittorrent's scheduler days, Scheduler::Days (src/base/preferences.h at
# 5.3.2), and the ISO weekdays each covers.
DAYS = {"every_day": 0, "weekdays": 1, "weekends": 2, "monday": 3, "tuesday": 4, "wednesday": 5, "thursday": 6,
        "friday": 7, "saturday": 8, "sunday": 9}
WEEKDAYS = {"every_day": set(range(1, 8)), "weekdays": set(range(1, 6)), "weekends": {6, 7}}
# In KiB/s, as qBittorrent's options show them. Absent means .env.example's
# default, and present and empty no limit.
WORK_LIMITS = {"QBITTORRENT_WORK_UP_LIMIT": "250", "QBITTORRENT_WORK_DOWN_LIMIT": "2500"}
work_limit = lambda name: env.get(name, WORK_LIMITS[name])


def say(kind, text, where=None):
    """A line, shown as it happens, since some of what follows waits minutes. The end names it again under
    where it is kept, a FAIL among the faults here unless told otherwise."""
    print("%-6s%s" % (kind, text), flush=True)
    if where is not None or kind == "FAIL":
        (failed if where is None else where).append(text)


class Refused(Exception):
    """An app's refusal, in its own words, and the settings it names as at fault."""
    def __init__(self, text, code=None, settings=()):
        super().__init__(text)
        self.code, self.settings = code, settings


def bare(text):
    """What an app says of a request that failed, without the address it asked, which can hold an account's key or its
    password."""
    return re.sub(r" \[[A-Z]+\] at \[.*", "", text)


def refusal(error):
    text, settings = None, ()
    try:
        body = json.loads(error.read() or b"null")
    except ValueError:
        body = None
    if isinstance(body, list):
        found = [x for x in body if isinstance(x, dict)]
        text = ", ".join(str(x.get("errorMessage") or x) for x in found)
        settings = [x["propertyName"] for x in found if x.get("propertyName")]
    elif isinstance(body, dict):
        text = body.get("message") or body.get("error")
    return Refused(bare(str(text or "HTTP %d" % error.code)), error.code, settings)


def call(app, path, method="GET", body=None, timeout=None):
    url = "http://%s:%d/api/%s%s" % (host, app["port"], app["api"], path)
    request = urllib.request.Request(url, method=method, data=None if body is None else json.dumps(body).encode(),
                                     headers={"X-Api-Key": env[app["key"]], "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=timeout or (300 if method != "GET" else 90)) as response:
            raw = response.read()
    except urllib.error.HTTPError as error:
        raise refusal(error) from None
    except OSError as error:
        raise Refused("%s did not answer at %s:%d: %s" % (app["title"], host, app["port"], error)) from None
    return json.loads(raw) if raw.strip() else None


def qbt(path, form=None):
    request = urllib.request.Request("http://%s:8080/api/v2%s" % (host, path),
                                     data=None if form is None else urllib.parse.urlencode(form).encode(),
                                     headers={"Authorization": "Bearer " + env["QBITTORRENT_API_KEY"]})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            raw = response.read()
    except urllib.error.HTTPError as error:
        raise Refused("qBittorrent answered %d to %s" % (error.code, path)) from None
    except OSError as error:
        raise Refused("qBittorrent did not answer at %s:8080: %s" % (host, error)) from None
    try:
        return json.loads(raw) if raw.strip() else None
    except ValueError:
        return raw.decode(errors="replace")


def fields(item):
    return {f["name"]: f.get("value") for f in item.get("fields", [])}


def with_fields(item, values):
    """The item with these fields set, every other field as it was."""
    out = dict(item)
    out["fields"] = [dict(f, value=values[f["name"]]) if f["name"] in values else f for f in item.get("fields", [])]
    missing = sorted(set(values) - {f["name"] for f in item.get("fields", [])})
    if missing:
        raise Refused("it has no field %s" % ", ".join(missing))
    return out


def same(a, b):
    """Equal as an app keeps it: an empty value and none are one."""
    return a == b or (a in (None, "") and b in (None, ""))


def differs(have, top, values):
    """What a saved item holds otherwise than wanted, a secret it masks aside."""
    seen = fields(have)
    wrong = [k for k, v in top.items() if have.get(k) != v]
    wrong += [k for k, v in values.items() if seen.get(k) != MASKED and not same(seen.get(k), v)]
    return sorted(wrong)


def tested(app, path, item):
    """Whether the app's own test passes on what it holds, a masked secret its stored one."""
    try:
        call(app, path + "/test", "POST", item)
        return None
    except Refused as error:
        return str(error) or "its test failed"


def resolve(value):
    """A declared value with each ${NAME} read from .env."""
    if not isinstance(value, str):
        return value
    def one(match):
        name = match.group(1)
        if not env.get(name):
            raise Refused("${%s} is empty or absent in .env" % name)
        return env[name]
    return re.sub(r"\$\{([A-Z][A-Z0-9_]*)\}", one, value)


def enabled(spec):
    return not spec.get("profile") or spec["profile"] in profiles


def seerr(path, method="GET", body=None, key=True):
    url = "http://%s:%d/api/v1%s" % (host, SEERR["port"], path)
    headers = {"Content-Type": "application/json"}
    if key:
        headers["X-Api-Key"] = env.get("SEERR_API_KEY", "")
    request = urllib.request.Request(url, method=method, headers=headers,
                                     data=None if body is None else json.dumps(body).encode())
    try:
        with urllib.request.urlopen(request, timeout=90) as response:
            raw = response.read()
    except urllib.error.HTTPError as error:
        raise refusal(error) from None
    except OSError as error:
        raise Refused("Seerr did not answer at %s:%d: %s" % (host, SEERR["port"], error)) from None
    return json.loads(raw) if raw.strip() else None


def profilarr_session():
    """An opener that keeps Profilarr's session cookie, which its API takes as it takes its key."""
    import http.cookiejar
    return urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
                                       urllib.request.ProxyHandler({}))


def profilarr(opener, path, method="GET", body=None):
    url = "http://%s:%d/api%s" % (host, PROFILARR["port"], path)
    request = urllib.request.Request(url, method=method, headers={"Content-Type": "application/json"},
                                     data=None if body is None else json.dumps(body).encode())
    try:
        with opener.open(request, timeout=600) as response:
            raw = response.read()
    except urllib.error.HTTPError as error:
        raise refusal(error) from None
    except OSError as error:
        raise Refused("Profilarr did not answer at %s:%d: %s" % (host, PROFILARR["port"], error)) from None
    return json.loads(raw) if raw.strip() else None


def bazarr(path, form=None):
    """Bazarr's API by its key: a GET, or a POST of form fields, a list giving a field several values."""
    url = "http://%s:%d/api%s" % (host, BAZARR["port"], path)
    data = None if form is None else urllib.parse.urlencode(form, doseq=True).encode()
    request = urllib.request.Request(url, method="GET" if form is None else "POST", data=data,
                                     headers={"X-API-KEY": env.get("BAZARR_API_KEY", "")})
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            raw = response.read()
    except urllib.error.HTTPError as error:
        raise refusal(error) from None
    except OSError as error:
        raise Refused("Bazarr did not answer at %s:%d: %s" % (host, BAZARR["port"], error)) from None
    try:
        return json.loads(raw) if raw.strip() else None
    except ValueError:
        return raw.decode(errors="replace")


def qui(cookie, path, method="GET", body=None):
    """qui's API by its session. Its cookie is Secure, and this reaches qui over the VM's own HTTP, where a
    cookie jar would never send it back, so the session is carried here instead. Changes need the header
    its browser sends."""
    headers = {"Content-Type": "application/json", "X-Requested-With": "XMLHttpRequest"}
    if cookie:
        headers["Cookie"] = "; ".join("%s=%s" % pair for pair in sorted(cookie.items()))
    request = urllib.request.Request("http://%s:%d/api%s" % (host, QUI["port"], path), method=method, headers=headers,
                                     data=None if body is None else json.dumps(body).encode())
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            for line in response.headers.get_all("Set-Cookie") or []:
                name, _, rest = line.partition("=")
                cookie[name.strip()] = rest.split(";", 1)[0]
            raw = response.read()
    except urllib.error.HTTPError as error:
        raise refusal(error) from None
    except OSError as error:
        raise Refused("qui did not answer at %s:%d: %s" % (host, QUI["port"], error)) from None
    return json.loads(raw) if raw.strip() else None


def sab(mode, **params):
    """SABnzbd's API by its key, every parameter in the body rather than a URL any log would keep."""
    form = dict(params, mode=mode, output="json", apikey=env.get("SABNZBD_API_KEY", ""))
    request = urllib.request.Request("http://%s:%d/api" % (host, SAB["port"]),
                                     data=urllib.parse.urlencode(form, doseq=True).encode())
    try:
        with urllib.request.urlopen(request, timeout=120) as response:
            raw = response.read()
    except urllib.error.HTTPError as error:
        raise Refused("SABnzbd answered %d to %s" % (error.code, mode), error.code) from None
    except OSError as error:
        raise Refused("SABnzbd did not answer at %s:%d: %s" % (host, SAB["port"], error)) from None
    try:
        out = json.loads(raw) if raw.strip() else {}
    except ValueError:
        raise Refused("SABnzbd answered %s with no JSON: %s" % (mode, raw[:80].decode(errors="replace"))) from None
    if isinstance(out, dict) and out.get("status") is False:
        raise Refused("SABnzbd refused %s: %s" % (mode, out.get("error") or "no reason given"))
    return out


def slskd(token, path):
    """slskd's API, by the session its login gives, or its login itself without one."""
    headers = {"Content-Type": "application/json"}
    body = None
    if token:
        headers["Authorization"] = "Bearer " + token
    else:
        body = json.dumps({"username": env.get("ARR_USER", ""), "password": env.get("ARR_PASSWORD", "")}).encode()
    request = urllib.request.Request("http://%s:%d/api/v0%s" % (host, SLSKD["port"], path), data=body, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            raw = response.read()
    except urllib.error.HTTPError as error:
        raise Refused("slskd answered %d to %s" % (error.code, path), error.code) from None
    except OSError as error:
        raise Refused("slskd did not answer at %s:%d: %s" % (host, SLSKD["port"], error)) from None
    return json.loads(raw) if raw.strip() else None


def extensions(patterns):
    """The extensions excluded_files names as *.<extension>, as SABnzbd keeps them."""
    return sorted({x[2:].lower() for x in patterns or [] if re.fullmatch(r"\*\.[A-Za-z0-9]+", x)})


def forks():
    """The definitions the estate keeps for Prowlarr, by file name, as config/static/prowlarr holds them."""
    out = {}
    for path in sorted(glob.glob(os.path.join(env["FORKS"], "*"))):
        stem, ext = os.path.splitext(os.path.basename(path))
        try:
            out[stem] = (ext, yaml.safe_load(open(path, encoding="utf-8")) or {})
        except (OSError, yaml.YAMLError) as error:
            out[stem] = (ext, error)
    return out


# ------------------------------------------------------------ the declaration
# Read before anything is asked of an app, so a declaration that could not
# converge changes nothing.
def declaration():
    problems = []
    stack = (yaml.safe_load(open(env["STACK"], encoding="utf-8")) or {}).get("services") or {}
    dirs = set(env["DIRS"].split())
    known = {"seeding", "working_hours", "categories", "excluded_files", "prowlarr", "arrs", "indexers", "quality",
             "requests", "subtitles", "qui", "usenet"}
    unknown = sorted(set(decl) - known)
    if unknown:
        problems.append("it holds %s, which nothing reads: %s alone" % (", ".join(unknown), ", ".join(sorted(known))))
    seeding = decl.get("seeding", True)
    if not isinstance(seeding, bool):
        problems.append("seeding is true or false")
    ratio_given = env.get("QBITTORRENT_SEED_RATIO", "0")
    try:
        seeds = float(ratio_given or "0") != 0
    except ValueError:
        seeds = True
    if seeding is False and seeds:
        problems.append("seeding is false, and QBITTORRENT_SEED_RATIO is %s, at which qBittorrent seeds each torrent"
                        " on: make it 0" % ratio_given)
    hours = decl.get("working_hours")
    clock = lambda v: isinstance(v, str) and re.fullmatch(r"([01][0-9]|2[0-3]):[0-5][0-9]", v)
    if hours is None:
        pass
    elif not isinstance(hours, dict) or set(hours) != {"days", "from", "to"}:
        problems.append("working_hours gives days, from and to, and nothing else")
    elif not isinstance(hours["days"], str) or hours["days"] not in DAYS:
        problems.append("working_hours' days is one of %s" % ", ".join(DAYS))
    elif not clock(hours["from"]) or not clock(hours["to"]):
        problems.append('working_hours\' from and to are quoted times of day such as "08:30": unquoted, YAML reads'
                        " 19:00 as the number 1140")
    elif hours["from"] >= hours["to"]:
        problems.append("working_hours' from is earlier than its to: qBittorrent reads a span past midnight as its"
                        " alternative limits all day on each day the span does not name (bandwidthscheduler.cpp)")
    # qBittorrent takes each in bytes a second, as a 32-bit int.
    for name in WORK_LIMITS if hours is not None else ():
        given = work_limit(name)
        if given and not (re.fullmatch(r"[0-9]+", given) and int(given) <= 2097151):
            problems.append("%s in .env is a speed in KiB/s, a whole number up to 2097151, or empty for no limit"
                            % name)
    excluded = decl.get("excluded_files")
    if excluded is not None and (not isinstance(excluded, list) or not excluded or not all(
            isinstance(x, str) and x.strip() == x and x and "\n" not in x for x in excluded)):
        problems.append("excluded_files is a list of at least one file name pattern, none empty, padded or on two"
                        " lines. Left out, qBittorrent keeps its own")
    categories = decl.get("categories") or {}
    for name, path in categories.items():
        if not re.fullmatch(r"[a-z0-9-]+", str(name)) or path != "/data/torrents/%s" % name or path not in dirs:
            problems.append("the category %s saves to %s: each saves to /data/torrents/<its name>, a directory"
                            " host-prep.sh makes" % (name, path))
    prowlarr_spec = decl.get("prowlarr")
    if prowlarr_spec is not None and (not isinstance(prowlarr_spec, dict) or set(prowlarr_spec) != {"category"}
                                      or prowlarr_spec["category"] not in categories):
        problems.append("prowlarr gives category alone, one of those categories declares, for its own client")
    arrs = decl.get("arrs") or {}
    for name in sorted(set(ARRS) - set(arrs)):
        problems.append("%s runs in stacks/vpn.yaml and is not declared, so nothing would wire it" % name)
    for name, spec in arrs.items():
        if name not in ARRS:
            problems.append("%s is no *arr this converges, which are %s" % (name, ", ".join(ARRS)))
            continue
        spec = spec or {}
        extra = sorted(set(spec) - {"profile", "root", "category", "quality_profile", "metadata_profile", "jellyfin"})
        if extra:
            problems.append("%s holds %s, which nothing reads" % (name, ", ".join(extra)))
        if "jellyfin" in spec and (not isinstance(spec["jellyfin"], bool) or spec["jellyfin"] and name not in JELLYFIN_ARRS):
            titles = [ARRS[a]["title"] for a in JELLYFIN_ARRS]
            problems.append("%s's jellyfin is true or false, and true for %s and %s alone, whose libraries Jellyfin"
                            " serves" % (name, ", ".join(titles[:-1]), titles[-1]))
        want = ((stack.get(name) or {}).get("profiles") or [None])[0]
        if spec.get("profile") != want:
            problems.append("%s is declared under the profile %s, and stacks/vpn.yaml runs it under %s"
                            % (name, spec.get("profile"), want))
        root = spec.get("root")
        if not str(root).startswith("/data/media/") or root not in dirs:
            problems.append("%s's root %s is not a directory host-prep.sh makes under /data/media" % (name, root))
        if spec.get("category") not in categories:
            problems.append("%s sends to the category %s, which categories does not declare" % (name, spec.get("category")))
        if name in ("lidarr", "bookshelf"):
            for key in ("quality_profile", "metadata_profile"):
                if not isinstance(spec.get(key), str) or not spec[key]:
                    problems.append("%s's root folder needs %s, the name of one of its profiles" % (name, key))
    ratio = env.get("QBITTORRENT_SEED_RATIO", "0")
    labels = {}
    for key, spec in (decl.get("indexers") or {}).items():
        spec = spec or {}
        label = spec.get("name")
        if not re.fullmatch(r"[a-z0-9-]+", str(key)) or not isinstance(label, str) or not label.strip():
            problems.append("the indexer %s needs a key of lower-case letters, digits and hyphens, and a name" % key)
            continue
        labels.setdefault(label, []).append(key)
        if not re.fullmatch(r"[A-Za-z0-9._-]+", str(spec.get("definition") or "")):
            problems.append("the indexer %s names no definition, as Prowlarr names its sites" % label)
        unknown = sorted(set(spec) - {"definition", "name", "private", "seed_ratio", "seed_time", "flaresolverr",
                                      "enable", "priority", "settings", "must_not_contain", "min_seeders", "usenet"})
        if unknown:
            problems.append("the indexer %s holds %s, which nothing reads" % (label, ", ".join(unknown)))
        nzb = spec.get("usenet", False)
        if not isinstance(nzb, bool):
            problems.append("the indexer %s's usenet is true or false" % label)
        elif nzb:
            torrent_only = sorted(set(spec) & {"private", "seed_ratio", "seed_time", "min_seeders"})
            if torrent_only:
                problems.append("the indexer %s is a Usenet indexer, and %s are a torrent's" % (label, ", ".join(torrent_only)))
            if not (isinstance(decl.get("usenet"), dict) and decl["usenet"].get("profile", "usenet") in profiles):
                problems.append("the indexer %s is a Usenet indexer, and the usenet profile is off, so no *arr could"
                                " download what it finds" % label)
        terms = spec.get("must_not_contain")
        if terms is not None and (not isinstance(terms, list) or not terms or not all(
                isinstance(t, str) and t.strip() == t and t and "," not in t for t in terms)):
            problems.append("the indexer %s's must_not_contain is a list of words, none empty, padded or holding a comma"
                            % label)
        seeders = spec.get("min_seeders")
        if seeders is not None and (not isinstance(seeders, int) or isinstance(seeders, bool) or seeders < 1):
            problems.append("the indexer %s's min_seeders is a whole number of at least 1" % label)
        if nzb is not True and seeding is False and spec.get("private"):
            problems.append("the indexer %s is private, and seeding is false: a private tracker requires seeding, and"
                            " nothing here seeds" % label)
        elif seeding is False and ("seed_ratio" in spec or "seed_time" in spec):
            problems.append("the indexer %s gives a seed limit, and seeding is false: nothing here seeds" % label)
        if spec.get("flaresolverr") and "flaresolverr" not in profiles:
            problems.append("the indexer %s goes through FlareSolverr, and the flaresolverr profile is off" % label)
        limits = [k for k in ("seed_ratio", "seed_time") if k in spec]
        for k in limits:
            if not isinstance(spec[k], (int, float)) or isinstance(spec[k], bool) or spec[k] < 0:
                problems.append("the indexer %s's %s is not a number of at least 0" % (label, k))
        # The seeding policy: a private tracker's torrents seed to what it
        # asks, and nothing else seeds past QBITTORRENT_SEED_RATIO.
        if spec.get("private") and not limits:
            problems.append("the private indexer %s gives no seed_ratio or seed_time, so its every download would be"
                            " a hit-and-run" % label)
        if not spec.get("private") and "seed_ratio" in spec and ratio == "0":
            problems.append("the public indexer %s gives a seed_ratio, and QBITTORRENT_SEED_RATIO stops every public"
                            " torrent as it completes: qbittorrent-seeding.sh fails one" % label)
        for field, value in (spec.get("settings") or {}).items():
            refs = re.findall(r"\$\{([^}]*)\}", value) if isinstance(value, str) else []
            if re.search(r"(?i)key|pass|token|cookie|secret|auth", str(field)) and not (
                    isinstance(value, str) and re.fullmatch(r"\$\{[A-Z][A-Z0-9_]*\}", value)):
                problems.append("the indexer %s's %s looks like a secret, and is not a ${NAME} that .env holds"
                                % (label, field))
            for ref in refs:
                if not re.fullmatch(r"[A-Z][A-Z0-9_]*", ref):
                    problems.append("the indexer %s's %s names ${%s}, not a variable's name" % (label, field, ref))
                elif not env.get(ref):
                    problems.append("the indexer %s's %s names ${%s}, which is empty or absent in .env"
                                    % (label, field, ref))
    for label, keys in labels.items():
        if len(keys) > 1:
            problems.append("%s are all named %s" % (", ".join(sorted(keys)), label))
    usenet = decl.get("usenet")
    if usenet is not None:
        want = ((stack.get("sabnzbd") or {}).get("profiles") or [None])[0]
        if not isinstance(usenet, dict) or set(usenet) - {"profile", "servers"}:
            problems.append("usenet gives profile and servers, and nothing else")
        else:
            if usenet.get("profile") != want:
                problems.append("usenet is declared under the profile %s, and stacks/vpn.yaml runs SABnzbd under %s"
                                % (usenet.get("profile"), want))
            servers = usenet.get("servers") or {}
            if not isinstance(servers, dict):
                problems.append("usenet's servers name each news server, each with its host, port, username,"
                                " password and connections")
                servers = {}
            for name, spec in servers.items():
                if not re.fullmatch(r"[a-z0-9-]+", str(name)) or not isinstance(spec, dict) \
                        or set(spec) != {"host", "port", "username", "password", "connections"}:
                    problems.append("the news server %s needs a name of lower-case letters, digits and hyphens, and"
                                    " host, port, username, password and connections, and nothing else" % name)
                    continue
                for field, value in spec.items():
                    if field == "password" and not (isinstance(value, str) and re.fullmatch(r"\$\{[A-Z][A-Z0-9_]*\}", value)):
                        problems.append("the news server %s's password is not a ${NAME} that .env holds" % name)
                    # Absent or empty in .env, the server waits for it.
                    for ref in re.findall(r"\$\{([^}]*)\}", value) if isinstance(value, str) else []:
                        if not re.fullmatch(r"[A-Z][A-Z0-9_]*", ref):
                            problems.append("the news server %s's %s names ${%s}, not a variable's name"
                                            % (name, field, ref))
    # Sharing on Soulseek is seeding, so slskd's template shares nothing
    # while the rule holds.
    try:
        rendered = yaml.safe_load(open(env["SLSKD_TEMPLATE"], encoding="utf-8")) or {}
        shared = ((rendered.get("shares") or {}).get("directories")) or []
    except (OSError, yaml.YAMLError, AttributeError) as error:
        rendered, shared = None, []
        problems.append("config/templates/slskd/slskd.yml.tmpl could not be read: %s" % str(error).splitlines()[0])
    if seeding is False and shared:
        problems.append("seeding is false, and config/templates/slskd/slskd.yml.tmpl shares %s on Soulseek, which is"
                        " seeding it" % ", ".join(map(str, shared)))
    # The estate's own definitions, which Prowlarr reads from a directory the
    # stack mounts, under their files' names.
    held_forks = forks()
    for stem, (ext, d) in held_forks.items():
        where = "config/static/prowlarr/%s%s" % (stem, ext)
        if ext != ".yml":
            problems.append("%s is no .yml file, and Prowlarr reads nothing else there" % where)
        elif not isinstance(d, dict):
            problems.append("%s does not parse: %s" % (where, str(d).splitlines()[0]))
        elif d.get("id") != stem or not d.get("name") or not (d.get("search") or {}).get("fields"):
            problems.append("%s needs the id %s, its file's name, a name of its own and a search with fields" % (where, stem))
    mounts = (stack.get("prowlarr") or {}).get("volumes") or []
    if held_forks and "../config/static/prowlarr:/config/Definitions/Custom:ro" not in mounts:
        problems.append("stacks/vpn.yaml mounts config/static/prowlarr nowhere as Prowlarr's Definitions/Custom, "
                        "read-only, so Prowlarr reads none of the definitions there")
    quality = decl.get("quality")
    curated = set()
    if quality is not None:
        if not isinstance(quality, dict) or set(quality) != {"database", "branch", "profiles"}:
            problems.append("quality gives database, branch and profiles, and nothing else")
        else:
            if not re.fullmatch(r"https://[A-Za-z0-9./_-]+", str(quality["database"])):
                problems.append("quality's database is the https address of a git repository")
            if not re.fullmatch(r"[A-Za-z0-9._/-]+", str(quality["branch"])):
                problems.append("quality's branch is a branch's name")
            if not isinstance(quality["profiles"], list) or not quality["profiles"] or not all(
                    isinstance(p, str) and p.strip() for p in quality["profiles"]):
                problems.append("quality's profiles is a list of the database's profiles, by name")
            else:
                curated = set(quality["profiles"])
    requests = decl.get("requests") or {}
    for name in ("radarr", "sonarr"):
        wanted = ((requests.get(name) or {}) if isinstance(requests.get(name), dict) else {}).get("quality_profile")
        if wanted in curated and "requests" in profiles and "profilarr" not in profiles:
            problems.append("requests' %s sends with %s, a profile Profilarr syncs, and the profilarr profile is off:"
                            " add profilarr to COMPOSE_PROFILES, or name another profile under requests in"
                            " config/static/downloads/downloads.yaml" % (name, wanted))
    subtitles = decl.get("subtitles")
    if subtitles is not None:
        if not isinstance(subtitles, dict) or set(subtitles) != {"languages", "providers"}:
            problems.append("subtitles gives languages and providers, and nothing else")
        else:
            if not isinstance(subtitles["languages"], list) or not subtitles["languages"] or not all(
                    isinstance(x, str) and re.fullmatch(r"[a-z]{2}", x) for x in subtitles["languages"]):
                problems.append("subtitles' languages is a list of two-letter codes, such as en")
            if not isinstance(subtitles["providers"], list) or not all(
                    isinstance(x, str) and re.fullmatch(r"[a-z0-9_]+", x) for x in subtitles["providers"]):
                problems.append("subtitles' providers is a list of Bazarr's provider names")
    frontend = decl.get("qui")
    if frontend is not None:
        orphan = frontend.get("orphan_scan") if isinstance(frontend, dict) else None
        if not isinstance(frontend, dict) or set(frontend) != {"instance", "orphan_scan"} \
                or not isinstance(frontend["instance"], str) or not frontend["instance"].strip():
            problems.append("qui gives instance, the name qui shows qBittorrent by, and orphan_scan, and nothing else")
        elif not isinstance(orphan, dict) or set(orphan) != {"grace_minutes", "auto_cleanup"} \
                or not isinstance(orphan["grace_minutes"], int) or isinstance(orphan["grace_minutes"], bool) \
                or orphan["grace_minutes"] < 0 or not isinstance(orphan["auto_cleanup"], bool):
            problems.append("qui's orphan_scan gives grace_minutes, a whole number of minutes, and auto_cleanup, true"
                            " or false, and nothing else")
    extra = sorted(set(requests) - {"radarr", "sonarr", "local_sign_in"})
    if extra:
        problems.append("requests holds %s, which nothing reads: radarr, sonarr and local_sign_in alone" % ", ".join(extra))
    for name in ("radarr", "sonarr"):
        if name in requests:
            spec = requests[name] or {}
            if set(spec) != {"quality_profile"} or not isinstance(spec["quality_profile"], str) or not spec["quality_profile"]:
                problems.append("requests' %s gives quality_profile alone, the name of one of %s's profiles"
                                % (name, ARRS[name]["title"]))
    if "local_sign_in" in requests and not isinstance(requests["local_sign_in"], bool):
        problems.append("requests' local_sign_in is true or false")
    return problems


problems = declaration()
if problems:
    for problem in problems:
        say("FAIL", "config/static/downloads/downloads.yaml: %s" % problem)
    sys.exit(1)
if env["MODE"] == "expected":
    count = lambda n, one, many: "%d %s" % (n, one if n == 1 else many)
    print("config/static/downloads/downloads.yaml wires %s, %s and %s, every secret in it named from .env" % (
        count(len(decl.get("categories") or {}), "category", "categories"),
        count(len(decl.get("arrs") or {}), "*arr", "*arrs"), count(len(decl.get("indexers") or {}), "indexer", "indexers")))
    sys.exit(0)

# ------------------------------------------------------------------ logins
apps = [PROWLARR] + [ARRS[name] for name, spec in (decl.get("arrs") or {}).items() if enabled(spec)]
for app in apps:
    try:
        config = call(app, "/config/host")
        user = config.get("username") or ""
        if user:
            if user == env.get("ARR_USER"):
                say("OK", "%s signs in as %s" % (app["title"], user))
            else:
                say("note", "%s keeps its own login, %s, not ARR_USER's" % (app["title"], user))
            continue
        if not env.get("ARR_USER") or not env.get("ARR_PASSWORD"):
            say("FAIL", "%s has no login, and ARR_USER or ARR_PASSWORD is empty in .env: the env step makes the password"
                % app["title"])
            continue
        if check:
            say("FAIL", "%s has no login, so its page admits no one: make downloads gives it ARR_USER's" % app["title"])
            continue
        config.update(username=env["ARR_USER"], password=env["ARR_PASSWORD"], passwordConfirmation=env["ARR_PASSWORD"])
        call(app, "/config/host/%d" % config["id"], "PUT", config)
        if (call(app, "/config/host").get("username") or "") != env["ARR_USER"]:
            raise Refused("it did not keep the login")
        say("SET", "%s signs in as %s, with ARR_PASSWORD" % (app["title"], env["ARR_USER"]))
    except Refused as error:
        say("FAIL", "%s's login: %s" % (app["title"], error))

# ------------------------------------------------------------- qBittorrent
try:
    prefs = qbt("/app/preferences")
    want = {"auto_tmm_enabled": True, "save_path": "/data/torrents"}
    wrong = (["auto_tmm_enabled"] if prefs.get("auto_tmm_enabled") is not True else []) + (
        ["save_path"] if str(prefs.get("save_path") or "").rstrip("/") != want["save_path"] else [])
    if not wrong:
        say("OK", "qBittorrent files each torrent under its category's path, by automatic torrent management")
    elif check:
        say("FAIL", "qBittorrent files torrents otherwise than the categories need, by its %s: make downloads"
            % ", ".join(wrong))
    else:
        qbt("/app/setPreferences", {"json": json.dumps(want)})
        say("SET", "qBittorrent's %s, so each torrent is filed under its category's path" % ", ".join(wrong))
    have = qbt("/torrents/categories") or {}
    for name, path in (decl.get("categories") or {}).items():
        current = have.get(name)
        if current is not None and (current.get("savePath") or "").rstrip("/") == path.rstrip("/"):
            say("OK", "qBittorrent's category %s saves to %s" % (name, path))
        elif check:
            say("FAIL", "qBittorrent's category %s %s: make downloads" % (
                name, "is missing" if current is None else "saves to %s, not %s" % (current.get("savePath"), path)))
        else:
            qbt("/torrents/createCategory" if current is None else "/torrents/editCategory",
                {"category": name, "savePath": path})
            kept = (qbt("/torrents/categories") or {}).get(name) or {}
            if (kept.get("savePath") or "").rstrip("/") != path.rstrip("/"):
                raise Refused("qBittorrent did not keep the category %s at %s" % (name, path))
            say("SET", "qBittorrent's category %s, saving to %s" % (name, path))
    excluded = decl.get("excluded_files")
    if excluded is not None:
        held_names = sorted(n for n in str(prefs.get("excluded_file_names") or "").replace("\r", "").split("\n") if n)
        what = "qBittorrent downloads no file matching %d patterns, %s among them" % (len(excluded), excluded[0])
        if prefs.get("excluded_file_names_enabled") is True and held_names == sorted(excluded):
            say("OK", what)
        elif check:
            say("FAIL", "qBittorrent's excluded file names differ from the file's: make downloads")
        else:
            qbt("/app/setPreferences", {"json": json.dumps({"excluded_file_names_enabled": True,
                                                             "excluded_file_names": "\n".join(excluded)})})
            kept = qbt("/app/preferences")
            if kept.get("excluded_file_names_enabled") is not True or sorted(
                    n for n in str(kept.get("excluded_file_names") or "").split("\n") if n) != sorted(excluded):
                raise Refused("qBittorrent did not keep its excluded file names")
            say("SET", what)
    hours = decl.get("working_hours")
    if hours is not None:
        start, end = (datetime.time(*map(int, hours[k].split(":"))) for k in ("from", "to"))
        up, down = (int(work_limit(name) or 0) for name in WORK_LIMITS)
        want = {"schedule_from_hour": start.hour, "schedule_from_min": start.minute, "schedule_to_hour": end.hour,
                "schedule_to_min": end.minute, "scheduler_days": DAYS[hours["days"]], "alt_up_limit": up * 1024,
                "alt_dl_limit": down * 1024, "limit_utp_rate": True, "scheduler_enabled": True}
        speed = lambda kib, way: "%d KiB/s %s" % (kib, way) if kib else "no limit %s" % way
        when = {"every_day": "every day", "weekdays": "on weekdays", "weekends": "at weekends"}.get(
            hours["days"], "on %ss" % hours["days"].capitalize())
        what = "qBittorrent holds itself to %s and %s %s, %s to %s, by its scheduler" % (
            speed(up, "up"), speed(down, "down"), when, hours["from"], hours["to"])
        wrong = sorted(k for k, v in want.items() if prefs.get(k) != v)
        if not wrong:
            say("OK", what)
        elif check:
            say("FAIL", "qBittorrent's working hours differ from the file's and .env's in %s: make downloads"
                % ", ".join(wrong))
        else:
            # Enabled in the same request, the scheduler would judge the hour by
            # the times it held before, until its next tick half a minute on
            # (appcontroller.cpp, setPreferences, bandwidthscheduler.cpp).
            times = {k: v for k, v in want.items() if k != "scheduler_enabled"}
            qbt("/app/setPreferences", {"json": json.dumps(times)})
            qbt("/app/setPreferences", {"json": json.dumps({"scheduler_enabled": True})})
            kept = qbt("/app/preferences")
            if any(kept.get(k) != v for k, v in want.items()):
                raise Refused("qBittorrent did not keep its working hours, in %s"
                              % ", ".join(sorted(k for k, v in want.items() if kept.get(k) != v)))
            say("SET", what)
        # The scheduler switches only as the hours begin or end, by TZ, which
        # the container shares, and half a minute late at most. So a switch by
        # hand holds until the next, and the minute after each is not judged.
        try:
            now = datetime.datetime.now(zoneinfo.ZoneInfo(env.get("TZ", "")))
        except (ValueError, zoneinfo.ZoneInfoNotFoundError):
            raise Refused("TZ in .env names no time zone, by which qBittorrent keeps its working hours") from None
        inside = now.isoweekday() in WEEKDAYS.get(hours["days"], {DAYS[hours["days"]] - 2}) and (
            start <= now.time() <= end)
        turning = any(0 <= (now - now.replace(hour=t.hour, minute=t.minute, second=0, microsecond=0)).total_seconds()
                      < 60 for t in (start, end))
        state = "within" if inside else "outside"
        if not (wrong and check) and not turning and bool(qbt("/transfer/speedLimitsMode")) != inside:
            if check:
                say("note", "qBittorrent's alternative limits are %s %s working hours, switched by hand, until the"
                    " hours next %s: make downloads switches them back" % (
                        "off" if inside else "on", state, "begin" if inside else "end"))
            else:
                qbt("/transfer/setSpeedLimitsMode", {"mode": int(inside)})
                say("SET", "qBittorrent's alternative limits %s, %s working hours" % ("on" if inside else "off", state))
except Refused as error:
    say("FAIL", str(error))

# ----------------------------------------------------------------- SABnzbd
usenet = decl.get("usenet")
sab_on = isinstance(usenet, dict) and enabled(usenet)


def sab_misc(misc, key, want):
    """Whether one of SABnzbd's settings holds what is wanted, as get_config reports it."""
    have = misc.get(key)
    if isinstance(want, list):
        held = have if isinstance(have, list) else [x.strip() for x in str(have or "").split(",")]
        return sorted(x for x in held if x) == sorted(want)
    return str(have) == str(want)


# What SABnzbd says of a news server that did not answer, or that has no
# connection to spare, as it may while SABnzbd downloads: SABnzbd asks it again
# by itself. Anything else is the account, a setting or a certificate it does
# not trust (test_nntp_server_dict in api.py, NNTP.error in newswrapper.py and
# clues_too_many in downloader.py, at 5.2.0).
SAB_ABSENT = re.compile(r'(?i)Server address ".*" is not valid|(?!.*certificate).*(?:timed out|closed connection|'
                        r"connection (?:refused|reset|aborted)|EOF occurred|unreachable)|"
                        r"\d{3} (?=.*connection)(?=.*(?:too many|max|limit|exceed))")


def sab_news(name, values):
    """Why SABnzbd's own test of a news server it holds fails, or None. Its password is masked, so SABnzbd tests the
    one it has."""
    value = sab("config", name="test_server", server=name, password="*" * 10,
                **{k: str(v) for k, v in values.items()}).get("value") or {}
    if value.get("result"):
        return None
    why = str(value.get("message") or "no reason given")
    why = re.sub(r"^Could not determine connection result \((.*)\)$", r"\1", why, flags=re.S)
    why = re.sub(r"\[Errno \d+\] |\[SSL: \w+\] |_ssl\.c:\d+: | \(_ssl\.c:\d+\)", "", why)
    # Of a certificate, what is wrong with it, and not the advice to check it
    # less.
    return re.sub(r" \[(Certificate [^.\]]*).*", lambda m: ": " + m.group(1).lower(), why, flags=re.S).rstrip(".")


if sab_on:
    try:
        misc = (sab("get_config", section="misc").get("config") or {}).get("misc") or {}
        user = misc.get("username") or ""
        if user == env.get("ARR_USER"):
            say("OK", "SABnzbd signs in as %s" % user)
        elif user:
            say("note", "SABnzbd keeps its own login, %s, not ARR_USER's" % user)
        elif check:
            say("FAIL", "SABnzbd has no login, so its page admits whoever passes the gateway: make downloads gives it"
                " ARR_USER's")
        elif not env.get("ARR_USER") or not env.get("ARR_PASSWORD"):
            say("FAIL", "SABnzbd has no login, and ARR_USER or ARR_PASSWORD is empty in .env")
        else:
            sab("set_config", section="misc", keyword="username", value=env["ARR_USER"])
            sab("set_config", section="misc", keyword="password", value=env["ARR_PASSWORD"])
            say("SET", "SABnzbd signs in as %s, with ARR_PASSWORD" % env["ARR_USER"])
        # Its folders under /data/usenet, where every *arr finds them by the
        # same path. No release check: updates arrive as a new pin. No script
        # folder, so no category runs a script on what it downloads. Each
        # extension excluded_files names fails its download. Downloads it
        # fetches by URL are checked against their certificates.
        want = {"download_dir": "/data/usenet/incomplete", "complete_dir": "/data/usenet/complete",
                "check_new_rel": 0, "enable_https_verification": 1, "script_dir": ""}
        refused = extensions(decl.get("excluded_files"))
        if refused:
            want.update(unwanted_extensions=refused, unwanted_extensions_mode=0, action_on_unwanted_extensions=2)
        wrong = [k for k, v in want.items() if not sab_misc(misc, k, v)]
        what = "SABnzbd downloads to /data/usenet, checks no release of its own, runs no script, and fails a" \
               " download holding %d extensions, %s among them" % (len(refused), (refused or ["none"])[0])
        if not wrong:
            say("OK", what)
        elif check:
            say("FAIL", "SABnzbd's %s %s from the file's: make downloads" % (
                ", ".join(wrong), "differs" if len(wrong) == 1 else "differ"))
        else:
            for key in wrong:
                value = want[key]
                sab("set_config", section="misc", keyword=key,
                    value=",".join(value) if isinstance(value, list) else str(value))
            misc = (sab("get_config", section="misc").get("config") or {}).get("misc") or {}
            kept = [k for k in wrong if not sab_misc(misc, k, want[k])]
            if kept:
                raise Refused("SABnzbd did not keep its %s" % ", ".join(kept))
            say("SET", "%s, its %s" % (what, ", ".join(wrong)))

        # A category for each of qBittorrent's, saving under the complete
        # folder by its own name, so each *arr's downloads are its own.
        # SABnzbd makes its defaults, tv and movies among them, the first time
        # it lists its categories, and they would replace any made before
        # (sabnzbd/config.py, get_categories, at 5.2.0), so it lists them
        # first.
        sab("get_cats")
        held = {c.get("name"): c for c in (sab("get_config", section="categories").get("config") or {}).get(
            "categories") or []}
        for name in decl.get("categories") or {}:
            have = held.get(name)
            if have is not None and (have.get("dir") or "").strip("/") == name:
                say("OK", "SABnzbd's category %s saves to /data/usenet/complete/%s" % (name, name))
            elif check:
                say("FAIL", "SABnzbd's category %s %s: make downloads" % (
                    name, "is missing" if have is None else "saves to %s, not %s" % (have.get("dir") or "the folder itself", name)))
            else:
                sab("set_config", section="categories", keyword=name, dir=name)
                say("SET", "SABnzbd's category %s, saving to /data/usenet/complete/%s" % (name, name))

        # The household's news servers. One whose host is empty in .env
        # waits for it, and SABnzbd then downloads nothing.
        servers = {s.get("name"): s for s in (sab("get_config", section="servers").get("config") or {}).get(
            "servers") or []}
        for name, spec in (usenet.get("servers") or {}).items():
            try:
                given = {k: re.sub(r"\$\{([A-Z][A-Z0-9_]*)\}", lambda m: env.get(m.group(1), ""), str(v))
                         for k, v in spec.items()}
                if not given["host"]:
                    say("note", "SABnzbd's news server %s waits for its host in .env, %s: until then SABnzbd"
                        " downloads nothing" % (name, spec["host"].strip("${}")))
                    continue
                lacking_fields = [k for k in ("port", "username", "password", "connections") if not given[k]]
                if lacking_fields:
                    raise Refused("its %s are empty in .env" % ", ".join(lacking_fields))
                if not re.fullmatch(r"[0-9]+", given["port"]) or not re.fullmatch(r"[0-9]+", given["connections"]):
                    raise Refused("its port and connections are whole numbers")
                values = {"host": given["host"].lower(), "port": int(given["port"]), "username": given["username"],
                          "connections": int(given["connections"]), "ssl": 1, "ssl_verify": 3, "enable": 1}
                have = servers.get(name)
                wrong = ["missing"] if have is None else [k for k, v in values.items() if str(have.get(k)) != str(v)]
                what = "SABnzbd downloads from %s:%s over TLS, its certificate checked strictly" % (
                    values["host"], values["port"])
                broken = None if wrong else sab_news(name, values)
                if not wrong and not broken:
                    say("OK", what)
                    continue
                if not check:
                    sab("set_config", section="servers", keyword=name, displayname=name, password=given["password"],
                        **{k: str(v) for k, v in values.items()})
                    broken = sab_news(name, values)
                    if not broken:
                        say("SET", "%s, its %s" % (what, ", ".join(wrong) if wrong else "credentials"))
                        continue
                elif wrong:
                    say("FAIL", "SABnzbd's news server %s %s: make downloads" % (
                        name, "is missing" if have is None else "differs in %s" % ", ".join(wrong)))
                    continue
                if SAB_ABSENT.match(broken):
                    say("note", "SABnzbd's news server %s, %s:%s in .env, does not serve it, and SABnzbd asks it again by"
                        " itself: %s" % (name, values["host"], values["port"], broken), silent)
                else:
                    say("FAIL", "SABnzbd's news server %s fails its test: %s%s" % (
                        name, broken, ": make downloads" if check else ""))
            except Refused as error:
                say("FAIL", "SABnzbd's news server %s: %s" % (name, error))
    except Refused as error:
        say("FAIL", "SABnzbd: %s" % error)


def arr_client(app, label, implementation, values, top, what):
    """One of an *arr's download clients, by its name: made, compared, tested and put back."""
    title = app["title"]
    mine = [c for c in call(app, "/downloadclient") if c.get("name") == label]
    if not mine:
        if check:
            say("FAIL", "%s has no download client %s: make downloads" % (title, label))
            return
        schema = [s for s in call(app, "/downloadclient/schema") if s.get("implementation") == implementation][0]
        call(app, "/downloadclient", "POST", dict(with_fields(schema, values), name=label, priority=1, tags=[], **top))
        say("SET", "%s %s, by its API key" % (title, what))
        return
    have = mine[0]
    wrong = differs(have, top, values)
    broken = None if wrong else tested(app, "/downloadclient", have)
    if not wrong and not broken:
        say("OK", "%s %s" % (title, what))
    elif check:
        say("FAIL", "%s's download client %s %s: make downloads" % (
            title, label, "differs in %s" % ", ".join(wrong) if wrong else "fails its test: %s" % broken))
    else:
        call(app, "/downloadclient/%d" % have["id"], "PUT", dict(with_fields(have, values), **top))
        say("SET", "%s's download client %s, its %s" % (title, label, ", ".join(wrong) if wrong else "credentials"))


def no_client(app, label, why):
    """An *arr's or Prowlarr's client for a downloader whose profile is off, removed."""
    for have in [c for c in call(app, "/downloadclient") if c.get("name") == label]:
        if check:
            say("FAIL", "%s has a download client %s, and %s: make downloads removes it" % (app["title"], label, why))
        else:
            call(app, "/downloadclient/%d" % have["id"], "DELETE")
            say("SET", "%s no longer has a download client %s: %s" % (app["title"], label, why))


# -------------------------------------------------------------- each *arr
for name, spec in (decl.get("arrs") or {}).items():
    app = ARRS[name]
    if not enabled(spec):
        continue
    title = app["title"]
    try:
        for path, key, what in (("/config/mediamanagement", "copyUsingHardlinks", "imports by hardlink"),
                                ("/config/downloadclient", "enableCompletedDownloadHandling",
                                 "imports each completed download")):
            config = call(app, path)
            if config.get(key) is True:
                say("OK", "%s %s" % (title, what))
            elif check:
                say("FAIL", "%s's %s is off: make downloads" % (title, key))
            else:
                call(app, "%s/%d" % (path, config["id"]), "PUT", dict(config, **{key: True}))
                say("SET", "%s %s" % (title, what))

        roots = {r["path"].rstrip("/") for r in call(app, "/rootfolder")}
        if spec["root"] in roots:
            say("OK", "%s keeps its library in %s" % (title, spec["root"]))
        elif check:
            say("FAIL", "%s has no root folder %s: make downloads" % (title, spec["root"]))
        else:
            body = {"path": spec["root"]}
            if "quality_profile" in spec:
                qualities = {p["name"]: p["id"] for p in call(app, "/qualityprofile")}
                metadata = {p["name"]: p["id"] for p in call(app, "/metadataprofile")}
                for kind, wanted, known in (("quality", spec["quality_profile"], qualities),
                                            ("metadata", spec["metadata_profile"], metadata)):
                    if wanted not in known:
                        raise Refused("it has no %s profile %s, only %s" % (kind, wanted, ", ".join(known)))
                body.update(name=spec["root"].rsplit("/", 1)[-1].capitalize(),
                            defaultQualityProfileId=qualities[spec["quality_profile"]],
                            defaultMetadataProfileId=metadata[spec["metadata_profile"]],
                            defaultMonitorOption="all", defaultNewItemMonitorOption="all", defaultTags=[])
                if name == "bookshelf":
                    body["isCalibreLibrary"] = False
            call(app, "/rootfolder", "POST", body)
            say("SET", "%s keeps its library in %s" % (title, spec["root"]))

        values = {"host": "localhost", "port": 8080, "useSsl": False, "urlBase": "",
                  "apiKey": env["QBITTORRENT_API_KEY"], "username": "", "password": "",
                  app["category"]: spec["category"], app["imported"]: "",
                  "initialState": 0, "sequentialOrder": False, "firstAndLast": False}
        top = {"enable": True, "removeCompletedDownloads": True, "removeFailedDownloads": True}
        arr_client(app, CLIENT, "QBittorrent", values, top, "sends downloads to qBittorrent in %s" % spec["category"])
        # SABnzbd in the same namespace, for a Usenet release, in the same
        # category, by its key, and removed once the usenet profile is off.
        if sab_on:
            values = {"host": "localhost", "port": SAB["port"], "useSsl": False, "urlBase": "",
                      "apiKey": env.get("SABNZBD_API_KEY", ""), "username": "", "password": "",
                      app["category"]: spec["category"]}
            arr_client(app, SAB_CLIENT, "Sabnzbd", values, top,
                       "sends Usenet downloads to SABnzbd in %s" % spec["category"])
        else:
            no_client(app, SAB_CLIENT, "the usenet profile is off")
    except Refused as error:
        say("FAIL", "%s: %s" % (title, error))

# ---------------------------------------------------------------- Prowlarr
p = PROWLARR


def tag(label):
    for t in call(p, "/tag"):
        if t["label"] == label:
            return t["id"]
    if check:
        return None
    return call(p, "/tag", "POST", {"label": label})["id"]


def save(path, have, item, what):
    """Creates or replaces one of Prowlarr's providers, which Prowlarr tests as it saves."""
    if have is None:
        call(p, path, "POST", item)
    else:
        call(p, "%s/%d" % (path, have["id"]), "PUT", dict(item, id=have["id"]))
    say("SET", what)


# Each part of Prowlarr's apart, so one that fails holds up none of the others.
flaresolverr = None
try:
    # FlareSolverr shares gluetun's namespace with Prowlarr, so it answers on
    # the loopback they share.
    proxies = [x for x in call(p, "/indexerProxy") if x.get("name") == FLARESOLVERR]
    if "flaresolverr" in profiles:
        flaresolverr = tag("flaresolverr")
        values = {"host": "http://localhost:8191/", "requestTimeout": 60}
        tags = [flaresolverr] if flaresolverr is not None else []
        have = proxies[0] if proxies else None
        wrong = ["missing"] if have is None else differs(have, {"tags": tags}, values)
        if not wrong:
            say("OK", "Prowlarr routes each indexer tagged flaresolverr through FlareSolverr")
        elif check:
            say("FAIL", "Prowlarr's FlareSolverr proxy %s: make downloads" % (
                "is missing" if have is None else "differs in %s" % ", ".join(wrong)))
        else:
            schema = [s for s in call(p, "/indexerProxy/schema") if s.get("implementation") == "FlareSolverr"][0]
            item = dict(with_fields(have or schema, values), name=FLARESOLVERR, tags=tags)
            what = "Prowlarr routes each indexer tagged flaresolverr through FlareSolverr"
            try:
                save("/indexerProxy", have, item, what)
            except Refused as error:
                # FlareSolverr's own 500: it is up, and the page Prowlarr tests
                # it by did not load. Prowlarr tests no proxy as it makes one
                # with no tag, nor one it is told to save regardless.
                if "[500:" not in str(error):
                    raise
                if have is None:
                    have = call(p, "/indexerProxy", "POST", dict(item, tags=[]))
                call(p, "/indexerProxy/%d?forceSave=true" % have["id"], "PUT", dict(item, id=have["id"]))
                say("SET", what)
                say("note", "FlareSolverr could not load the page Prowlarr tests it by, on prowlarr.servarr.com: sudo"
                    " ../tools/stack.sh . logs flaresolverr says why", silent)
    elif proxies:
        say("note", "Prowlarr has a FlareSolverr proxy, and the flaresolverr profile is off: an indexer tagged for it fails")
except Refused as error:
    say("FAIL", "Prowlarr's FlareSolverr proxy: %s" % error)

# One application for each *arr that runs, by the names the hosts lines give
# them on media_apps, which Prowlarr and the *arrs share with gluetun.
handing = False
try:
    held = {a.get("name"): a for a in call(p, "/applications")}
    schemas = {s["implementation"]: s for s in call(p, "/applications/schema")}
except Refused as error:
    held, schemas = None, None
    say("FAIL", "Prowlarr's applications: %s" % error)
for name, spec in (decl.get("arrs") or {}).items() if held is not None else []:
    app = ARRS[name]
    have = held.get(app["title"])
    try:
        if not enabled(spec):
            if have is None:
                continue
            if check:
                say("FAIL", "Prowlarr syncs to %s, whose %s profile is off: make downloads removes it" % (
                    app["title"], spec["profile"]))
            else:
                call(p, "/applications/%d" % have["id"], "DELETE")
                say("SET", "Prowlarr no longer syncs to %s, whose %s profile is off" % (app["title"], spec["profile"]))
            continue
        values = {"prowlarrUrl": "http://prowlarr:9696", "baseUrl": "http://%s:%d" % (name, app["port"]),
                  "apiKey": env[app["key"]]}
        top = {"implementation": app["kind"], "syncLevel": "fullSync"}
        wrong = ["missing"] if have is None else differs(have, top, values)
        broken = None if wrong else tested(p, "/applications", have)
        if not wrong and not broken:
            say("OK", "Prowlarr hands %s every indexer" % app["title"])
        elif check:
            say("FAIL", "Prowlarr's application %s %s: make downloads" % (app["title"], "is missing" if have is None else
                "differs in %s" % ", ".join(wrong) if wrong else "fails its test: %s" % broken))
        else:
            item = dict(with_fields(have or schemas[app["kind"]], values), name=app["title"], tags=[], **top)
            save("/applications", have, item, "Prowlarr hands %s every indexer" % app["title"])
            handing = True
    except Refused as error:
        say("FAIL", "Prowlarr's application %s: %s" % (app["title"], error))

# Prowlarr's own clients, for what its search page grabs by hand, in the
# namespace it shares with qBittorrent and SABnzbd.
if decl.get("prowlarr"):
    category = decl["prowlarr"]["category"]
    own = [(CLIENT, "QBittorrent", "qBittorrent", {
        "host": "localhost", "port": 8080, "useSsl": False, "urlBase": "", "apiKey": env["QBITTORRENT_API_KEY"],
        "username": "", "password": "", "category": category, "initialState": 0, "sequentialOrder": False,
        "firstAndLast": False})]
    if sab_on:
        own.append((SAB_CLIENT, "Sabnzbd", "SABnzbd", {
            "host": "localhost", "port": SAB["port"], "useSsl": False, "urlBase": "",
            "apiKey": env.get("SABNZBD_API_KEY", ""), "username": "", "password": "", "category": category}))
    for label, implementation, client, values in own:
        try:
            mine = [c for c in call(p, "/downloadclient") if c.get("name") == label]
            have = mine[0] if mine else None
            top = {"enable": True}
            wrong = ["missing"] if have is None else differs(have, top, values)
            broken = None if wrong else tested(p, "/downloadclient", have)
            what = "Prowlarr sends what its search page grabs to %s in %s, by its API key" % (client, category)
            if not wrong and not broken:
                say("OK", what)
            elif check:
                say("FAIL", "Prowlarr's download client %s %s: make downloads" % (label, "is missing" if have is None else
                    "differs in %s" % ", ".join(wrong) if wrong else "fails its test: %s" % broken))
            else:
                schema = [x for x in call(p, "/downloadclient/schema") if x.get("implementation") == implementation][0]
                save("/downloadclient", have, dict(with_fields(have or schema, values), name=label, tags=[], **top), what)
        except Refused as error:
            say("FAIL", "Prowlarr's download client %s: %s" % (label, error))
    if not sab_on:
        try:
            no_client(p, SAB_CLIENT, "the usenet profile is off")
        except Refused as error:
            say("FAIL", "Prowlarr's download client %s: %s" % (SAB_CLIENT, error))


# ---------------------------------------------------- the declared indexers
# Matched by name and tagged declared. Prowlarr tests an indexer against its
# site as it saves it, and each *arr tests the copy Prowlarr hands it against
# that site again, through Prowlarr. The one refuses a site that does not
# answer, and the other also one whose latest releases hold none in its
# categories. Neither tests what is made switched off, nor what it is told to
# save regardless (forceSave, ProviderControllerBase.cs at Prowlarr v3.2.1).
# So each is made switched off, and Prowlarr hands every *arr a copy that is
# switched off too. It is then tested, and switched on whatever its site
# answered. Prowlarr holds one whose site fails back for a while, a day at
# most, and asks it again at an *arr's next search or RSS sync.
#
# One at a time, each once every *arr has the last. Prowlarr fills in two
# copies for one *arr at once from the same fields, and either may then keep
# the other's address and categories (BuildRadarrIndexer and its like).
SWITCHES = ("enableRss", "enableAutomaticSearch", "enableInteractiveSearch")


def listed(names):
    return " and ".join([", ".join(names[:-1]), names[-1]] if len(names) > 1 else names)


def fetch_definitions(limit):
    """Has Prowlarr fetch its definitions and read the estate's own again, and gives why it could not, or None.
    Its command ends as completed either way, and only its log says that the fetch failed, half a second later
    at most (IndexerDefinitionUpdateService.cs and DatabaseTarget.cs at v3.2.1)."""
    command = call(p, "/command", "POST", {"name": "IndexerDefinitionUpdate"})
    end = time.monotonic() + limit
    while command.get("status") in ("queued", "started"):
        if time.monotonic() > end:
            return "no answer in %d seconds" % limit
        time.sleep(1)
        command = call(p, "/command/%d" % command["id"])
    if command.get("status") != "completed":
        return "its update is %s" % command.get("status")
    for _ in range(4):
        time.sleep(0.5)
        log = call(p, "/log?page=1&pageSize=20&sortKey=time&sortDirection=descending&level=error") or {}
        for row in log.get("records") or []:
            if row["time"] >= command["queued"] and row["message"].startswith("Definition update failed"):
                return bare(row["message"].partition(": ")[2]).rstrip(".") or "no reason given"
    return None


def no_answer(refused, account):
    """Why an indexer's site gave Prowlarr nothing, or None where Prowlarr refused the indexer for its account or a
    setting (HttpIndexerBase.cs, TestConnection, at v3.2.1). It names a setting. Of an account it says what the site
    did: a 401 or a 403, its login page again, or what the site's own page said at the login, which Prowlarr gives as
    it gives any error with no request that failed."""
    text = str(refused)
    refusing = r"\[401:|\bUnauthorized\b"
    if account:
        refusing += (r"|\[403:|\bForbidden\b|login page|"
                     r"^Unable to connect to indexer, check the log above the ValidationFailure for more details"
                     r"(?!\. HTTP request failed)")
    if refused.settings or re.search(refusing, text) or not re.match(
            r"Unable to connect to indexer|Unable to access .* CloudFlare|Query successful, but no results|"
            r"Indexer feed is not supported", text):
        return None
    # Without its advice on DNS, proxies and its own log.
    for advice in (r"Unable to connect to indexer.* See: '[^']*' ",
                   r"Unable to connect to indexer, .*?(?:details|later|settings)\. ",
                   r"Unable to connect to indexer\.? "):
        text, found = re.subn("^" + advice, "", text)
        if found:
            break
    return re.sub(r"\. This may be .*", "", text).rstrip(".")


def by_clock(utc):
    """A time Prowlarr gives, on the household's clock."""
    return datetime.datetime.fromisoformat(utc.replace("Z", "+00:00")).astimezone(
        zoneinfo.ZoneInfo(env.get("TZ") or "UTC")).strftime("%H:%M on %-d %B")


def address(copy):
    """The indexer of Prowlarr's that an *arr's own is a copy of, by its address, or None."""
    found = re.fullmatch(r"https?://prowlarr:9696/(\d+)/?", str(fields(copy).get("baseUrl") or ""))
    return int(found.group(1)) if found else None


def handed(app, indexer, synced):
    """What Prowlarr has an *arr's copy of an indexer hold, from its application for that *arr, or None where the
    indexer carries none of the *arr's categories or searches nothing it asks for."""
    given = indexer.get("capabilities") or {}
    tree = given.get("categories") or []
    carried = [c["id"] for c in tree] + [c["id"] for top in tree for c in top.get("subCategories") or []]
    cats, anime = ([c for c in carried if c in (synced.get(k) or [])] for k in ("syncCategories", "animeSyncCategories"))
    if not (cats or anime) or not (given.get("searchParams") or given.get(app["search"])):
        return None
    profile = sync_profiles.get(indexer.get("appProfileId")) or {}
    base = {k.partition(".")[2]: v for k, v in fields(indexer).items() if k.startswith("torrentBaseSettings.")}
    seeders = base.get("appMinimumSeeders")
    top = {"name": "%s (Prowlarr)" % indexer["name"], "priority": indexer["priority"]}
    top.update((s, bool(indexer.get("enable") and profile.get(s, True))) for s in SWITCHES)
    return top, {"baseUrl": "http://prowlarr:9696/%d/" % indexer["id"], "apiPath": "/api", "apiKey": env[p["key"]],
                 "categories": cats, "animeCategories": anime, "seedCriteria.seedRatio": base.get("seedRatio"),
                 "seedCriteria.seedTime": base.get("seedTime"),
                 "minimumSeeders": profile.get("minimumSeeders", 1) if seeders is None else seeders}


def lacking(new=()):
    """What is wrong with each running *arr's copies of the declared indexers, by its name: the copy or None, what it
    should hold, the kind of indexer it is and what differs. An *arr that does not answer gives its refusal, and one
    Prowlarr has no application for is left out, as that is said above. A copy of an indexer that is switched off is
    owed of those in new alone, since Prowlarr hands one on only as it makes the indexer."""
    mine = [i for i in call(p, "/indexer") if declared in (i.get("tags") or [])]
    applications = {a.get("name"): fields(a) for a in call(p, "/applications")}
    out = {}
    for name, spec in (decl.get("arrs") or {}).items():
        app = ARRS[name]
        if not enabled(spec) or app["title"] not in applications:
            continue
        try:
            held = call(app, "/indexer")
        except Refused as error:
            out[name] = error
            continue
        out[name] = []
        for i in mine:
            want = handed(app, i, applications[app["title"]])
            if want is None:
                continue
            top, values = want
            copy = next((c for c in held if c.get("name") == top["name"]), None) \
                or next((c for c in held if address(c) == i["id"]), None)
            if copy is None and not i.get("enable") and i["id"] not in new:
                continue
            wrong = ["missing"] if copy is None else differs(copy, top, {
                k: v for k, v in values.items() if k in fields(copy)})
            if wrong:
                out[name].append((copy, top, values, "Newznab" if i.get("protocol") == "usenet" else "Torznab", wrong))
    return out


late = set()    # the *arrs a minute brought nothing, which are waited for no more


def settled(new=()):
    """What lacking gives once Prowlarr has handed each *arr what it will, which it does after it has answered."""
    before, since = None, time.monotonic()
    while True:
        wrong = lacking(new)
        owed = {(name, item[1]["name"]) for name, items in wrong.items()
                if name not in late and not isinstance(items, Refused) for item in items}
        if owed and owed == before and time.monotonic() - since >= 60:
            late.update(name for name, _ in owed)
        elif owed:
            if owed != before:
                before, since = owed, time.monotonic()
            time.sleep(1)
            continue
        return wrong


def hand(app, copy, top, values, kind):
    """Puts an *arr's copy of an indexer right past the *arr's own test, made switched off where it has none. Prowlarr
    knows it for its own by its address, and keeps it from then on (ApplicationService.cs, SyncIndexers)."""
    known = lambda item: with_fields(item, {k: v for k, v in values.items() if k in fields(item)})
    if copy is None:
        schema = [s for s in call(app, "/indexer/schema") if s.get("implementation") == kind][0]
        copy = call(app, "/indexer", "POST", dict(known(schema), **dict(top, tags=[], **{s: False for s in SWITCHES})))
    call(app, "/indexer/%d?forceSave=true" % copy["id"], "PUT", dict(known(copy), **top))


declared = None
sync_profiles = {}
try:
    declared = tag("declared")
    held = {i.get("name"): i for i in call(p, "/indexer")}
    specs = [spec for spec in (decl.get("indexers") or {}).values()]
    names = {spec["name"] for spec in specs}
    for label, have in sorted(held.items()):
        if label in names:
            continue
        if declared is not None and declared in (have.get("tags") or []):
            if check:
                say("FAIL", "Prowlarr's indexer %s is tagged declared, and the file no longer names it: make downloads"
                    % label)
            else:
                call(p, "/indexer/%d" % have["id"], "DELETE")
                say("SET", "Prowlarr no longer searches %s, which the file no longer names" % label)
        else:
            say("note", "Prowlarr's indexer %s was made in its UI, and is left alone" % label)

    # A copy of an indexer Prowlarr no longer has can only fail, and its name
    # keeps out the copy Prowlarr would hand the *arr in its place. Prowlarr
    # leaves one behind where the *arr outlasted its wait as it took it.
    live = {i["id"] for i in call(p, "/indexer")}
    for name, spec in (decl.get("arrs") or {}).items():
        app = ARRS[name]
        try:
            stale = [i for i in call(app, "/indexer") if address(i) not in live | {None}] if enabled(spec) else []
        except Refused:
            continue    # named below, among what each *arr holds
        for item in stale:
            if check:
                say("FAIL", "%s holds %s, synced from an indexer Prowlarr no longer has: make downloads removes it"
                    % (app["title"], item["name"]))
                continue
            # Prowlarr removes its copies too, as it removes an indexer, and
            # may have reached this one first.
            try:
                call(app, "/indexer/%d" % item["id"], "DELETE")
            except Refused as error:
                if error.code != 404:
                    raise
            say("SET", "%s no longer holds %s, synced from an indexer Prowlarr no longer has" % (app["title"], item["name"]))

    # Prowlarr fetches its definitions through the tunnel as it starts, and
    # again daily, and only then reads its custom ones again. A fresh install
    # can be asked before, and one of the estate's own may have changed since.
    # Its list of them, which it asks its own site for each time, is read only
    # to make an indexer. Prowlarr gives that site five minutes for the
    # definitions, and 100 seconds for the list before it takes what it holds.
    moved = {spec["definition"] for spec in specs
             if (held.get(spec["name"]) or {}).get("definitionName") != spec["definition"]}
    defs, unfetched = {}, None
    if not check and (moved or {spec["definition"] for spec in specs} & set(forks())):
        say("note", "Prowlarr fetches its definitions, up to %s where their site does not answer" % (
            "seven minutes" if moved else "a minute"))
        unfetched = fetch_definitions(330 if moved else 60)
        # One read again just now can have been left unreadable by a change to it.
        held = {x["name"]: x for x in call(p, "/indexer")}
        if moved:
            defs = {d.get("definitionName"): d for d in call(p, "/indexer/schema", timeout=180)}
        if unfetched and not moved - set(defs):
            say("note", "Prowlarr could not fetch its definitions: %s. It keeps those it has and tries daily, and a"
                " change to config/static/prowlarr waits for that" % unfetched, silent)

    sync_profiles = {x["id"]: x for x in call(p, "/appprofile")}
    if handing:
        settled()
    resting = {x["indexerId"]: x for x in call(p, "/indexerstatus") or []}
    asking, new = [], set()
    # Whether a site takes its account is known by asking it alone.
    accounts = {spec["name"] for spec in specs if "${" in str(spec.get("settings"))}
    for spec in specs:
        label = spec["name"]
        what = ("Prowlarr searches %s" if spec.get("enable", True) else "Prowlarr holds %s switched off") % label
        try:
            values = {k: resolve(v) for k, v in (spec.get("settings") or {}).items()}
            if "seed_ratio" in spec:
                values["torrentBaseSettings.seedRatio"] = float(spec["seed_ratio"])
            if "seed_time" in spec:
                values["torrentBaseSettings.seedTime"] = int(spec["seed_time"])
            if "min_seeders" in spec:
                values["torrentBaseSettings.appMinimumSeeders"] = int(spec["min_seeders"])
            tags = sorted(t for t in [declared, flaresolverr if spec.get("flaresolverr") else None] if t is not None)
            top = {"enable": spec.get("enable", True), "priority": int(spec.get("priority", 25)),
                   "definitionName": spec["definition"]}
            have = held.get(label)
            wrong = ["missing"] if have is None else differs(have, top, values) + (
                [] if sorted(have.get("tags") or []) == tags else ["tags"])
            # Prowlarr gives an indexer whose definition it cannot read none of what it carries, and never asks its site.
            if have and have.get("implementation") == "Cardigann" and spec["definition"] not in moved and not (
                    have.get("capabilities") or {}).get("categories"):
                say("FAIL", "Prowlarr cannot read the definition %s of %s: sudo ../tools/stack.sh . logs prowlarr" % (
                    spec["definition"], label))
                continue
            if not wrong:
                say("OK", what)
                if not have["enable"]:
                    continue    # nobody asks its site
                rest = resting.get(have["id"])
                if rest and check:
                    say("note", "%s gave Prowlarr nothing at %s, and Prowlarr asks it again by itself from %s%s" % (
                        label, by_clock(rest["mostRecentFailure"]), by_clock(rest["disabledTill"]),
                        ". make downloads tells whether it refuses its account" if "${" in str(spec.get("settings")) else ""))
                elif rest or label in accounts and not check:
                    asking.append((label, have, None))
                continue
            if check:
                say("FAIL", "Prowlarr's indexer %s %s: make downloads" % (
                    label, "is missing" if have is None else "differs in %s" % ", ".join(wrong)))
                continue
            # An indexer moved to another definition takes that one's fields.
            base = defs.get(spec["definition"]) if spec["definition"] in moved else have
            if base is None:
                say("FAIL", "Prowlarr has no definition %s for %s%s" % (spec["definition"], label, (
                    ", having fetched none: %s" % unfetched) if unfetched else ", among those it fetched just now"),
                    waiting if unfetched else failed)
                continue
            item = dict(with_fields(base, values), name=label, tags=tags, **top)
            # Prowlarr takes a choice its definition has not got, and then fails at each search.
            for f in item["fields"]:
                choices = [x["value"] for x in f.get("selectOptions") or []]
                if f["name"] in values and choices and f["value"] not in choices:
                    raise Refused("%s is %s, and the definition has only %s" % (
                        f["name"], f["value"], ", ".join("%s (%s)" % (x["value"], x["name"]) for x in f["selectOptions"])))
            # The template's sync profile is 0, which Prowlarr refuses.
            if not item.get("appProfileId"):
                item["appProfileId"] = min(sync_profiles)
            if have is None:
                have = call(p, "/indexer", "POST", dict(item, enable=False))
                new.add(have["id"])
                # Switched on before an *arr has its copy, it would leave that
                # one switched off.
                settled(new)
            asking.append((label, dict(item, id=have["id"]), what))
        except Refused as error:
            say("FAIL", "Prowlarr's indexer %s: %s" % (label, error))
    sites = [label for label, item, _ in asking if item["enable"]]
    if sites:
        say("note", "Prowlarr asks %s, up to two minutes for a site that does not answer" % listed(sites))
    dumb = []
    for label, item, what in asking:
        why = None
        try:
            if item["enable"]:
                try:
                    call(p, "/indexer/test", "POST", item)
                except Refused as error:
                    why = no_answer(error, label in accounts)
                    if why is None:
                        raise
                    dumb.append(label)
            if what:
                call(p, "/indexer/%d?forceSave=true" % item["id"], "PUT", item)
                say("SET", what)
                settled(new)
            elif not why:
                say("OK", "%s answers Prowlarr%s" % (label, " again" if item["id"] in resting else ""))
            if why:
                say("note", "%s gave Prowlarr nothing, and Prowlarr asks it again by itself: %s" % (label, why), silent)
        except Refused as error:
            if why:
                # Prowlarr asks a Newznab site what it carries before it
                # switches it on, whatever it is told (IndexerFactory.cs).
                say("FAIL", "Prowlarr's indexer %s stays switched off, having had no answer: %s" % (label, why), waiting)
            else:
                say("FAIL", "Prowlarr's indexer %s: %s" % (label, error))
    if len(dumb) > 1 and len(dumb) == len([spec for spec in specs if spec.get("enable", True)]):
        say("note", "None of the %d sites answered, so look at the tunnel first: sudo ../tools/stack.sh . logs gluetun"
            % len(dumb), silent)
except Refused as error:
    declared = None
    say("FAIL", "Prowlarr: %s" % error)

# What each *arr holds of them. Prowlarr hands a copy to each whose categories
# an indexer carries as it is made, and later tries again only past the *arr's
# test. So a copy that is missing or not as Prowlarr has it is put right in
# the *arr.
try:
    took = {}       # each copy put right, by whether the *arr took it
    if declared is not None and not check:
        for name, items in lacking().items():
            for item in items if not isinstance(items, Refused) else []:
                label = item[1]["name"]
                try:
                    hand(ARRS[name], *item[:4])
                    took[name, label] = True
                    say("SET", "%s holds %s, past its own test of it" % (ARRS[name]["title"], label))
                except Refused as error:
                    took[name, label] = False
                    say("FAIL", "%s does not take %s: %s" % (ARRS[name]["title"], label, error))
    for name, items in (lacking() if declared is not None else {}).items():
        title = ARRS[name]["title"]
        if isinstance(items, Refused):
            say("FAIL", "%s's indexers: %s" % (title, items))
            continue
        for _, top, _, _, wrong in items:
            taken = took.get((name, top["name"]))
            if taken is not False:
                say("FAIL", "%s's %s %s%s" % (title, top["name"], "is missing" if wrong == ["missing"] else
                    "differs from Prowlarr's in %s" % ", ".join(wrong), ", even put right" if taken else ": make downloads"))
        if not items:
            say("OK", "%s searches every indexer Prowlarr has for it" % title)
except Refused as error:
    say("FAIL", "the indexers each *arr holds: %s" % error)


# ------------------------------------------- each *arr, once Prowlarr synced
def matches(have, want):
    """The keys a saved item holds otherwise than wanted, a list compared as a set."""
    return sorted(k for k, v in want.items() if (sorted(have.get(k) or []) != sorted(v) if isinstance(v, list)
                                                    else have.get(k) != v))


for name, spec in (decl.get("arrs") or {}).items():
    app = ARRS[name]
    if not enabled(spec):
        continue
    title = app["title"]
    # A release profile for each indexer whose releases the *arr refuses by
    # words, given for that indexer alone, so another indexer's are untouched.
    try:
        copies = {i.get("name"): i for i in call(app, "/indexer")}
        release_profiles = call(app, "/releaseprofile")
        for key, ispec in (decl.get("indexers") or {}).items():
            terms = ispec.get("must_not_contain")
            copy = copies.get("%s (Prowlarr)" % ispec["name"])
            if not terms or copy is None:
                continue
            want = {"enabled": True, "required": [], "ignored": list(terms), "indexerId": copy["id"], "tags": []}
            if name in NAMED_PROFILES:
                want["name"] = copy["name"]
            mine = [r for r in release_profiles if r.get("indexerId") == copy["id"]
                    or name in NAMED_PROFILES and r.get("name") == copy["name"]]
            have = mine[0] if mine else None
            wrong = ["missing"] if have is None else matches(have, want)
            what = "%s refuses a release from %s that holds %s" % (title, copy["name"], " or ".join(terms))
            if not wrong:
                say("OK", what)
            elif check:
                say("FAIL", "%s's release profile for %s %s: make downloads" % (
                    title, copy["name"], "is missing" if have is None else "differs in %s" % ", ".join(wrong)))
            elif have is None:
                call(app, "/releaseprofile", "POST", want)
                say("SET", what)
            else:
                call(app, "/releaseprofile/%d" % have["id"], "PUT", dict(have, **want))
                say("SET", what)
    except Refused as error:
        say("FAIL", "%s's release profiles: %s" % (title, error))

    # Jellyfin told of each change to the *arr's files, once its key exists,
    # which setup's jellyfin step makes (jellyfin-setup.sh). A key it replaced
    # fails the connection's test here, which puts the new one in its place.
    if not spec.get("jellyfin"):
        continue
    try:
        mine = [n for n in call(app, "/notification") if n.get("name") == JELLYFIN]
        have = mine[0] if mine else None
        if not env.get("JELLYFIN_API_KEY"):
            say("note", "%s tells Jellyfin of nothing until JELLYFIN_API_KEY is in .env: make jellyfin makes it,"
                " and make downloads then connects it" % title)
            continue
        schema = [x for x in call(app, "/notification/schema") if x.get("implementation") == "MediaBrowser"][0]
        known = {f["name"] for f in schema.get("fields", [])}
        values = {k: v for k, v in {"host": "jellyfin", "port": 8096, "useSsl": False, "urlBase": "",
                                    "apiKey": env["JELLYFIN_API_KEY"], "notify": False, "updateLibrary": True,
                                    "mapFrom": "", "mapTo": ""}.items() if k in known}
        top = {e: True for e in JELLYFIN_EVENTS if schema.get("supports" + e[0].upper() + e[1:])}
        top["implementation"] = "MediaBrowser"
        wrong = ["missing"] if have is None else differs(have, top, values)
        broken = None if wrong else tested(app, "/notification", have)
        if not wrong and not broken:
            say("OK", "%s tells Jellyfin of each import" % title)
        elif check:
            say("FAIL", "%s's connection %s %s: make downloads" % (title, JELLYFIN, "is missing" if have is None else
                "differs in %s" % ", ".join(wrong) if wrong else "fails its test: %s" % broken))
        else:
            item = dict(with_fields(have or schema, values), name=JELLYFIN, tags=[], **top)
            if have is None:
                call(app, "/notification", "POST", item)
            else:
                call(app, "/notification/%d" % have["id"], "PUT", item)
            say("SET", "%s tells Jellyfin of each import, by JELLYFIN_API_KEY" % title)
    except Refused as error:
        say("FAIL", "%s's connection to Jellyfin: %s" % (title, error))


# --------------------------------------------------------------- Profilarr
# Its login is claimed by whoever reaches it first, so it is made here as
# soon as Profilarr answers, as each *arr's is. Its database is a git
# repository, whose default branch is now Profilarr V2's, which V1 cannot
# read, so the declared branch is checked out after the clone. Nothing pulls
# it after that: a newer profile is the household's to take in its UI.
awaited = set()     # the profiles no *arr has yet for want of the database


def profilarr_quality(quality):
    opener = profilarr_session()
    try:
        profilarr(opener, "/auth/setup")
        unclaimed = True
    except Refused as error:
        if error.code != 400:
            raise
        unclaimed = False
    if unclaimed:
        if check:
            say("FAIL", "Profilarr has no login, so whoever opens it first makes one: make downloads")
            return
        if not env.get("ARR_USER") or not env.get("ARR_PASSWORD"):
            say("FAIL", "Profilarr has no login, and ARR_USER or ARR_PASSWORD is empty in .env")
            return
        profilarr(opener, "/auth/setup", "POST", {"username": env["ARR_USER"], "password": env["ARR_PASSWORD"]})
        say("SET", "Profilarr signs in as %s, with ARR_PASSWORD" % env["ARR_USER"])
    try:
        profilarr(opener, "/auth/authenticate", "POST", {"username": env.get("ARR_USER", ""),
                                                          "password": env.get("ARR_PASSWORD", "")})
    except Refused as error:
        if error.code in (400, 401):
            say("note", "Profilarr keeps its own login, not ARR_USER's, so its quality profiles are left as they are")
            return
        raise
    if not unclaimed:
        say("OK", "Profilarr signs in as %s" % env["ARR_USER"])

    status = (profilarr(opener, "/git/status") or {}).get("data") or {}
    if not status.get("branch"):
        if check:
            say("FAIL", "Profilarr holds no profile database: make downloads clones %s" % quality["database"])
            return
        say("note", "Profilarr clones its profile database, which takes minutes where GitHub does not answer")
        try:
            profilarr(opener, "/git/clone", "POST", {"gitRepo": quality["database"]})
        except Refused as error:
            # git's own last words, from the middle of Profilarr's.
            why = (re.findall(r"fatal: (.*)", str(error)) or [str(error)])[-1]
            if not re.search(r"unable to access|RPC failed|early EOF|unexpected disconnect|hung up|timed out", str(error)):
                raise Refused("its profile database: %s" % why) from None
            say("FAIL", "Profilarr has no profile database, so no *arr has its profiles: %s" % why, waiting)
            awaited.update(quality["profiles"])
            return
        status = (profilarr(opener, "/git/status") or {}).get("data") or {}
        say("SET", "Profilarr's profile database, %s" % quality["database"])
    if status.get("branch") != quality["branch"]:
        if check:
            say("FAIL", "Profilarr's profile database is on %s, not %s: make downloads" % (status.get("branch"),
                                                                                           quality["branch"]))
            return
        profilarr(opener, "/git/checkout", "POST", {"branch": quality["branch"]})
        say("SET", "Profilarr's profile database on its %s branch, which V1 reads" % quality["branch"])
    else:
        say("OK", "Profilarr's profile database is on its %s branch" % quality["branch"])

    held = {c.get("name"): c for c in (profilarr(opener, "/arr/config") or {}).get("data") or []}
    for name in ("sonarr", "radarr"):
        app = ARRS[name]
        want = {"name": app["title"], "type": name, "tags": [], "arrServer": "http://%s:%d" % (name, app["port"]),
                "apiKey": env[app["key"]], "data_to_sync": {"profiles": list(quality["profiles"]), "customFormats": []},
                "sync_method": "schedule", "sync_interval": 1440, "import_as_unique": False}
        have = held.get(app["title"])
        wrong = ["missing"] if have is None else sorted(k for k, v in want.items() if have.get(k) != v)
        try:
            if wrong and check:
                say("FAIL", "Profilarr's %s %s: make downloads" % (app["title"], "is missing" if have is None else
                                                                 "differs in %s" % ", ".join(wrong)))
                continue
            if wrong:
                profilarr(opener, "/arr/ping", "POST", {"url": want["arrServer"], "apiKey": want["apiKey"], "type": name})
                if have is None:
                    profilarr(opener, "/arr/config", "POST", want)
                else:
                    profilarr(opener, "/arr/config/%d" % have["id"], "PUT", want)
                say("SET", "Profilarr syncs %s into %s daily" % (", ".join(quality["profiles"]), app["title"]))
                held = {c.get("name"): c for c in (profilarr(opener, "/arr/config") or {}).get("data") or []}
            else:
                say("OK", "Profilarr syncs %s into %s daily" % (", ".join(quality["profiles"]), app["title"]))
            held_profiles = {x["name"] for x in call(app, "/qualityprofile")}
            missing = [x for x in quality["profiles"] if x not in held_profiles]
            if missing and not check:
                profilarr(opener, "/arr/config/%d/sync" % held[app["title"]]["id"], "POST")
                held_profiles = {x["name"] for x in call(app, "/qualityprofile")}
                missing = [x for x in quality["profiles"] if x not in held_profiles]
            if missing:
                say("FAIL", "%s lacks %s, which Profilarr syncs%s" % (app["title"], ", ".join(missing),
                                                                     ": make downloads" if check else ", even asked again"))
            else:
                say("OK", "%s holds %s" % (app["title"], ", ".join(quality["profiles"])))
        except Refused as error:
            say("FAIL", "Profilarr's %s: %s" % (app["title"], error))


if decl.get("quality") and "profilarr" in profiles:
    try:
        profilarr_quality(decl["quality"])
    except Refused as error:
        say("FAIL", "Profilarr: %s" % error)

# ------------------------------------------------------------------- Seerr
# Its own setup signs Jellyfin's administrator in, which nothing here can do,
# so what follows waits for it, and for its key, which the env step adopts
# from Seerr's settings into .env.
def seerr_servers(requests):
    for name in ("radarr", "sonarr"):
        if name not in requests:
            continue
        app, spec = ARRS[name], (decl.get("arrs") or {})[name]
        wanted = requests[name]["quality_profile"]
        try:
            # Seerr answers with what it read there up to an hour before, and
            # reads it again, for its next answer, once that is ten seconds old
            # (getRolling in externalapi.ts at v3.5.2). So what Profilarr has
            # just synced there can take it twelve.
            for look in range(2 if check else 7):
                time.sleep(2 if look else 0)
                found = seerr("/settings/%s/test" % name, "POST", {"hostname": name, "port": app["port"], "useSsl": False,
                                                                    "apiKey": env[app["key"]], "baseUrl": ""})
                profile = [x for x in found.get("profiles") or [] if x.get("name") == wanted]
                roots = {str(f.get("path", "")).rstrip("/") for f in found.get("rootFolders") or []}
                if profile and spec["root"] in roots or wanted in awaited:
                    break
            if not profile and wanted in awaited:
                say("FAIL", "Seerr sends %s no request until Profilarr syncs %s there" % (app["title"], wanted), waiting)
                continue
            if not profile:
                raise Refused("%s has no quality profile %s, only %s" % (app["title"], wanted, ", ".join(
                    str(x.get("name")) for x in found.get("profiles") or [])))
            if spec["root"] not in roots:
                raise Refused("%s has no root folder %s to send requests to" % (app["title"], spec["root"]))
            want = {"name": app["title"], "hostname": name, "port": app["port"], "apiKey": env[app["key"]],
                    "useSsl": False, "baseUrl": "", "activeProfileId": profile[0]["id"], "activeProfileName": wanted,
                    "activeDirectory": spec["root"], "is4k": False, "isDefault": True, "syncEnabled": False,
                    "preventSearch": False}
            if name == "radarr":
                want["minimumAvailability"] = "released"
            else:
                want.update(seriesType="standard", animeSeriesType="anime", activeAnimeProfileId=profile[0]["id"],
                            activeAnimeProfileName=wanted, activeAnimeDirectory=spec["root"], enableSeasonFolders=True,
                            monitorNewItems="all")
            mine = [x for x in seerr("/settings/%s" % name) or []
                    if not x.get("is4k") and (x.get("hostname") == name or x.get("name") == app["title"])]
            have = mine[0] if mine else None
            wrong = ["missing"] if have is None else sorted(k for k, v in want.items() if have.get(k) != v)
            what = "Seerr sends requests to %s, into %s, with the profile %s" % (app["title"], spec["root"], wanted)
            if not wrong:
                say("OK", what)
            elif check:
                say("FAIL", "Seerr's server %s %s: make downloads" % (app["title"], "is missing" if have is None else
                    "differs in %s" % ", ".join(wrong)))
            elif have is None:
                extra = {"tags": [], "tagRequests": False, "overrideRule": [], "externalUrl": ""}
                if name == "sonarr":
                    extra["animeTags"] = []
                seerr("/settings/%s" % name, "POST", dict(want, **extra))
                say("SET", what)
            else:
                # Seerr refuses a body that names the server's id, which the
                # path gives (request/body/id is read-only).
                body = {k: v for k, v in dict(have, **want).items() if k != "id"}
                seerr("/settings/%s/%d" % (name, have["id"]), "PUT", body)
                say("SET", what)
        except Refused as error:
            say("FAIL", "Seerr's server %s: %s" % (app["title"], error))


def seerr_sign_in(local):
    main = seerr("/settings/main") or {}
    want = {"localLogin": local, "mediaServerLogin": True}
    wrong = sorted(k for k, v in want.items() if main.get(k) != v)
    what = "Seerr signs people in with Jellyfin%s" % (" or a local account" if local else " alone")
    if not wrong:
        say("OK", what)
    elif main.get("mediaServerType") != SEERR_JELLYFIN:
        say("FAIL", "Seerr's sign-in is left as it is: its media server is not Jellyfin, whose sign-in could then admit"
            " no one")
    elif check:
        say("FAIL", "Seerr's %s differs from the file: make downloads" % ", ".join(wrong))
    else:
        seerr("/settings/main", "POST", want)
        say("SET", what)


requests = decl.get("requests") or {}
if requests and "requests" in profiles:
    try:
        if not (seerr("/settings/public", key=False) or {}).get("initialized"):
            say("note", "Seerr's own setup is not done, so it sends requests nowhere yet: make firstrun does it as"
                " Jellyfin's administrator, or says why it cannot")
        elif not env.get("SEERR_API_KEY"):
            say("note", "SEERR_API_KEY is not in .env, so Seerr is left as it is: make firstrun adopts it from Seerr's"
                " settings")
        else:
            seerr_servers(requests)
            if "local_sign_in" in requests:
                seerr_sign_in(requests["local_sign_in"])
    except Refused as error:
        say("FAIL", "Seerr: %s" % error)

# ------------------------------------------------------------------ Bazarr
# Its key is in its own settings from its first start, and the env step
# adopts it. With no login, its page hands that key to anyone, so ARR_USER's
# is set where it has none, as it is for the *arrs.
def bazarr_subtitles(subtitles):
    held = bazarr("/system/settings")
    auth = held.get("auth") or {}
    if auth.get("type"):
        if auth.get("username") == env.get("ARR_USER"):
            say("OK", "Bazarr signs in as %s" % auth["username"])
        else:
            say("note", "Bazarr keeps its own login, %s, not ARR_USER's" % auth.get("username"))
    elif check:
        say("FAIL", "Bazarr has no login, so its page hands its API key to anyone: make downloads")
    elif not env.get("ARR_USER") or not env.get("ARR_PASSWORD"):
        say("FAIL", "Bazarr has no login, and ARR_USER or ARR_PASSWORD is empty in .env")
    else:
        bazarr("/system/settings", {"settings-auth-type": "form", "settings-auth-username": env["ARR_USER"],
                                    "settings-auth-password": env["ARR_PASSWORD"]})
        if (bazarr("/system/settings").get("auth") or {}).get("type") != "form":
            raise Refused("Bazarr did not keep its login")
        say("SET", "Bazarr signs in as %s, with ARR_PASSWORD" % env["ARR_USER"])

    # Sonarr and Radarr, at the loopback Bazarr shares with them in gluetun's
    # namespace.
    form = {}
    for name in ("sonarr", "radarr"):
        app = ARRS[name]
        # Bazarr keeps a base URL without its trailing slash, so none at all
        # for the *arrs', which are at the root.
        want = {"ip": "localhost", "port": app["port"], "apikey": env[app["key"]], "base_url": "", "ssl": False}
        section = held.get(name) or {}
        wrong = sorted(k for k, v in want.items() if section.get(k) != v)
        if not (held.get("general") or {}).get("use_" + name):
            wrong.append("use_" + name)
        if not wrong:
            say("OK", "Bazarr reads %s's library" % app["title"])
        elif check:
            say("FAIL", "Bazarr's %s differs in %s: make downloads" % (app["title"], ", ".join(wrong)))
        else:
            form["settings-general-use_" + name] = "true"
            form.update({"settings-%s-%s" % (name, k): (str(v).lower() if isinstance(v, bool) else str(v))
                         for k, v in want.items()})
    if form:
        bazarr("/system/settings", form)
        say("SET", "Bazarr reads Sonarr's and Radarr's libraries")

    # One language profile, given to each new series and film.
    languages = list(subtitles["languages"])
    label = "Subtitles: %s" % ", ".join(languages)
    found = [x for x in bazarr("/system/languages/profiles") or [] if x.get("name") == label]
    general = held.get("general") or {}
    enabled = sorted(x.get("code2") for x in bazarr("/system/languages") or [] if x.get("enabled"))
    if found and [i.get("language") for i in found[0].get("items", [])] == languages \
            and sorted(languages) == enabled \
            and general.get("serie_default_enabled") and general.get("movie_default_enabled") \
            and str(general.get("serie_default_profile")) == str(found[0]["profileId"]) \
            and str(general.get("movie_default_profile")) == str(found[0]["profileId"]):
        say("OK", "Bazarr gives each new series and film subtitles in %s" % ", ".join(languages))
    elif check:
        say("FAIL", "Bazarr's languages or their profile differ from the file's: make downloads")
    else:
        profiles_held = bazarr("/system/languages/profiles") or []
        profile_id = found[0]["profileId"] if found else max([x["profileId"] for x in profiles_held] or [0]) + 1
        mine = [x for x in profiles_held if x["profileId"] != profile_id]
        mine.append({"profileId": profile_id, "name": label, "cutoff": None, "mustContain": [], "mustNotContain": [],
                     "originalFormat": None, "tag": None,
                     "items": [{"id": i + 1, "language": code, "audio_exclude": "False", "audio_only_include": "False",
                                "hi": "False", "forced": "False"} for i, code in enumerate(languages)]})
        bazarr("/system/settings", {"languages-enabled": languages, "languages-profiles": json.dumps(mine),
                                    "settings-general-serie_default_enabled": "true",
                                    "settings-general-serie_default_profile": str(profile_id),
                                    "settings-general-movie_default_enabled": "true",
                                    "settings-general-movie_default_profile": str(profile_id)})
        say("SET", "Bazarr gives each new series and film subtitles in %s" % ", ".join(languages))

    providers = list(subtitles["providers"])
    have = list((bazarr("/system/settings").get("general") or {}).get("enabled_providers") or [])
    if sorted(have) == sorted(providers):
        say("OK", "Bazarr searches %s" % ", ".join(providers))
    elif check:
        say("FAIL", "Bazarr's providers are %s, not %s: make downloads" % (", ".join(have) or "none", ", ".join(providers)))
    else:
        bazarr("/system/settings", {"settings-general-enabled_providers": providers})
        say("SET", "Bazarr searches %s" % ", ".join(providers))


if decl.get("subtitles") and "subtitles" in profiles:
    if not env.get("BAZARR_API_KEY"):
        say("note", "BAZARR_API_KEY is not in .env, so Bazarr is left as it is: make firstrun adopts it from Bazarr's"
            " settings")
    else:
        try:
            bazarr_subtitles(decl["subtitles"])
        except Refused as error:
            say("FAIL", "Bazarr: %s" % error)

# --------------------------------------------------------------------- qui
# The household's frontend for qBittorrent, which the gateway serves at
# qbit.DOMAIN. Its one account is made before it first serves anyone
# (qui-account.sh), and this signs in as it, as the *arrs' converge signs in
# by their keys. Its instance asks qBittorrent at its gluetun alias, by the API
# key every other client presents, so no WebUI password is stored in qui,
# with local filesystem access to /data/torrents, which the stack gives it at
# qBittorrent's own path. Its orphan scan lists files no torrent names, older
# than the grace, so an extract Unpackerr made is imported before a scan
# lists it, and deletes nothing unconfirmed with auto-cleanup off.
QUI_HOST = "http://qbittorrent:8080"


def qui_frontend(spec):
    if not env.get("QUI_USER") or not env.get("QUI_PASSWORD"):
        say("note", "QUI_USER or QUI_PASSWORD is empty in .env, so qui is left as it is")
        return
    cookie = {}
    try:
        qui(cookie, "/auth/login", "POST", {"username": env["QUI_USER"], "password": env["QUI_PASSWORD"]})
    except Refused as error:
        if error.code == 401:
            say("note", "qui keeps its own password, not QUI_PASSWORD, so its instance is left as it is")
            return
        if error.code == 428:
            say("FAIL", "qui has no account, so its setup page makes one for whoever opens it first:"
                " sudo ./scripts/qui-account.sh")
            return
        raise
    name = spec["instance"]
    held = [i for i in qui(cookie, "/instances") or [] if i.get("name") == name]
    have = held[0] if held else None
    wrong = ["missing"] if have is None else [k for k, ok in (
        ("its host", have.get("host") == QUI_HOST), ("its API key", have.get("hasApiKey") is True),
        ("its account", not have.get("username")),
        ("its filesystem access", have.get("hasLocalFilesystemAccess") is True),
        ("being on", have.get("isActive") is True)) if not ok]
    broken = None
    if not wrong:
        test = qui(cookie, "/instances/%d/test" % have["id"], "POST") or {}
        broken = None if test.get("connected") else str(test.get("error") or test.get("message") or "no reason given")
    what = "qui's instance %s reaches qBittorrent by its API key, with its downloads at /data/torrents" % name
    if not wrong and not broken:
        say("OK", what)
    elif check:
        say("FAIL", "qui's instance %s %s: make downloads" % (name, "is missing" if have is None else
            "differs in %s" % listed(wrong) if wrong else "fails its test, %s" % broken))
        return
    else:
        body = {"name": name, "host": QUI_HOST, "username": "", "password": "", "apiKey": env["QBITTORRENT_API_KEY"],
                "hasLocalFilesystemAccess": True}
        if have is None:
            have = qui(cookie, "/instances", "POST", body)
        else:
            qui(cookie, "/instances/%d" % have["id"], "PUT", body)
            if have.get("isActive") is not True:
                qui(cookie, "/instances/%d/status" % have["id"], "PUT", {"isActive": True})
        # It connects as it saves, and its test asks again.
        for _ in range(30):
            test = qui(cookie, "/instances/%d/test" % have["id"], "POST") or {}
            if test.get("connected"):
                break
            time.sleep(2)
        else:
            raise Refused("qui saved %s and its test still fails, %s" % (
                name, test.get("error") or test.get("message") or "no reason given"))
        say("SET", what)

    orphan = spec["orphan_scan"]
    want = {"gracePeriodMinutes": orphan["grace_minutes"], "autoCleanupEnabled": orphan["auto_cleanup"]}
    settings = qui(cookie, "/instances/%d/orphan-scan/settings" % have["id"]) or {}
    wrong = sorted(k for k, v in want.items() if settings.get(k) != v)
    what = "qui's orphan scan waits %d minutes before it lists a file no torrent names, and deletes %s" % (
        want["gracePeriodMinutes"], "what it lists" if want["autoCleanupEnabled"] else "nothing unconfirmed")
    if not wrong:
        say("OK", what)
    elif check:
        say("FAIL", "qui's orphan scan differs in %s: make downloads" % ", ".join(wrong))
    else:
        qui(cookie, "/instances/%d/orphan-scan/settings" % have["id"], "PUT", want)
        kept = qui(cookie, "/instances/%d/orphan-scan/settings" % have["id"]) or {}
        if any(kept.get(k) != v for k, v in want.items()):
            raise Refused("qui did not keep its orphan scan settings")
        say("SET", what)


if decl.get("qui") and "qui" in profiles:
    try:
        qui_frontend(decl["qui"])
    except Refused as error:
        say("FAIL", "qui: %s" % error)

# ------------------------------------------------------------------- slskd
# Its configuration is rendered and read-only, so there is nothing to set:
# what it runs with is read back, signed in as ARR_USER, whose session is
# its administrator's. Soulseek's server can take a minute to answer a new
# client, so the converge waits that long before it says so. slskd asks it
# again by itself for as long as it gives no answer, and stops for good once
# it refuses the account or signs it in elsewhere (Client_Disconnected in
# Application.cs at 0.26.2).
if "soulseek" in profiles:
    try:
        token = (slskd(None, "/session") or {}).get("token")
        if not token:
            raise Refused("it gave no session to ARR_USER")
        options = slskd(token, "/options") or {}
        shared = (options.get("shares") or {}).get("directories") or []
        if decl.get("seeding") is False and shared:
            say("FAIL", "slskd shares %s on Soulseek, and seeding is false: its configuration is not the template's"
                % ", ".join(map(str, shared)))
        else:
            say("OK", "slskd shares nothing on Soulseek")
        loose = [k for k in ("remoteConfiguration", "remoteFileManagement") if options.get(k) is not False]
        if loose:
            say("FAIL", "slskd lets its web interface change %s: its configuration is not the template's"
                % " and ".join({"remoteConfiguration": "its settings", "remoteFileManagement": "files on disk"}[k]
                               for k in loose))
        for look in range(1 if check else 13):
            time.sleep(5 if look else 0)
            state = slskd(token, "/application") or {}
            signed_in = (state.get("server") or {}).get("isLoggedIn")
            if signed_in:
                break
        watchdog = state.get("connectionWatchdog") or {}
        if signed_in:
            say("OK", "slskd is signed in to Soulseek as %s" % ((options.get("soulseek") or {}).get("username") or "its account"))
        elif watchdog.get("isEnabled") or watchdog.get("isAttemptingConnection"):
            say("note", "slskd is not signed in to Soulseek, whose server gives it no answer, and asks again by itself",
                silent)
        else:
            say("FAIL", "slskd is not signed in to Soulseek and has stopped asking, its account refused or signed in"
                " elsewhere: sudo ../tools/stack.sh . logs slskd says which")
    except Refused as error:
        say("FAIL", "slskd: %s" % error)

# ----------------------------------------------------------------- the end
# What went by above, named again where it is read last. make smoke shows its
# own lines of a check.
if not check:
    for heading, lines in (
            ("Not in place, through a fault on this VM. Once it is mended, make downloads:", failed),
            ("Not in place, for want of an answer from outside this VM. make downloads tries again:", waiting),
            ("In place, while something outside does not answer. It is asked again by itself, with nothing to run:", silent)):
        if lines:
            print("\n%s\n%s" % (heading, "\n".join("  " + line for line in lines)))
sys.exit(1 if failed else 3 if waiting else 0)
PY
