#!/usr/bin/env bash
# qBittorrent's seeding, as QBITTORRENT_SEED_RATIO declares: one share ratio
# limit, then Stop. The default, 0, stops each torrent the moment it
# completes, so nothing is seeded. The *arrs then import the download by
# moving it, and remove the torrent (docs/03-services.md, seeding). With
# seeding false in config/static/downloads/downloads.yaml, the household's
# rule, its queue holds no completed torrent as well: libtorrent pauses each
# the moment it completes, before qBittorrent's next status update brings
# the share limit, and keeps paused one whose own limits would seed it.
#
#   ./scripts/qbittorrent-seeding.sh           converge through qBittorrent's API
#   ./scripts/qbittorrent-seeding.sh --check   compare, change nothing
#
# Both seeding-time limits stay off. Sonarr and Radarr give a torrent its
# indexer's Seed Ratio and Seed Time from Prowlarr and leave what an indexer
# does not set to these globals, the inactive limit always, so a global time
# limit would cut a private tracker's seeding short however its indexer is
# set. Stop, never Remove: a torrent removed as it completes is gone before an
# *arr can import it. And the limits match as any, qBittorrent's default: a
# torrent stops at the first it reaches. Matched as all, which qBittorrent
# 5.3.0 offers, a torrent seeds on until it has reached every limit it has,
# so a Seed Time alone would seed it past the ratio's 0.
#
# Then what the limit cannot see. A force-started torrent, which neither a
# share limit nor the queue stops, fails while it seeds. With the limit at 0,
# so does a torrent not marked private that seeds on, by share limits of its
# own or its category's, so does a public indexer in Prowlarr with a Seed
# Ratio, which the *arrs hand each of its torrents as one, and so does a
# private indexer without one, whose every download would be a hit-and-run.
# So does an autobrr action, with the autobrr profile on, that would stop a
# private tracker's torrent short of what Prowlarr gives the same tracker,
# its Seed Ratio or its Seed Time, or with none there, as it completes. With
# seeding false, a private tracker fails wherever it is found, since it
# requires seeding: a torrent of its seeding on, its indexer enabled in
# Prowlarr or an autobrr action taking its releases. So does a torrent of any
# tracker that would seed on, any indexer's Seed Ratio and an autobrr
# action's Ratio limit.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=converge
case "${1:-}" in
  --check) mode=check ;;
  '') ;;
  *) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac
load_env "${ROOT}/.env"

# Absent means the default, 0. Present and empty means no limit.
ratio="${QBITTORRENT_SEED_RATIO-0}"
if [[ -n "${ratio}" && ! "${ratio}" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
  echo "QBITTORRENT_SEED_RATIO must be a share ratio such as 0 or 1.5, or empty for no limit" >&2
  exit 2
fi
if [[ "$(pm_ctl is-active media-qbittorrent.service 2>/dev/null)" != active ]]; then
  echo "FAIL  media-qbittorrent is not running: sudo ../tools/stack.sh . up qbittorrent" >&2
  exit 1
fi
autobrr=""
profile_on autobrr && autobrr="http://${VM_MEDIA_HOST}:7474/api"

api_out="$(QBT="http://${VM_MEDIA_HOST}:8080/api/v2" QBT_KEY="${QBITTORRENT_API_KEY}" \
  PROWLARR="http://${VM_MEDIA_HOST}:9696/api/v1" PROWLARR_KEY="${PROWLARR_API_KEY}" \
  AUTOBRR="${autobrr}" AUTOBRR_KEY="${AUTOBRR_API_KEY:-}" \
  DECL="${ROOT}/config/static/downloads/downloads.yaml" MODE="${mode}" RATIO="${ratio}" python3 - <<'PY'
import functools, json, os, re, urllib.error, urllib.parse, urllib.request
import yaml

env = os.environ
ratio = float(env["RATIO"]) if env["RATIO"] else None
# The household's rule, seeding false, which downloads.sh --expected holds
# to a ratio of 0.
no_seeding = (yaml.safe_load(open(env["DECL"], encoding="utf-8")) or {}).get("seeding", True) is False
RULE = "seeding is false in config/static/downloads/downloads.yaml"
if no_seeding and ratio != 0:
    print("FAIL  %s, and QBITTORRENT_SEED_RATIO is %s, at which qBittorrent seeds each torrent on: make it 0"
          % (RULE, env["RATIO"] or "empty"))
    raise SystemExit

def call(url, headers, form=None):
    request = urllib.request.Request(url, headers=headers,
                                     data=None if form is None else urllib.parse.urlencode(form).encode())
    with urllib.request.urlopen(request, timeout=20) as response:
        raw = response.read()
    return json.loads(raw) if raw.strip() else None

qbt = lambda path, form=None: call(env["QBT"] + path, {"Authorization": "Bearer " + env["QBT_KEY"]}, form)

def names(found):
    found = [" ".join(str(n).split()) for n in found]
    return ", ".join(found[:3]) + (" and %d more" % (len(found) - 3) if len(found) > 3 else "")

# What .env declares, in qBittorrent's own names. 0 is Stop. With nothing to
# seed, the queue too, holding no seed: libtorrent pauses an auto-managed
# torrent the moment it completes, and keeps it paused, its share limits
# whatever they are (libtorrent 2.1.3, torrent.cpp, finished,
# session_impl.cpp, auto_manage_torrents). Slow torrents count, or one
# seeding to no one would start again.
want = {"max_ratio_enabled": ratio is not None, "max_seeding_time_enabled": False,
        "max_inactive_seeding_time_enabled": False, "max_ratio_act": 0, "share_limits_mode": "MatchAny"}
if no_seeding:
    want.update(queueing_enabled=True, max_active_uploads=0, dont_count_slow_torrents=False)
off_ratio = lambda value: ratio is not None and abs(float(value) - ratio) > 1e-9
# A queue the rule left holding no seed would hold back what may seed now.
held = lambda have: not no_seeding and have.get("queueing_enabled") is True and have.get("max_active_uploads") == 0
differs = lambda have: sorted([k for k, v in want.items() if have.get(k) != v] +
                              (["max_ratio"] if off_ratio(have.get("max_ratio", -1)) else []) +
                              (["max_active_uploads"] if held(have) else []))
policy = ("seeds nothing: its queue holds no completed torrent, and its share limit stops each as it completes"
          if no_seeding else "stops each torrent the moment it completes" if ratio == 0
          else "stops each torrent at share ratio %g" % ratio if ratio is not None
          else "seeds every torrent without limit")

def share_limits():
    have = qbt("/app/preferences")
    wrong = differs(have)
    if not wrong:
        print("OK    qBittorrent %s" % policy)
    elif env["MODE"] == "check":
        print("FAIL  qBittorrent's share limits or queue differ from .env and downloads.yaml in: %s. Make seeding"
              % ", ".join(wrong))
        return
    else:
        # 3 is qBittorrent's default (sessionimpl.cpp).
        fix = dict(want, **({} if ratio is None else {"max_ratio": ratio}),
                   **({"max_active_uploads": 3} if held(have) else {}))
        qbt("/app/setPreferences", {"json": json.dumps(fix)})
        kept = differs(qbt("/app/preferences"))
        if kept:
            print("FAIL  qBittorrent did not keep: %s" % ", ".join(kept))
            return
        print("SET   qBittorrent's %s: it now %s" % (", ".join(wrong), policy))
    if ratio is None:
        return
    # A torrent that has just completed is stopped at qBittorrent's next
    # status update, within one and a half seconds (sessionimpl.cpp,
    # processPendingFinishedTorrents), and with nothing to seed, the queue
    # has paused it first.
    seeding = [t for t in qbt("/torrents/info") if t.get("state") in ("uploading", "stalledUP", "queuedUP", "forcedUP")]
    forced = [t.get("name") for t in seeding if t.get("force_start")]
    # A torrent seeds on by share limits of its own or its category's: a ratio
    # limit other than .env's, an action of Enable super seeding, which keeps
    # it seeding once a limit is reached, or a time limit where the limits
    # match as all, by the torrent's own mode or else its category's, its
    # parents' and the global one (sessionimpl.cpp, processTorrentShareLimits
    # and categoryShareLimits, torrentimpl.cpp, effectiveShareLimits).
    # Matched as any, a ratio limit of 0 stops the torrent first.
    categories = qbt("/torrents/categories") or {}

    def matched(t):
        mode, category = t.get("share_limits_mode", "Default"), t.get("category") or ""
        while mode == "Default" and category:
            mode = categories.get(category, {}).get("share_limits_mode", "Default")
            category = category.rpartition("/")[0]
        return want["share_limits_mode"] if mode == "Default" else mode

    timed = lambda t: t.get("max_seeding_time", -1) >= 0 or t.get("max_inactive_seeding_time", -1) >= 0
    own = [t for t in seeding if not t.get("force_start") and (
           off_ratio(t.get("max_ratio", -1)) or t.get("super_seeding")
           or timed(t) and (ratio > 0 or matched(t) == "MatchAll"))]
    # With the ratio at 0, only a private tracker's torrent may seed on, and
    # only to that tracker's peers. A public one's swarm is anyone's to join.
    # qBittorrent reads the private flag from the torrent's metadata, which
    # every seeding torrent has. With seeding false, none may.
    barred = lambda t: no_seeding or ratio == 0 and t.get("private") is not True
    public = [t.get("name") for t in own if barred(t)]
    rest = [t.get("name") for t in own if not barred(t)]
    if forced:
        print("FAIL  %d force-started torrent(s) seed on, since neither a share limit nor the queue stops one: %s."
              " Stop them, and keep the *arrs' qBittorrent client at Initial State Started"
              % (len(forced), names(forced)))
    if public:
        print("FAIL  %d %storrent(s) %s by share limits of their own or their category's, though %s: %s. Stop them,"
              " then clear where the limits came from: their indexer's Seed Ratio in Prowlarr, their autobrr action's"
              " Ratio limit, or the torrent's or category's share limits in qBittorrent, an action of Enable super"
              " seeding or a time limit matched as all among them%s" % (
                  len(public), "" if no_seeding else "public ", "would seed on" if no_seeding else "seed on",
                  RULE if no_seeding else "QBITTORRENT_SEED_RATIO is 0", names(public),
                  ". A private tracker's has no place here, since it requires seeding" if no_seeding else ""))
    if rest:
        print("note  %d %storrent(s) seed to share limits of their own or their category's, an indexer's Seed Ratio"
              " among them: %s" % (len(rest), "private " if ratio == 0 else "", names(rest)))

setting = lambda i, name: next((f.get("value") for f in i.get("fields", [])
                                if f.get("name") == "torrentBaseSettings." + name), None)
positive = lambda value: isinstance(value, (int, float)) and value > 0
is_private = lambda i: str(i.get("privacy")).lower() == "private"
autobrr = lambda path: call(env["AUTOBRR"] + path, {"X-API-Token": env["AUTOBRR_KEY"]})

# Read at most once, for every check below.
@functools.lru_cache(maxsize=None)
def prowlarr():
    return attempt("Prowlarr", "PROWLARR_API_KEY", lambda: [
        i for i in call(env["PROWLARR"] + "/indexer", {"X-Api-Key": env["PROWLARR_KEY"]})
        if str(i.get("protocol")).lower() == "torrent"])

# With nothing seeded, a private tracker's torrent seeds only to the Seed Ratio
# its indexer hands it through the *arrs. With seeding false, no private
# indexer may be enabled at all.
def private_indexers(indexers):
    private = [i for i in indexers if i.get("enable") and is_private(i)]
    if no_seeding:
        print("FAIL  %d private indexer(s) are enabled in Prowlarr, though %s: a private tracker requires seeding, so"
              " each of their downloads would be a hit-and-run: %s. Disable or delete each: Prowlarr, Indexers"
              % (len(private), RULE, names([i.get("name") for i in private])) if private
              else "OK    Prowlarr enables no private indexer, as nothing seeds")
        return
    bare = [i.get("name") for i in private if not positive(setting(i, "seedRatio"))]
    if bare:
        print("FAIL  %d private indexer(s) in Prowlarr give no Seed Ratio, so each of their torrents would stop as it"
              " completes, a hit-and-run: %s. Set one on each: Prowlarr, Indexers, edit, Seed Ratio"
              % (len(bare), names(bare)))
    elif private:
        print("OK    Prowlarr's %d private indexer(s) each give their torrents a Seed Ratio to seed to" % len(private))

# And no other torrent seeds to one. An *arr hands each torrent its indexer's
# Seed Ratio as a ratio limit of the torrent's own, over the global 0, so any
# but 0 seeds it, a negative one without limit (torrentimpl.cpp,
# setShareLimits). A Seed Time alone seeds nothing, as the ratio stops the
# torrent first, the limits matching as any. A semi-private tracker may ask
# for a ratio, so its indexer's is noted, and any of its torrents not marked
# private fails as it seeds. With seeding false, its Seed Ratio fails as a
# public one's does.
def public_indexers(indexers):
    given = lambda i: isinstance(setting(i, "seedRatio"), (int, float)) and setting(i, "seedRatio") != 0
    privacy = lambda i: str(i.get("privacy")).lower()
    kinds = ("public", "semiprivate") if no_seeding else ("public",)
    public = [i for i in indexers if i.get("enable") and privacy(i) in kinds]
    seeds = ["%s (%g)" % (i.get("name"), setting(i, "seedRatio")) for i in public if given(i)]
    semi = ["%s (%g)" % (i.get("name"), setting(i, "seedRatio")) for i in indexers
            if not no_seeding and i.get("enable") and privacy(i) == "semiprivate" and given(i)]
    kind = "" if no_seeding else "public "
    if seeds:
        print("FAIL  %d %sindexer(s) in Prowlarr give a Seed Ratio, which would seed each of their torrents though %s:"
              " %s. Clear it on each: Prowlarr, Indexers, edit, Seed Ratio"
              % (len(seeds), kind, RULE if no_seeding else "QBITTORRENT_SEED_RATIO is 0", names(seeds)))
    elif public:
        print("OK    Prowlarr's %d %sindexer(s) give no Seed Ratio, so none of their torrents seeds"
              % (len(public), kind))
    if semi:
        print("note  %d semi-private indexer(s) in Prowlarr give a Seed Ratio, so their torrents seed, and any not"
              " marked private fails while it does: %s" % (len(semi), names(semi)))

# autobrr makes its API keys itself, in its database, so there is none in
# .env until the stack step has made one as autobrr's account. Without an
# account it has no filters either.
def autobrr_unkeyed():
    try:
        call(env["AUTOBRR"] + "/auth/onboard", {})
    except urllib.error.HTTPError as exc:
        if exc.code != 503:
            raise
        print("FAIL  autobrr has an account, and AUTOBRR_API_KEY is empty, so its actions cannot be read:"
              " make reload makes the key as AUTOBRR_USER (scripts/autobrr-account.sh)")
        return
    print("note  autobrr has no account yet, so no filters: make reload makes it, then its key")

def autobrr_pushes():
    filters = [autobrr("/filters/%d" % f["id"]) for f in autobrr("/filters") if f.get("enabled")]
    pushes = [(f, a, i) for f in filters for a in f.get("actions") or [] if a.get("enabled")
              for i in f.get("indexers") or [] if i.get("enabled")]
    return (pushes, {d.get("id"): d for d in autobrr("/indexer")},
            {f.get("indexer", {}).get("id"): f.get("url") or "" for f in autobrr("/feeds")})

# autobrr v1.94.0 adds a torrent to qBittorrent with its action's limits, and
# sends a ratio or a seeding time only above 0, the ratio to two places
# (internal/action/run_qbittorrent.go, go-qbittorrent v1.20.0, domain.go). A
# limit sent none, and the inactive one always, comes from the torrent's
# category, then its parents, then the global one (qBittorrent 5.3.1,
# torrentimpl.cpp, effectiveShareLimits), so the 0 autobrr's form calls no
# limit is, under the default 0, a stop at completion. The torrent stops at
# whichever limit it reaches first, matched as any (sessionimpl.cpp,
# processTorrentShareLimits). A category matched as all only holds it longer.
# So every limit is held to what the tracker's
# indexer in Prowlarr gives the *arrs: a ratio no lower than its Seed Ratio,
# and a time no shorter than its Seed Time, or a longer Pack Seed Time, which
# Prowlarr syncs to Sonarr for season packs and Lidarr for discographies, not
# to Radarr (Applications/Sonarr/Sonarr.cs, Lidarr/Lidarr.cs,
# Radarr/Radarr.cs), and to which every action is held here, as nothing tells
# which take packs. With no Seed Time there, no time limit at all. autobrr's
# indexer is matched to Prowlarr's by site, or for a feed read through
# Prowlarr, by Prowlarr's indexer ID. A private tracker Prowlarr lacks must
# seed at all.
def autobrr_limits(pushes, defs, feeds, trackers, categories):
    host = lambda url: urllib.parse.urlsplit(url).hostname or ""
    same = lambda a, b: a and b and (a == b or a.endswith("." + b) or b.endswith("." + a))

    def counterparts(d, feed):
        sites = ([host(u) for u in (d.get("urls") or []) + [d.get("base_url") or ""]]
                 if d.get("implementation") == "irc" else [host(feed)])
        via = re.search(r":9696/(?:.*/)?(\d+)/(?:api|newznab)\b", feed)
        return [t for t in trackers if via and t.get("id") == int(via.group(1)) or any(
                same(s, host(u)) for s in sites for u in (t.get("indexerUrls") or []) + (t.get("legacyUrls") or []))]

    # autobrr fills a template in the category from each release, then trims it
    # (internal/domain/action.go, ParseMacros), and qBittorrent makes a category
    # it lacks with no limits of its own (sessionimpl.cpp, addCategory), so a
    # template is judged by the lowest limit any category, or none, would give.
    def inherited(category, key, default, noun):
        if "{{" in category:
            value, source = min((inherited(c, key, default, noun)
                                 for c in [""] + sorted(c for c in categories if "{{" not in c)),
                                key=lambda found: found[0] if found[0] >= 0 else float("inf"))
            return value, "%s, the lowest its category %s could take" % (source, category)
        while category:
            limit = categories.get(category, {}).get(key, -2)
            if limit != -2:
                return limit, "category %s's %s" % (category, noun)
            category = category.rpartition("/")[0]
        return default, "qBittorrent's global %s" % noun

    failed, judged, unmatched, unknown, elsewhere = False, set(), set(), set(), set()
    barred, ratios = set(), set()
    for f, a, i in pushes:
        d, name = defs.get(i.get("id"), {}), i.get("name")
        where = 'action "%s" in filter "%s"' % (a.get("name"), f.get("name"))
        # With seeding false, a ratio above 0 seeds whatever the tracker.
        if no_seeding and a.get("type") == "QBITTORRENT" and positive(a.get("limit_ratio")):
            ratios.add("%s (%g)" % (where, a["limit_ratio"]))
        found = counterparts(d, feeds.get(i.get("id"), ""))
        if not found and d.get("implementation") != "irc":
            unknown.add(name)
            continue
        if not (any(map(is_private, found)) if found else is_private(d)):
            continue
        if no_seeding:
            barred.add("%s, for %s" % (where, name))
            continue
        if a.get("type") != "QBITTORRENT":
            elsewhere.add("%s (%s)" % (where, a.get("type")))
            continue
        if not found:
            unmatched.add(name)
        judged.add((f.get("id"), a.get("id")))
        need = max([r for r in (setting(t, "seedRatio") for t in found) if positive(r)], default=0)
        times = [(setting(t, "seedTime"), setting(t, "packSeedTime")) for t in found]
        due = max([s for s, _ in times], default=0) if all(positive(s) for s, _ in times) else None
        pack = max([p for _, p in times if positive(p)], default=0)
        category = (a.get("category") or "").strip()
        (have, source), *spans = [
            (float("%.2f" % a["limit_ratio"]), "its own Ratio limit") if positive(a.get("limit_ratio"))
            else inherited(category, "ratio_limit", -1 if ratio is None else ratio, "ratio limit"),
            (a["limit_seed_time"], "its own Seed time limit") if positive(a.get("limit_seed_time"))
            else inherited(category, "seeding_time_limit", -1, "seeding time limit"),
            inherited(category, "inactive_seeding_time_limit", -1, "inactive seeding time limit")]
        stops = []
        fix = "%s the action's Ratio limit, under Limits" % ("raise" if source.startswith("its own") else "set")
        if have == 0:
            stops.append(("as they complete, at ratio 0, %s, a hit-and-run on a private tracker" % source, fix))
        elif 0 < have < need:
            stops.append(("at ratio %g, %s, below the Seed Ratio of %g that Prowlarr gives the same tracker"
                          % (have, source, need), fix))
        for (minutes, source), doing in zip(spans, ("of seeding", "inactive")):
            fix = ("%s the action's Seed time limit, under Limits" % ("clear" if due is None else "raise")
                   if source.startswith("its own")
                   else "lift that limit in qBittorrent, or give the action another Category")
            if minutes == 0:
                stops.append(("as they complete, at %s of 0, a hit-and-run on a private tracker" % source, fix))
            elif minutes > 0 and due is None:
                stops.append(("after %d minute(s) %s, %s, whatever their ratio, and Prowlarr gives the same tracker no"
                              " Seed Time" % (minutes, doing, source), fix))
            elif 0 < minutes < due:
                stops.append(("after %d minute(s) %s, %s, short of the Seed Time of %d minutes that Prowlarr gives the"
                              " same tracker" % (minutes, doing, source, due), fix))
            elif 0 < minutes < pack:
                stops.append(("after %d minute(s) %s, %s, short of the Pack Seed Time of %d minutes that Prowlarr gives"
                              " the same tracker for season packs and discographies, applied to every action as this"
                              " cannot tell which take packs" % (minutes, doing, source, pack), fix))
        for how, fix in stops:
            print("FAIL  autobrr's %s would stop %s's torrents %s: %s" % (where, name, how, fix))
        failed = failed or bool(stops)
    if barred:
        print("FAIL  %d autobrr action(s) take a private tracker's releases, though %s: a private tracker requires"
              " seeding, so each download would be a hit-and-run: %s. Disable each, or take the tracker out of its"
              " filter" % (len(barred), RULE, names(sorted(barred))))
    if ratios:
        print("FAIL  %d autobrr qBittorrent action(s) give each torrent a Ratio limit, which would seed it though %s:"
              " %s. Clear it on each, under Limits" % (len(ratios), RULE, names(sorted(ratios))))
    if judged and not failed:
        print("OK    autobrr's %d qBittorrent action(s) for private trackers each seed to the tracker's Seed Ratio or"
              " Seed Time" % len(judged))
    elif not judged and not unknown and not barred:
        print("OK    autobrr pushes no private tracker's torrent to qBittorrent")
    if unmatched:
        print("note  %d private indexer(s) in autobrr have none in Prowlarr for the same tracker, so their actions are"
              " held only to seeding at all: %s" % (len(unmatched), names(sorted(unmatched))))
    if unknown:
        print("note  %d autobrr feed(s) match no indexer in Prowlarr, and autobrr calls every feed private, so their"
              " actions were not judged: %s" % (len(unknown), names(sorted(unknown))))
    if elsewhere:
        print("note  %d autobrr action(s) hand a private tracker's releases to something other than qBittorrent, whose"
              " seeding this does not read: %s" % (len(elsewhere), names(sorted(elsewhere))))

# An API that has failed is not asked again, so each failure is reported once.
down = set()

def attempt(app, key, step):
    if app in down:
        return None
    try:
        return step()
    except urllib.error.HTTPError as exc:
        print("FAIL  %s answered HTTP %d%s" % (app, exc.code, ": %s is refused" % key if exc.code in (401, 403) else ""))
        # From v1.91.0 each autobrr key holds scopes, and the move gave a key
        # made before it filters and lists alone (its migration 101).
        if app == "autobrr" and exc.code in (401, 403):
            print("      make reload replaces it with a key that has filters:read, indexers:read, feeds:read and"
                  " releases:read (scripts/autobrr-account.sh)")
    except (urllib.error.URLError, OSError, ValueError) as exc:
        print("FAIL  %s's API could not be used: %s" % (app, exc))
    down.add(app)

attempt("qBittorrent", "QBITTORRENT_API_KEY", share_limits)
if ratio == 0 and prowlarr() is not None:
    private_indexers(prowlarr())
    public_indexers(prowlarr())
if not env["AUTOBRR"]:
    print("note  autobrr is off, so only the *arrs add torrents to qBittorrent")
elif not env["AUTOBRR_KEY"]:
    attempt("autobrr", "AUTOBRR_API_KEY", autobrr_unkeyed)
else:
    read = attempt("autobrr", "AUTOBRR_API_KEY", autobrr_pushes)
    if read and not read[0]:
        print("OK    autobrr has no enabled action in an enabled filter, so it adds nothing to qBittorrent")
    elif read:
        categories = attempt("qBittorrent", "QBITTORRENT_API_KEY", lambda: qbt("/torrents/categories") or {})
        if prowlarr() is not None and categories is not None:
            autobrr_limits(*read, prowlarr(), categories)
PY
)"
printf '%s\n' "${api_out}"
! grep -q '^FAIL' <<<"${api_out}"
