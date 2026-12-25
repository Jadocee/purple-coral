#!/usr/bin/env bash
# media/scripts/downloads.sh, which wires the media VM's download side from
# config/static/downloads/downloads.yaml, against a stand-in for each app it
# speaks to, on a loopback address of the run's own. Each stand-in answers as
# the real one was seen to at its pin (media/docs/records.md, the download
# side): Prowlarr tests an indexer against its site as it saves one that is
# switched on, hands each *arr a copy the *arr tests again, and mixes two
# copies for one *arr that it fills in at once.
#
# What lies outside, the indexers' sites, Prowlarr's definitions, GitHub, the
# page FlareSolverr is tested by, the news server and Soulseek, answers as
# each case has it. Proved: a first converge with none of it there, then with
# all of it, then one that changes nothing, sites that fail for a while or
# from the start, an *arr's copy lost or mixed up, an account refused, an app
# that does not answer, and what --check says of each while it asks no site
# and none of Prowlarr's lists. Each run's exit status is held to 0 with all
# in place, 1 for a fault on the VM and 3 where all that is missing waits for
# something outside. Each case states what it expects, and the run exits 1 if
# any does not hold. It takes a minute or two. Run it when downloads.sh, the
# declaration or the pin of an app the script speaks to changes (the estate's
# AGENTS.md, section 6).
#
#   tests/media-downloads.sh    needs python3 with PyYAML, and nothing else
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 -I - "${ROOT}" <<'PY'
import copy
import datetime
import http.server
import json
import os
import pathlib
import random
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

import yaml

REPO = pathlib.Path(sys.argv[1])
# The apps' ports are the script's own, so the run takes an address of its own.
HOST = "127.%d.%d.%d" % (random.randint(64, 127), random.randint(0, 255), random.randint(1, 254))
KEYS = {name: "%x" % (i + 1) * 16 + "ab" * 8 for i, name in enumerate(
    ("PROWLARR", "SONARR", "RADARR", "LIDARR", "BOOKSHELF", "SEERR", "BAZARR", "JELLYFIN", "SABNZBD", "NEWS"))}
QBT_KEY, MASK = "qbt_" + "c" * 28, "*" * 8

outside = {}    # what each thing outside answers, "ok" where it is not named
asked = []      # each site asked, by its indexer's name
calls = []      # each request, as the app's name, the method and the path
down = set()    # the apps that take a request and answer nothing
lock = threading.RLock()


class Refuse(Exception):
    def __init__(self, code, body=None):
        self.code, self.body = code, body


def invalid(text, field=""):
    return Refuse(400, [{"propertyName": field, "errorMessage": text, "severity": "error"}])


def stamp(seconds=0):
    return (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=seconds)).strftime(
        "%Y-%m-%dT%H:%M:%SZ")


# What Prowlarr says of a site that fails (HttpIndexerBase.cs at v3.2.1), the
# last an account's refusal. A failed request's address can hold its key.
SAYS = {
    "silent": "Unable to connect to indexer, indexer's server is unavailable. Try again later. Http request timed out",
    "blocked": "Unable to access site.example, blocked by CloudFlare Protection.",
    "away": "Unable to connect to indexer, indexer's server is unavailable. Try again later. HTTP request failed:"
            " [503:ServiceUnavailable] [GET] at [https://site.example/api?t=caps&apikey=%s]" % KEYS["NEWS"],
    "refused": "Indexer returned result for RSS URL, Credentials appears to be invalid. Response: Incorrect user"
               " credentials",
    # What a site that refuses an account makes Prowlarr say otherwise: a 401 as it is asked what it carries and as it
    # is searched, a 403, and its own page's words at a login.
    "denied": "Unable to connect to indexer, check the log above the ValidationFailure for more details. HTTP request"
              " failed: [401:Unauthorized] [GET] at [https://site.example/api?t=caps&apikey=%s]" % KEYS["NEWS"],
    "expired": "Unable to connect to indexer. Indexer API call resulted in an unexpected StatusCode [Unauthorized]",
    "barred": "Unable to connect to indexer. Unexpected response status Forbidden code from indexer request",
    "login": "Unable to connect to indexer, check the log above the ValidationFailure for more details. Error: Username"
             " or password is incorrect"}


def fields(item):
    return {f["name"]: f.get("value") for f in item.get("fields") or []}


def template(implementation, named, **more):
    return dict(more, implementation=implementation, name="", tags=[],
                fields=[{"name": k, "value": v} for k, v in named.items()])


class Servarr:
    """What Prowlarr and each *arr share: a key, settings, and lists of providers. One is made from a schema, tested as
    it is saved, kept under an id and given back with its secrets masked."""
    lists = ()

    def __init__(self, title, api):
        self.title, self.api, self.key = title, api, KEYS[title.upper()]
        self.held = {name: [] for name in self.lists}
        self.config = {"host": {"id": 1, "username": ""}, "mediamanagement": {"id": 1, "copyUsingHardlinks": False},
                       "downloadclient": {"id": 1, "enableCompletedDownloadHandling": False}}
        self.plain, self.last = {}, 0

    def schema(self, name):
        return []

    def test(self, name, item):
        pass

    def spared(self, name, item, new, forced):
        """Whether the app saves this one without its test."""
        return forced and not new

    def saved(self, name, item, new):
        pass

    def shown(self, item):
        return dict(item, fields=[dict(f, value=MASK) if f["name"] == "apiKey" and f.get("value") else f
                                  for f in item["fields"]]) if item.get("fields") else item

    def whole(self, item, have):
        """The item with each secret it gives masked as it is held."""
        known = fields(have or {})
        return dict(item, fields=[dict(f, value=known.get(f["name"])) if f.get("value") == MASK else f
                                  for f in item["fields"]]) if item.get("fields") else item

    def add(self, name, item, forced=False):
        if not self.spared(name, item, True, forced):
            self.test(name, item)
        self.last += 1
        item = dict(item, id=self.last)
        self.held[name].append(item)
        self.saved(name, item, True)
        return item

    def put(self, name, item, forced=False):
        i = next((i for i, x in enumerate(self.held[name]) if x["id"] == item["id"]), None)
        if i is None:
            raise Refuse(404, {"message": "NotFound"})
        item = self.whole(item, self.held[name][i])
        if not self.spared(name, item, False, forced):
            self.test(name, item)
        self.held[name][i] = item
        self.saved(name, item, False)
        return item

    def drop(self, name, number):
        if number not in {x["id"] for x in self.held[name]}:
            raise Refuse(404, {"message": "NotFound"})
        self.held[name] = [x for x in self.held[name] if x["id"] != number]

    def answer(self, method, path, query, raw, headers):
        if headers.get("X-Api-Key") != self.key:
            raise Refuse(401, {"error": "Unauthorized"})
        if not path.startswith("/api/%s/" % self.api):
            return self.other(path)
        name, _, rest = path[len(self.api) + 6:].partition("/")
        body = json.loads(raw) if raw else None
        if name == "config":
            if method == "PUT":
                self.config[rest.split("/")[0]].update(body)
            return self.config[rest.split("/")[0]]
        if name in self.plain and method == "GET":
            return self.plain[name]
        if name not in self.held:
            return self.special(name, rest, body)
        if rest == "schema":
            return self.schema(name)
        if rest == "test":
            have = next((x for x in self.held[name] if x["id"] == body.get("id")), None)
            self.test(name, self.whole(body, have))
            return {}
        forced = "forceSave=true" in query
        if method == "GET":
            return [self.shown(x) for x in self.held[name]]
        if method == "POST":
            return self.shown(self.add(name, body, forced))
        if method == "PUT":
            return self.shown(self.put(name, dict(body, id=int(rest)), forced))
        self.drop(name, int(rest))
        return {}

    def special(self, name, rest, body):
        raise Refuse(404, {"message": "NotFound"})

    def other(self, path):
        raise Refuse(404, {"message": "NotFound"})


SWITCHES = ("enableRss", "enableAutomaticSearch", "enableInteractiveSearch")
CLIENT = {"host": "", "port": 0, "useSsl": False, "urlBase": "", "apiKey": "", "username": "", "password": "",
          "initialState": 0, "sequentialOrder": False, "firstAndLast": False}


def client_test(item):
    given = fields(item)
    want = {"QBittorrent": (8080, QBT_KEY), "Sabnzbd": (8085, KEYS["SABNZBD"])}[item["implementation"]]
    if (given["port"], given["apiKey"]) != want:
        raise invalid("Authentication failure", "ApiKey")


def client_schema(categories):
    return [template(i, dict(CLIENT, **{c: "" for c in categories}), enable=True, priority=1)
            for i in ("QBittorrent", "Sabnzbd")]


class Arr(Servarr):
    lists = ("rootfolder", "downloadclient", "indexer", "releaseprofile", "notification")

    def __init__(self, title, api, kind, mine):
        super().__init__(title, api)
        self.kind, self.mine = kind, mine
        self.plain = {"qualityprofile": [{"id": 1, "name": "Any"}, {"id": 2, "name": "Standard"}, {"id": 3, "name": "eBook"}],
                      "metadataprofile": [{"id": 1, "name": "Standard"}]}

    def schema(self, name):
        if name == "downloadclient":
            return client_schema([x + y for x in ("tv", "movie", "music") for y in ("Category", "ImportedCategory")])
        if name == "notification":
            return [template("MediaBrowser", {"host": "", "port": 8096, "useSsl": False, "apiKey": "", "notify": False,
                                              "updateLibrary": True}, supportsOnDownload=True, onDownload=False)]
        return [template(i, {"baseUrl": "", "apiPath": "/api", "apiKey": "", "categories": [], "minimumSeeders": 1},
                         priority=25, **{s: False for s in SWITCHES}) for i in ("Torznab", "Newznab")]

    def spared(self, name, item, new, forced):
        # A new one is tested whatever the caller says, but for one that is
        # switched off (ProviderControllerBase.cs).
        return forced and not new or name == "indexer" and not any(item.get(s) for s in SWITCHES)

    def test(self, name, item):
        given = fields(item)
        if name == "downloadclient":
            client_test(item)
        elif name == "notification" and given["apiKey"] != KEYS["JELLYFIN"]:
            raise invalid("Unable to send test message", "ApiKey")
        elif name == "indexer":
            site = prowlarr.named(re.search(r"/(\d+)/$", given["baseUrl"]).group(1))
            if prowlarr.resting(site):
                raise invalid("Unable to connect to indexer: HTTP request failed: [429:TooManyRequests]")
            if self.title in outside.get(site, {}).get("empty", ()):
                raise invalid("Query successful, but no results in the configured categories were returned from your"
                              " indexer. This may be an issue with the indexer or your indexer category settings.")


# Each site's definition, and what its releases are, by the *arr that takes
# them. Prowlarr holds the first and the estate's own without fetching any.
CATEGORIES = {"Sonarr": 5000, "Radarr": 2000, "Lidarr": 3000, "Bookshelf": 7000}
DEFINITIONS = {"Knaben": {}, "internetarchive-quality": {"titleOnly": False}, "Newznab": {"baseUrl": "", "apiPath": "/api", "apiKey": ""},
               "nyaasi": {"filter-id": 0, "sonarr_compatibility": False, "radarr_compatibility": False}, "thepiratebay": {},
               "limetorrents": {}}
HELD = ("Knaben", "internetarchive-quality", "Newznab")
CHOICES = {"filter-id": ("No filter", "No remakes", "Trusted only")}


class Prowlarr(Servarr):
    lists = ("tag", "indexerproxy", "applications", "downloadclient", "indexer")

    def __init__(self):
        super().__init__("Prowlarr", "v1")
        self.fetched, self.log, self.failed, self.shared = False, [], {}, {}
        self.plain = {"appprofile": [dict({"id": 1, "name": "Standard", "minimumSeeders": 1}, **{s: True for s in SWITCHES})]}

    def named(self, number):
        return next(i["name"] for i in self.held["indexer"] if i["id"] == int(number))

    def answer(self, method, path, query, raw, headers):
        return super().answer(method, path.replace("/indexerProxy", "/indexerproxy"), query, raw, headers)

    def schema(self, name):
        if name == "indexerproxy":
            return [template("FlareSolverr", {"host": "", "requestTimeout": 60})]
        if name == "applications":
            return [template(a.kind, {"prowlarrUrl": "", "baseUrl": "", "apiKey": "", "syncCategories": [a.mine]},
                             syncLevel="addOnly") for a in arrs]
        if name == "downloadclient":
            return client_schema(["category"])
        found = [template("Newznab" if d == "Newznab" else "Cardigann", dict(own, **{
            "torrentBaseSettings.appMinimumSeeders": None, "torrentBaseSettings.seedRatio": None,
            "torrentBaseSettings.seedTime": None}), definitionName=d, appProfileId=0, priority=25, enable=False,
            protocol="usenet" if d == "Newznab" else "torrent", capabilities={"categories": [
                {"id": c, "subCategories": []} for c in CATEGORIES.values()], "searchParams": ["q"]})
            for d, own in DEFINITIONS.items() if self.fetched or d in HELD]
        for f in (f for item in found for f in item["fields"] if f["name"] in CHOICES):
            f["selectOptions"] = [{"value": n, "name": c} for n, c in enumerate(CHOICES[f["name"]])]
        return found

    def shown(self, item):
        # One whose definition it cannot read carries nothing.
        return dict(super().shown(item), **({"capabilities": {"categories": []}} if outside.get("unreadable") and
                                            item.get("definitionName") == outside["unreadable"] else {}))

    def spared(self, name, item, new, forced):
        return forced and not new or name == "indexer" and not item["enable"] or name == "indexerproxy" and not item["tags"]

    def ask(self, label):
        """Prowlarr asks an indexer's site, and holds one that fails back for a while."""
        asked.append(label)
        said = outside.get(label, {}).get("says")
        if said:
            self.failed.setdefault(label, stamp())
            raise invalid(SAYS[said])
        self.failed.pop(label, None)

    def resting(self, label):
        return label in self.failed

    def test(self, name, item):
        if name == "indexer":
            if not item.get("appProfileId"):
                raise invalid("'App Profile Id' must be greater than '0'.", "AppProfileId")
            self.ask(item["name"])
        elif name == "applications":
            theirs = next(a for a in arrs if a.kind == item["implementation"])
            if theirs.title in down or fields(item)["apiKey"] != theirs.key:
                raise invalid("Unable to complete application test, cannot connect to %s" % theirs.title, "BaseUrl")
        elif name == "downloadclient":
            client_test(item)
        elif name == "indexerproxy" and outside.get("flaresolverr"):
            raise invalid("Unable to connect to proxy: %s" % outside["flaresolverr"], "Host")

    def saved(self, name, item, new):
        if name == "indexer":
            if item["enable"] and item["implementation"] == "Newznab" and outside.get(item["name"], {}).get("says") == "away":
                # It asks a Newznab site what it carries, whatever it is told
                # (IndexerFactory.cs), and the save is undone.
                item["enable"] = False
                self.ask(item["name"])
            self.hand_on(self.held["applications"], [item])
        elif name == "applications":
            self.hand_on([item], self.held["indexer"])

    def drop(self, name, number):
        super().drop(name, number)
        if name == "indexer":
            for a in arrs:
                a.held["indexer"] = [x for x in a.held["indexer"] if address(x) != number]

    def hand_on(self, applications, indexers):
        """Once it has answered, and for two changes at once, two at a time."""
        for a in applications:
            threading.Thread(target=self.hand, args=(copy.deepcopy(a), copy.deepcopy(indexers)), daemon=True).start()

    def hand(self, application, indexers):
        to = next(a for a in arrs if a.kind == application["implementation"])
        for i in indexers:
            # Every copy for an *arr is filled in from the same fields
            # (BuildRadarrIndexer and its like).
            shared = self.shared.setdefault(to.title, fields(to.schema("indexer")[0]))
            shared.update(baseUrl="http://prowlarr:9696/%d/" % i["id"], apiKey=self.key, categories=[to.mine],
                          minimumSeeders=fields(i)["torrentBaseSettings.appMinimumSeeders"] or 1)
            time.sleep(0.1)
            with lock:
                if to.title in down:
                    return
                item = template("Newznab" if i["protocol"] == "usenet" else "Torznab", dict(shared), priority=i["priority"],
                                **{s: i["enable"] for s in SWITCHES})
                item["name"] = "%s (Prowlarr)" % i["name"]
                have = next((x for x in to.held["indexer"] if x["name"] == item["name"]), None)
                try:
                    if have:
                        to.put("indexer", dict(item, id=have["id"]), forced=True)
                    else:
                        to.add("indexer", item)
                except Refuse:
                    pass    # it is offered again only as the indexer changes

    def special(self, name, rest, body):
        if name == "command":
            if rest:
                return self.command
            if outside.get("definitions"):
                self.log.append({"time": stamp(), "level": "error",
                                 "message": "Definition update failed: %s" % outside["definitions"]})
            else:
                self.fetched = True
            self.command = {"id": 1, "name": body["name"], "status": "completed", "queued": stamp()}
            return self.command
        if name == "log":
            return {"records": self.log[::-1]}
        if name == "indexerstatus":
            return [{"indexerId": i["id"], "mostRecentFailure": self.failed[i["name"]], "disabledTill": stamp(3600)}
                    for i in self.held["indexer"] if i["name"] in self.failed]
        raise Refuse(404, {"message": "NotFound"})

    def other(self, path):
        """The feed of an indexer, as an *arr reads it: 429 while Prowlarr holds its site back."""
        if self.resting(self.named(path.split("/")[1])):
            raise Refuse(429, {"error": "Indexer is disabled due to recent failures."})
        return {}


def address(item):
    return int(re.search(r"/(\d+)/$", fields(item)["baseUrl"]).group(1))


class QBittorrent:
    title = "qBittorrent"

    def __init__(self):
        self.prefs, self.categories, self.slow = {}, {}, 0

    def answer(self, method, path, query, raw, headers):
        if headers.get("Authorization") != "Bearer " + QBT_KEY:
            raise Refuse(403)
        form = dict(urllib.parse.parse_qsl(raw.decode()))
        what = path.rsplit("/", 1)[1]
        if what == "preferences":
            return self.prefs
        if what == "setPreferences":
            self.prefs.update(json.loads(form["json"]))
        elif what == "categories":
            return self.categories
        elif what in ("createCategory", "editCategory"):
            self.categories[form["category"]] = {"savePath": form["savePath"]}
        elif what == "speedLimitsMode":
            return self.slow
        elif what == "setSpeedLimitsMode":
            self.slow = int(form["mode"])
        return None


# What SABnzbd's test of a news server says of one that fails, at 5.2.0.
NEWS = {
    "silent": "Timed out",
    "full": "502 too many connections",
    "gone": "Could not determine connection result ([Errno 111] [Errno 111] Connection refused)",
    "refused": "481 Authentication rejected",
    "untrusted": "Could not determine connection result (Server news.example uses an untrusted certificate [Certificate could"
                 " not be validated. This could be a server issue or due to a locally injected certificate])"}


class Sabnzbd:
    title = "SABnzbd"

    def __init__(self):
        self.misc, self.lists = {"username": ""}, {"categories": {}, "servers": {}}

    def answer(self, method, path, query, raw, headers):
        form = dict(urllib.parse.parse_qsl(raw.decode(), keep_blank_values=True))
        section, mode = form.get("section"), form["mode"]
        if form["apikey"] != KEYS["SABNZBD"]:
            raise Refuse(403)
        if mode == "set_config" and section == "misc":
            self.misc[form["keyword"]] = form["value"]
        elif mode == "set_config":
            self.lists[section].setdefault(form["keyword"], {"name": form["keyword"]}).update(
                {k: v for k, v in form.items() if k not in ("mode", "output", "apikey", "section", "keyword")})
        elif mode == "get_config":
            return {"config": {section: self.misc if section == "misc" else list(self.lists[section].values())}}
        elif mode == "config":
            said = NEWS.get(outside.get("news"))
            return {"value": {"result": not said, "message": said or "Connection Successful!"}}
        return {"status": True}


class Profilarr:
    title = "Profilarr"

    def __init__(self):
        self.claimed, self.branch, self.arrs = False, "", []

    def answer(self, method, path, query, raw, headers):
        body, what = json.loads(raw) if raw else None, path[len("/api"):]
        if what == "/auth/setup":
            if self.claimed:
                raise Refuse(400, {"error": "Auth already configured"})
            self.claimed = method == "POST"
        elif what == "/git/status":
            return {"data": {"branch": self.branch}}
        elif what == "/git/clone":
            if outside.get("github"):
                raise Refuse(400, {"error": "Failed to clone repository: Cmd('git') failed due to: exit code(128)\n"
                                            "  stderr: 'fatal: unable to access '%s/': %s'" % (body["gitRepo"], outside["github"])})
            self.branch = "v2"
        elif what == "/git/checkout":
            self.branch = body["branch"]
        elif what == "/arr/config" and method == "GET":
            return {"data": self.arrs}
        elif what == "/arr/config":
            self.arrs.append(dict(body, id=len(self.arrs) + 1))
        elif what.endswith("/sync"):
            made = self.arrs[int(what.split("/")[3]) - 1]
            held = next(a for a in arrs if a.title == made["name"]).plain
            held["qualityprofile"] = held["qualityprofile"] + [{"id": 10 + i, "name": name} for i, name in enumerate(
                made["data_to_sync"]["profiles"])]
        return {"success": True}


class Seerr:
    title = "Seerr"

    def __init__(self):
        self.main, self.servers, self.read = {"mediaServerType": 2, "localLogin": True, "mediaServerLogin": True}, {
            "radarr": [], "sonarr": []}, {}

    def answer(self, method, path, query, raw, headers):
        body, parts = json.loads(raw) if raw else None, path.split("/")[4:]
        if parts == ["public"]:
            return {"initialized": True}
        if headers.get("X-Api-Key") != KEYS["SEERR"]:
            raise Refuse(403)
        if parts == ["main"]:
            self.main.update(body or {})
            return self.main
        if parts[1:] == ["test"]:
            # What it read there last, which it then reads again
            # (externalapi.ts at v3.5.2).
            theirs = next(a for a in arrs if a.title.lower() == parts[0])
            now = {"profiles": theirs.plain["qualityprofile"], "rootFolders": copy.deepcopy(theirs.held["rootfolder"])}
            before, self.read[parts[0]] = self.read.get(parts[0], now), now
            return before
        held = self.servers[parts[0]]
        if method == "POST":
            held.append(dict(body, id=len(held)))
        elif method == "PUT":
            held[int(parts[1])] = dict(body, id=int(parts[1]))
        return held


class Bazarr:
    title = "Bazarr"

    def __init__(self):
        self.settings, self.profiles, self.languages = {"auth": {}, "general": {"enabled_providers": []}}, [], []

    def answer(self, method, path, query, raw, headers):
        if headers.get("X-API-KEY") != KEYS["BAZARR"]:
            raise Refuse(401)
        if path.endswith("/profiles"):
            return self.profiles
        if path.endswith("/languages"):
            return [{"code2": c, "enabled": c in self.languages} for c in ("en", "fr")]
        for name, values in urllib.parse.parse_qs(raw.decode(), keep_blank_values=True).items():
            if name == "languages-enabled":
                self.languages = values
            elif name == "languages-profiles":
                self.profiles = json.loads(values[0])
            else:
                section, key = name.split("-", 2)[1:]
                value = {"true": True, "false": False}.get(values[0], values[0])
                self.settings.setdefault(section, {})[key] = (
                    values if key == "enabled_providers" else int(value) if key == "port" else value)
        return self.settings


class Qui:
    title = "qui"

    def __init__(self):
        self.instances, self.orphans = [], {}

    def answer(self, method, path, query, raw, headers):
        body, what = json.loads(raw) if raw else None, path[len("/api"):]
        if what == "/auth/login":
            return {}
        if what.endswith("/test"):
            return {"connected": True}
        if what.endswith("/settings"):
            self.orphans.update(body or {})
            return self.orphans
        if method == "POST":
            self.instances.append({"id": 1, "name": body["name"], "host": body["host"], "hasApiKey": bool(body["apiKey"]),
                                   "username": body["username"], "isActive": True,
                                   "hasLocalFilesystemAccess": body["hasLocalFilesystemAccess"]})
            return self.instances[-1]
        return self.instances


class Slskd:
    title = "slskd"

    def answer(self, method, path, query, raw, headers):
        what, state = path.rpartition("/")[2], outside.get("soulseek", "ok")
        server = {"state": "Connected, LoggedIn" if state == "ok" else "Disconnected", "isLoggedIn": state == "ok"}
        answers = {"session": {"token": "a-session"}, "server": server, "options": {
            "shares": {"directories": []}, "remoteConfiguration": False, "remoteFileManagement": False,
            "soulseek": {"username": "someone"}}, "application": {"server": server, "connectionWatchdog": {
                "isEnabled": state == "silent", "isAttemptingConnection": False}}}
        if what not in answers:
            raise Refuse(404)
        return answers[what]


arrs = [Arr("Sonarr", "v3", "Sonarr", 5000), Arr("Radarr", "v3", "Radarr", 2000), Arr("Lidarr", "v1", "Lidarr", 3000),
        Arr("Bookshelf", "v1", "Readarr", 7000)]
prowlarr, qbittorrent, sabnzbd, profilarr, seerr = Prowlarr(), QBittorrent(), Sabnzbd(), Profilarr(), Seerr()
APPS = {8989: arrs[0], 7878: arrs[1], 8686: arrs[2], 8787: arrs[3], 9696: prowlarr, 8080: qbittorrent, 8085: sabnzbd,
        6868: profilarr, 5055: seerr, 6767: Bazarr(), 7476: Qui(), 5030: Slskd()}


class Handler(http.server.BaseHTTPRequestHandler):
    def serve(self):
        app = APPS[self.server.server_address[1]]
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        path, _, query = self.path.partition("?")
        with lock:
            calls.append((app.title, self.command, path))
            if app.title in down:
                self.close_connection = True
                return
            try:
                code, body = 200, app.answer(self.command, path, query, raw, self.headers)
            except Refuse as refused:
                code, body = refused.code, refused.body
            out = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(out)))
        self.end_headers()
        self.wfile.write(out)

    do_GET = do_POST = do_PUT = do_DELETE = serve

    def log_message(self, *args):
        pass


for port in APPS:
    server = http.server.ThreadingHTTPServer((HOST, port), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()

# ----------------------------------------------------------- the tree it runs
work = tempfile.TemporaryDirectory()
TREE = pathlib.Path(work.name) / "tree"
for part in ("media/scripts", "media/config", "media/stacks", "tools"):
    shutil.copytree(REPO / part, TREE / part, symlinks=True)
DECLARATION = TREE / "media/config/static/downloads/downloads.yaml"
SHIPPED = DECLARATION.read_text(encoding="utf-8")
NAMES = [spec["name"] for spec in yaml.safe_load(SHIPPED)["indexers"].values()]


def dotenv(**given):
    """The fixture's .env with the run's address and keys, and what is given over them."""
    values = dict({"VM_MEDIA_HOST": HOST, "QBITTORRENT_API_KEY": QBT_KEY, "NEWS_API_KEY": KEYS["NEWS"], "COMPOSE_PROFILES":
                   "flaresolverr,subtitles,requests,music,books,profilarr,qui,usenet,soulseek"}, **given)
    values.update({"%s_API_KEY" % name: key for name, key in KEYS.items()})
    lines = [line for line in (REPO / "tests/fixtures/media.env").read_text(encoding="utf-8").splitlines()
             if line.partition("=")[0] not in values]
    (TREE / "media/.env").write_text("\n".join(lines + ["%s=%s" % x for x in values.items()]) + "\n", encoding="utf-8")


def declare(change=None):
    held = yaml.safe_load(SHIPPED)
    if change:
        change(held)
    DECLARATION.write_text(yaml.safe_dump(held, sort_keys=False) if change else SHIPPED, encoding="utf-8")


ENV = {"PATH": os.environ["PATH"], "HOME": work.name, "LANG": "C.UTF-8"}
WAITS, SILENT = "Not in place, for want of an answer from outside this VM", "In place, while something outside does not answer"
FAULTS = "Not in place, through a fault on this VM"
failures, last = [], {}


def run(*args):
    """downloads.sh, and what it said: its status, its lines by their kind, and those named again at its end."""
    calls.clear()
    asked.clear()
    done = subprocess.run(["bash", str(TREE / "media/scripts/downloads.sh"), *args], env=ENV, text=True, timeout=600,
                          stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    time.sleep(0.5)     # for what Prowlarr is still handing on
    last.clear()
    last.update(status=done.returncode, text=done.stdout, end={})
    for kind in ("OK", "SET", "FAIL", "note"):
        last[kind] = [line[6:] for line in done.stdout.splitlines() if line.startswith("%-6s" % kind)]
    for part in done.stdout.split("\n\n")[1:]:
        heading, *lines = part.splitlines()
        last["end"][heading.partition(".")[0].partition(". ")[0]] = [line.strip() for line in lines]


def section(name):
    print("\n== " + name, flush=True)


def check(what, ok):
    print(("ok    " if ok else "FAIL  ") + what, flush=True)
    if not ok:
        failures.append(what)
        print("\n".join("      | " + line for line in (["exit status %s" % last.get("status")] + [
            x for x in last.get("text", "").splitlines() if not x.startswith("OK ")])[-40:]), flush=True)


def said(kind, *words):
    return any(all(w in line for w in words) for line in last[kind])


def named(heading, *words):
    """Whether the end of the run names these under this heading."""
    return all(any(w in line for line in last["end"].get(heading, [])) for w in words)


def held(label):
    """An indexer as Prowlarr holds it, switched on or not, or None."""
    return next((i["enable"] for i in prowlarr.held["indexer"] if i["name"] == label), None)


def copies(label, to=None):
    """The *arrs that hold their own copy of an indexer as they should, switched on."""
    number = next((i["id"] for i in prowlarr.held["indexer"] if i["name"] == label), None)
    return {a.title for a in arrs for x in a.held["indexer"] if x["name"] == "%s (Prowlarr)" % label and address(x) == number
            and fields(x)["categories"] == [a.mine] and all(x[s] for s in SWITCHES)}


ALL = {a.title for a in arrs}
FETCHED = ("Nyaa", "The Pirate Bay", "LimeTorrents")
everywhere = lambda labels: all(held(x) is True and copies(x) == ALL for x in labels)
fetches = lambda: [x for x in calls if x[0] == "Prowlarr" and x[2].endswith("/indexer/schema")]


def sites(says, *labels):
    for label in labels or NAMES:
        outside.setdefault(label, {})["says"] = says


# ------------------------------------------------------------------ the cases
# Each *arr finds nothing of its own in some sites' latest releases, as the
# real sites have it, and refuses those on its own test.
for label, empty in (("Nyaa", ("Lidarr", "Bookshelf")), ("The Pirate Bay", ("Lidarr", "Bookshelf")),
                     ("LimeTorrents", ("Radarr", "Lidarr", "Bookshelf"))):
    outside[label] = {"empty": empty}
dotenv()

section("the declaration")
run("--expected")
check("the shipped declaration passes", last["status"] == 0 and "5 indexers" in last["text"])
declare(lambda d: d.update(excluded_files=[]))
run("--expected")
check("a list of excluded files with nothing in it is refused, and no app is asked",
      last["status"] == 1 and said("FAIL", "excluded_files", "at least one") and not calls)
declare()

section("a first converge with nothing outside there")
# But for Soulseek's server, which a converge waits a minute for. It has cases
# of its own below.
sites("silent")
outside.update(definitions="Resource temporarily unavailable (indexers.prowlarr.com:443)", github="Could not resolve host: github.com",
               flaresolverr="HTTP request failed: [500:InternalServerError] [POST] at [http://localhost:8191/v1]", soulseek="ok")
run()
check("it exits 3, with nothing named as a fault on this VM", last["status"] == 3 and FAULTS not in last["end"])
check("the three definitions Prowlarr never fetched are named, with why", all(
    said("FAIL", "no definition", label, "Resource temporarily unavailable") for label in FETCHED) and named(WAITS, *FETCHED))
check("the indexers it can hold are in place in Prowlarr and in every *arr, switched on",
      everywhere(("Knaben", "Internet Archive")))
check("each is named as asked again by itself", named(SILENT, "Knaben gave Prowlarr nothing", "Internet Archive gave"))
check("FlareSolverr's proxy is held, past the page it could not load", named(SILENT, "FlareSolverr could not load") and
      [p["tags"] for p in prowlarr.held["indexerproxy"]] == [[1]])
check("Profilarr has no database yet, and Seerr waits for its profile", named(WAITS, "Profilarr has no profile database",
      "Seerr sends Radarr no request", "Seerr sends Sonarr no request"))
check("everything else is in place: clients, categories, subtitles and qui", all(
    len(a.held["downloadclient"]) == 2 and len(a.held["rootfolder"]) == 1 for a in arrs) and len(qbittorrent.categories) == 6
    and said("SET", "Bazarr searches") and said("SET", "qui's instance") and said("OK", "slskd is signed in"))
run("--check")
check("--check exits 1, naming what is missing and make downloads", last["status"] == 1 and all(
    said("FAIL", label, "is missing: make downloads") for label in FETCHED) and said("FAIL", "Profilarr holds no profile"))

section("the outside answers")
sites(None)
for name in ("definitions", "github", "flaresolverr"):
    outside.pop(name)
run()
check("it exits 0 and names nothing at its end", last["status"] == 0 and not last["end"])
check("every *arr holds every indexer, those whose latest releases its own test refuses among them", everywhere(NAMES))
check("Seerr is given the profile Profilarr synced in the same run, though Seerr still told of the profiles before",
      [[x["activeProfileName"] for x in held] for held in seerr.servers.values()] == [["1080p Balanced"]] * 2)
run()
check("a second converge changes nothing", last["status"] == 0 and not last["SET"] and not last["FAIL"])
check("it fetches the definitions again and not their list", ("Prowlarr", "POST", "/api/v1/command") in calls and not fetches())
run("--check")
check("--check exits 0, asks no site and reads neither the definitions nor their list", last["status"] == 0 and not asked
      and not fetches() and not last["FAIL"] and {m for _, m, p in calls if not re.search(
          r"/test$|/session$|/login$|/authenticate$|^/api$", p)} == {"GET"})

section("sites that stop answering")
sites("blocked", "Nyaa")
sites("away", "LimeTorrents")
for label in ("Nyaa", "LimeTorrents"):
    prowlarr.failed[label] = stamp(-60)
run("--check")
check("--check exits 0 and notes each, with when Prowlarr asks it again", last["status"] == 0 and all(
    said("note", label, "gave Prowlarr nothing at", "asks it again by itself from") for label in ("Nyaa", "LimeTorrents")))
run()
check("a converge exits 0, asks those two alone and names them last", last["status"] == 0 and asked == ["Nyaa", "LimeTorrents"]
      and named(SILENT, "Nyaa gave Prowlarr nothing", "blocked by CloudFlare", "LimeTorrents gave Prowlarr nothing", "[503:"))
check("a key in the address of a failed request is not printed", KEYS["NEWS"] not in last["text"])
arrs[1].held["indexer"] = [x for x in arrs[1].held["indexer"] if x["name"] != "LimeTorrents (Prowlarr)"]
run("--check")
check("a copy an *arr has lost is a fault, whatever its site answers", last["status"] == 1 and
      said("FAIL", "Radarr's LimeTorrents (Prowlarr) is missing: make downloads") and len(last["FAIL"]) == 1)
run()
check("a converge puts it back past the *arr's own test", last["status"] == 0 and everywhere(NAMES) and
      said("SET", "Radarr holds LimeTorrents (Prowlarr), past its own test"))
sites(None)
run()
check("a site that answers again is said to, and named no more", last["status"] == 0 and not last["end"] and
      said("OK", "Nyaa answers Prowlarr again"))
for x in arrs[2].held["indexer"]:
    if x["name"] == "Nyaa (Prowlarr)":
        x["fields"] = [dict(f, value=[8000]) if f["name"] == "categories" else f for f in x["fields"]]
run("--check")
check("a copy that is not as Prowlarr has it is a fault", last["status"] == 1 and
      said("FAIL", "Lidarr's Nyaa (Prowlarr) differs from Prowlarr's in categories: make downloads"))
run()
check("a converge puts it right", last["status"] == 0 and everywhere(NAMES))

section("every site failing from the start")
for x in list(prowlarr.held["indexer"]):
    prowlarr.drop("indexer", x["id"])
sites("silent")
run()
check("it exits 0 with every indexer in place everywhere", last["status"] == 0 and everywhere(NAMES))
check("it names each and points at the tunnel", named(SILENT, *("%s gave Prowlarr nothing" % x for x in NAMES)) and
      named(SILENT, "None of the 5 sites answered, so look at the tunnel first"))
run("--check")
check("--check exits 0 and notes all five", last["status"] == 0 and len([x for x in last["note"] if "gave Prowlarr" in x]) == 5)
sites(None)
prowlarr.failed.clear()

section("Prowlarr's definitions")
outside["definitions"] = "HTTP request failed: [503:ServiceUnavailable] [GET] at [https://indexers.prowlarr.com/master/11/package.zip]"
run()
check("a failed update with every definition held is named, and nothing waits for it", last["status"] == 0 and
      named(SILENT, "Prowlarr could not fetch its definitions: HTTP request failed: [503:ServiceUnavailable]"))
outside.pop("definitions")
declare(lambda d: d["indexers"]["nyaa"].update(definition="renamed"))
run()
check("one the site does not have is a fault of the declaration", last["status"] == 1 and
      said("FAIL", "no definition renamed for Nyaa, among those it fetched just now"))

declare(lambda d: d["indexers"]["nyaa"]["settings"].update({"filter-id": 9}))
run()
check("a choice the definition has not got is a fault, with those it has, and is not saved", last["status"] == 1 and
      said("FAIL", "Nyaa: filter-id is 9", "0 (No filter), 1 (No remakes), 2 (Trusted only)") and
      not any(fields(i).get("filter-id") == 9 for i in prowlarr.held["indexer"]))
declare()
run()
outside["unreadable"] = "internetarchive-quality"
for args in ((), ("--check",)):
    run(*args)
    check("a definition Prowlarr cannot read is a fault, %s" % (" ".join(args) or "in a converge"), last["status"] == 1 and
          said("FAIL", "cannot read the definition internetarchive-quality of Internet Archive"))
outside.pop("unreadable")
run()
check("... and all is in place once it can", last["status"] == 0 and everywhere(NAMES))

section("an indexer with an account")
def newznab(d):
    d["indexers"]["news"] = {"definition": "Newznab", "name": "News Index", "usenet": True, "settings": {
        "baseUrl": "https://site.example", "apiKey": "${NEWS_API_KEY}"}}
declare(newznab)
sites("away", "News Index")
run()
check("a Newznab site that is away leaves its indexer switched off, and the run exits 3", last["status"] == 3 and
      held("News Index") is False and named(WAITS, "News Index stays switched off", "[503:"))
check("its key is not printed", KEYS["NEWS"] not in last["text"])
sites("refused", "News Index")
run()
check("an account its site refuses is a fault", last["status"] == 1 and named(FAULTS, "News Index: ") and
      said("FAIL", "Incorrect user credentials"))
for how in ("denied", "expired", "barred", "login"):
    sites(how, "News Index")
    run()
    check("so is one it refuses otherwise, %s, and its key is not printed" % how, last["status"] == 1 and
          named(FAULTS, "News Index: ") and KEYS["NEWS"] not in last["text"])
sites(None, "News Index")
run()
check("once its site takes the account it is in every *arr", last["status"] == 0 and copies("News Index") == ALL)
sites("expired", "News Index")
run()
check("an account refused once it is in place is a fault", last["status"] == 1 and named(FAULTS, "News Index: "))
sites(None, "News Index")
sites("barred", "Nyaa")
prowlarr.failed["Nyaa"] = stamp(-60)
run()
check("a site with no account that answers 403 is noted alone", last["status"] == 0 and
      named(SILENT, "Nyaa gave Prowlarr nothing", "Forbidden"))
sites(None)
def switched_off(d):
    newznab(d)
    d["indexers"]["news"]["enable"] = False
declare(switched_off)
run()
prowlarr.failed["News Index"] = stamp(-60)
for args in ((), ("--check",)):
    run(*args)
    check("one the file switches off is not asked, and nothing is said of its site, %s" % (
        " ".join(args) or "in a converge"), last["status"] == 0 and not asked and [
            x for x in last["text"].splitlines() if "News Index" in x] == ["OK    Prowlarr holds News Index switched off"])
prowlarr.failed.pop("News Index")
declare()
run()
check("one the file no longer names is removed, with its copies", last["status"] == 0 and held("News Index") is None and
      not any(x["name"].startswith("News Index") for a in arrs for x in a.held["indexer"]))

section("FlareSolverr, the news server and Soulseek")
prowlarr.held["indexerproxy"].clear()
outside["flaresolverr"] = "Connection refused (localhost:8191)"
run()
check("a FlareSolverr that is not there is a fault", last["status"] == 1 and named(FAULTS, "Prowlarr's FlareSolverr proxy: "))
outside.pop("flaresolverr")
dotenv(SABNZBD_SERVER_HOST="news.example", SABNZBD_SERVER_USERNAME="someone", SABNZBD_SERVER_PASSWORD="a-password")
outside["news"] = "refused"
run()
check("a news server that refuses the account is a fault", last["status"] == 1 and
      named(FAULTS, "SABnzbd's news server provider fails its test: 481 Authentication rejected"))
for how, words in (("silent", "Timed out"), ("full", "502 too many connections"), ("gone", "Connection refused")):
    outside["news"] = how
    run("--check")
    check("one that is %s is a note, and SABnzbd asks it again" % how, last["status"] == 0 and
          said("note", "does not serve it", words))
outside["news"] = "untrusted"
run("--check")
check("one whose certificate is not trusted is a fault, with no advice to check it less", last["status"] == 1 and
      said("FAIL", "uses an untrusted certificate: certificate could not be validated") and "injected" not in last["text"])
outside.pop("news")
outside["soulseek"] = "silent"
run("--check")
check("a Soulseek server that does not answer is a note", last["status"] == 0 and said("note", "slskd is not signed in"))
outside["soulseek"] = "refused"
run("--check")
check("an account it refuses is a fault", last["status"] == 1 and said("FAIL", "slskd is not signed in", "has stopped asking"))
outside.pop("soulseek")

section("an app that does not answer")
down.add("Lidarr")
run()
check("it is a fault, and every other *arr's part goes on", last["status"] == 1 and named(FAULTS, "Lidarr did not answer") and
      all(said("OK", "%s searches every indexer Prowlarr has for it" % a.title) for a in arrs if a.title != "Lidarr"))
down.clear()
run()
check("once it answers there is nothing left to name", last["status"] == 0 and not last["end"])
arrs[2].held["indexer"].pop()
answer, looks = arrs[2].answer, []


def at_times(method, path, *rest):
    """Lidarr, which gives its indexers each time a run asks but the second."""
    if path.endswith("/indexer"):
        looks.append(path)
        if len(looks) == 2:
            raise Refuse(503)
    return answer(method, path, *rest)


arrs[2].answer = at_times
run()
arrs[2].answer = answer
check("one that answers part of the time has what it lacks named", last["status"] == 1 and
      said("FAIL", "Lidarr's", "is missing: make downloads"))

print("\n%s" % ("%d failed" % len(failures) if failures else "all passed"))
sys.exit(1 if failures else 0)
PY
