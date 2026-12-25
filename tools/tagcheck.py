"""Which pinned images have moved on upstream, for each directory's
scripts/check-tags.sh, which imports this from its own tools/. It changes
nothing: bumping a tag is a decision, recorded in AGENTS.md, not a chore.

    check = tagcheck.Check("apps", "amd64", held=HELD, moves_with=WITH)
    for ref in tagcheck.pins("apps"): check.image(ref)
    sys.exit(check.finish())

check-tags.sh takes the options and hands them to Check through sys.argv:

  --min-age DAYS  a newer release counts only once it was published DAYS days
                  ago or more, by its registry's date: Docker Hub's last push
                  of the tag, GHCR's created annotation, else its image's
                  config. A pin whose newer releases are all younger is
                  waiting (~), and not counted
  --json          one JSON document on stdout and nothing else, for the
                  gateway's dashboard (gateway/scripts/updates-summary.sh)

A '!' marks a candidate whose leading version component differs from the
pin's. Those are not drop-in: read the upstream release notes first. A
registry that could not be asked is counted, never passed over, since an
outage would otherwise read as a current pin. Standard library only.
"""
import datetime
import glob
import json
import os
import re
import sys
import urllib.error
import urllib.request

TIMEOUT = 25
# Dates looked up for one pin with --min-age, newest first, at most. Docker
# Hub's tag list carries every date, which costs none.
LOOKUPS = 10
ACCEPT = ", ".join(("application/vnd.oci.image.index.v1+json",
                    "application/vnd.docker.distribution.manifest.list.v2+json",
                    "application/vnd.oci.image.manifest.v1+json",
                    "application/vnd.docker.distribution.manifest.v2+json"))
CREATED = "org.opencontainers.image.created"
NOW = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)


# --- the pins -------------------------------------------------------------------
def pins(built, also=(), stacks="stacks/*.yaml", dockerfiles="images/*/Dockerfile"):
    """Every image the stacks and the Dockerfiles name, and those in also, each
    once: the whole value of an image: line, as a guarded tag like
    ${VAR:?message} holds spaces, and every FROM but one that names an earlier
    stage. An image built here, <built>-<service>:<tag>, is checked by the
    release its Dockerfile builds from, which validate.sh holds its tag to."""
    found = set(also)
    for path in glob.glob(stacks):
        for line in open(path, encoding="utf-8"):
            m = re.match(r"\s+image:\s*(\S.*?)(?:\s+#.*)?\s*$", line)
            if m and not re.match(re.escape(built) + r"-[a-z0-9-]+:", m.group(1)):
                found.add(m.group(1))
    for path in glob.glob(dockerfiles):
        stages = {"scratch"}
        for line in open(path, encoding="utf-8"):
            m = re.match(r"FROM\s+(?:--\S+\s+)*(\S+)(?:\s+AS\s+(\S+))?\s*$", line, re.I)
            if m and m.group(1) not in stages:
                found.add(m.group(1))
            if m:
                stages.add(m.group(2))
    return sorted(found)


def named(path, variable):
    """The image a script names on a line of its own, VARIABLE=ref: a smoke
    test's probe, which no stack names. Without the line, a reference that
    reports as unverified, rather than nothing."""
    m = re.search(r"(?m)^%s=(\S+)$" % variable, open(path, encoding="utf-8").read())
    return m.group(1) if m else "${%s}, no longer in %s" % (variable, path)


# --- the registries -------------------------------------------------------------
def fetch(url, headers=None, method="GET"):
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers or {}, method=method),
                                timeout=TIMEOUT) as resp:
        return resp.headers if method == "HEAD" else json.load(resp)


TOKENS = {}


def ghcr(repo, path, method="GET"):
    if repo not in TOKENS:
        TOKENS[repo] = fetch("https://ghcr.io/token?scope=repository:%s:pull" % repo)["token"]
    return fetch("https://ghcr.io/v2/%s/%s" % (repo, path),
                 {"Authorization": "Bearer " + TOKENS[repo], "Accept": ACCEPT}, method)


def hub_tag(repo, tag):
    """A tag as Docker Hub describes it, or {} where there is none."""
    try:
        return fetch("https://hub.docker.com/v2/repositories/%s/tags/%s" % (repo, tag))
    except urllib.error.HTTPError as exc:
        if exc.code != 404:
            raise
        return {}


# When each tag the Docker Hub listing returned was last pushed.
HUB_DATES = {}


def tags_of(registry, repo, needle):
    """Every tag on GHCR, page by page: it answers at most 1000 a page,
    whatever n asks, so a repository with more, signature tags among them,
    would otherwise seem to end before its newest release. On Docker Hub up
    to 300, the most recently pushed first, holding the pin's longest word:
    a repository publishing nightlies buries its releases otherwise."""
    out, last = [], ""
    if registry == "ghcr.io":
        for _ in range(50):
            page = ghcr(repo, "tags/list?n=1000" + ("&last=%s" % last if last else "")).get("tags") or []
            out += page
            if len(page) < 1000:
                return out
            last = page[-1]
        raise RuntimeError("more than 50000 tags, so the list was not read to its end")
    for page in range(1, 4):
        try:
            data = fetch("https://hub.docker.com/v2/repositories/%s/tags?page_size=100&page=%d&ordering=last_updated%s"
                         % (repo, page, "&name=" + needle if needle else ""))
        except urllib.error.HTTPError as exc:
            # No such tags, and the pin's own lookup decides. Anything else, on
            # any page, is a list not to be trusted, and goes to the caller.
            if exc.code != 404:
                raise
            break
        for r in data.get("results", []):
            out.append(r["name"])
            HUB_DATES[repo, r["name"]] = r.get("tag_last_pushed") or r.get("last_updated")
        if not data.get("next"):
            break
    return out


def platforms(registry, repo, tag):
    if registry == "docker.io":
        return {i.get("architecture") for i in hub_tag(repo, tag).get("images", [])} - {None, "unknown"}
    man = ghcr(repo, "manifests/" + tag)
    if "manifests" in man:
        return {m.get("platform", {}).get("architecture") for m in man["manifests"]} - {None, "unknown"}
    return {ghcr(repo, "blobs/" + man["config"]["digest"]).get("architecture")}


def digest_now(registry, repo, tag):
    """The digest a tag names now: what Docker Hub lists with it, or what GHCR
    answers a manifest request with."""
    if registry == "docker.io":
        return hub_tag(repo, tag).get("digest")
    return ghcr(repo, "manifests/" + tag, "HEAD").get("Docker-Content-Digest")


GHCR_DATES = {}


def ghcr_dates(repo, tag, arch):
    """When the linux image of a tag on GHCR was built, from its config, and
    when it was published: the OCI created annotation on the index, on the
    image's entry there or on its manifest, else that build time. Each tag is
    asked once."""
    if (repo, tag) not in GHCR_DATES:
        man = ghcr(repo, "manifests/" + tag)
        said, built = (man.get("annotations") or {}).get(CREATED), None
        mine = [m for m in man.get("manifests", []) if (m.get("platform") or {}).get("architecture") == arch
                and m["platform"].get("os") == "linux"]
        if mine or "manifests" not in man:
            if mine:
                said = said or (mine[0].get("annotations") or {}).get(CREATED)
                man = ghcr(repo, "manifests/" + mine[0]["digest"])
                said = said or (man.get("annotations") or {}).get(CREATED)
            built = ghcr(repo, "blobs/" + man["config"]["digest"]).get("created")
        GHCR_DATES[repo, tag] = (stamp(built), stamp(said) or stamp(built))
    return GHCR_DATES[repo, tag]


# --- the tags -------------------------------------------------------------------
PRE = re.compile(r"(?i)(^|[^a-z])(a|b|alpha|beta|rc|pre|dev|nightly|edge|unstable|pr|custom)([^a-z]|$)")
# A release date, and optionally the commit it was built from: seven hex digits
# or more, as git abbreviates them. Nothing else after it, so IT-Tools'
# 2026.9.27-baseurl-it-tools, a build for another path, is not one.
DATED = re.compile(r"(20\d\d)\.(\d{1,2})\.(\d{1,2})(?:-[0-9a-f]{7,40})?")


def shape(tag):
    """A regex of the tags built like this one: v1.6.4 -> v\\d+\\.\\d+\\.\\d+"""
    return re.compile("".join(r"\d+" if p.isdigit() else re.escape(p) for p in re.split(r"(\d+)", tag)))


def version(tag):
    return tuple(int(n) for n in re.findall(r"\d+", tag))


def literal(tag):
    return max(re.findall(r"[A-Za-z]+", tag), key=len, default="")


def dated(tag):
    m = DATED.fullmatch(tag)
    try:
        return datetime.date(*(int(n) for n in m.groups())) if m else None
    except ValueError:
        return None


def release(tag):
    """The release a tag names: a linuxserver version- tag, the newest build of
    one release, names it after the prefix."""
    return tag[len("version-"):] if tag.startswith("version-") else tag


def lead_str(tag):
    m = re.match(r"v?\d+(?:\.\d+)+", release(tag))
    return m.group(0) if m else ""


def lead(tag):
    """The leading dotted version of a tag, v-prefix ignored. None for a bare
    integer or a date stamp, which cannot be told apart from a build number."""
    text = lead_str(tag)
    return tuple(int(n) for n in text.lstrip("v").split(".")) if text else None


def released(tag, tags, pin):
    """Whether a tag names a release. One with fewer leading parts than the pin
    is an alias that moves with its line, and names a release only once the
    line has one, as many parts long and no pre-release: valkey/valkey's
    9.2-alpine was 9.2.0-rc1-alpine, digest for digest, on 2026-10-10, when
    9.2 had no release."""
    if len(lead(tag)) >= len(pin):
        return True
    return any(lead(r) and len(lead(r)) >= len(pin) and lead(r)[:len(lead(tag))] == lead(tag)
               and not PRE.search(release(r)[len(lead_str(r)):]) for r in tags)


def newer_than(repo, tag, tags, by_date):
    """The tags of the pin's shape newer than it, and those of another, each
    newest first. A tag-shape change upstream (Jellyfin's 10.11.11 to
    12.1ubu2604-ls51, a v prefix gained or dropped) leaves nothing newer in
    the pin's own, and 'current' would be reported for ever, so leading
    versions are compared across shapes as well."""
    if by_date:
        # Every dated tag of a later day. Docker Hub lists the most recently
        # pushed first, and a stable sort keeps that order within a day, so of
        # a later day with several tags the newest pushed is named. Another tag
        # of the pin's own day is not counted: commits have no order by name,
        # and the next day that has a tag supersedes both.
        day = dated(tag)
        return sorted((t for t in tags if dated(t) and dated(t) > day), key=dated, reverse=True), []
    rx = shape(tag)
    same = {t for t in tags if rx.fullmatch(t)}
    # linuxserver keeps years-old tags of the same shape (jellyfin 2021.12.16,
    # lidarr 8.1.2135, qbittorrent 20.04.1), and every live release of theirs
    # also carries build tags ending -ls<N>. A candidate without one is a relic.
    linuxserver = repo.startswith("linuxserver/")
    if linuxserver:
        built = [t for t in tags if re.search(r"-ls\d+$", t)]
        same = {c for c in same if any(re.match(r"^v?%s[^0-9]" % re.escape(release(c)), b) for b in built)}
    pin = lead(tag)
    # The leading version orders these, so the digits of a suffix (ubu2604)
    # never outrank a third component, and the build breaks a tie. A pin of two
    # components still sees a third as newer.
    other = [t for t in tags if pin and lead(t) and lead(t)[:max(len(pin), 3)] > pin
             and not PRE.search(release(t)[len(lead_str(t)):]) and t not in same and released(t, tags, pin)
             and (not linuxserver or re.search(r"-ls\d+$", t))]
    return (sorted((c for c in same if version(c) > version(tag)), key=version, reverse=True),
            sorted(other, key=lambda t: (lead(t), version(t)), reverse=True))


# --- dates ----------------------------------------------------------------------
def stamp(text):
    """A registry's date as an aware UTC datetime, or None."""
    m = re.match(r"(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2}:\d{2})(?:\.\d+)?(Z|[+-]\d{2}:?\d{2})?$", str(text or "").strip())
    if not m:
        return None
    zone = m.group(3) or "Z"
    zone = "+00:00" if zone == "Z" else zone if ":" in zone else zone[:3] + ":" + zone[3:]
    try:
        return datetime.datetime.fromisoformat(m.group(1) + "T" + m.group(2) + zone).astimezone(datetime.timezone.utc)
    except ValueError:
        return None


def age(when):
    hours = int((NOW - when).total_seconds() // 3600)
    return "%d h" % hours if hours < 48 else "%d days" % (hours // 24)


# --- the report -----------------------------------------------------------------
class Check:
    """One run over a directory's pins.

    held        {name: (pattern, why)}: pins held on purpose, each to the tags
                whose release the pattern matches. A newer one there is
                reported like any other, and one beyond it is shown and not
                counted. The reason is beside the pin too, in its stack file
                and in docs/decisions.md. A hold no pin matches is a fault.
    moves_with  {name: text}: what else must move with a pin, said beside it
    by_date     names whose tag is a release date, not a version

    Afterwards behind, untagged and waiting hold the counts."""

    def __init__(self, repo, arch, held=None, moves_with=None, by_date=()):
        self.repo, self.arch = repo, arch
        self.held, self.moves_with, self.by_date = held or {}, moves_with or {}, by_date
        self.behind = self.untagged = self.waiting = 0
        self.records, self.seen = [], set()
        self.json, self.min_age = False, 0
        args = sys.argv[1:]
        while args:
            word, _, days = args.pop(0).partition("=")
            if word == "--min-age" and not days and args:
                days = args.pop(0)
            if word == "--min-age" and re.fullmatch(r"[0-9]+", days):
                self.min_age = int(days)
            elif word == "--json" and not days:
                self.json = True
            else:
                sys.stderr.write("usage: scripts/check-tags.sh [--json] [--min-age DAYS]\n")
                sys.exit(2)

    def say(self, line):
        """The text report. With --json, stdout carries the document alone."""
        if not self.json:
            print(line)

    def told(self, mark, label, text, name, ref, pin, status, candidate=None, published=None, major=False, note=""):
        """One pin: its line in the report, and its record."""
        self.say(" %3s %-52s %s" % (mark.ljust(2), label, text))
        self.records.append({"name": name, "ref": ref, "pin": pin, "status": status, "candidate": candidate,
                             "published": published.strftime("%Y-%m-%dT%H:%M:%SZ") if published else None,
                             "major": bool(major), "note": note})
        self.behind += status in ("unverified", "update", "rebuilt")
        self.waiting += status == "waiting"

    def unverified(self, label, name, ref, pin, why, mark="?"):
        self.told(mark, label, why, name, ref, pin, "unverified", note=why)

    def newer(self, label, name, ref, pin, cands, published, major, how="newer", known=lambda c: None, move=""):
        """A pin with newer releases, newest first: an update, or with
        --min-age the newest published long enough ago, else waiting for the
        newest. published(c) looks a date up, None where it has none, and may
        raise. known(c) gives one already read. A release that cannot be dated
        is never taken for one old enough."""
        first, asked = None, 0
        for c in cands:
            when = known(c)
            if self.min_age and when is None:
                if asked == LOOKUPS:
                    break
                asked += 1
                try:
                    when = published(c)
                except Exception as exc:                  # noqa: BLE001 - report, count
                    return self.unverified(label, name, ref, pin, "could not date %s: %s" % (c, exc))
                if when is None:
                    return self.unverified(label, name, ref, pin, "could not date %s" % c)
            if not self.min_age or (NOW - when).total_seconds() >= self.min_age * 86400:
                return self.told("!->" if major(c) else "->", label, "%s: %s%s" % (how, c, ", " + move if move else ""),
                                 name, ref, pin, "update", c, when, major(c), move)
            first = first or (c, when)
        c, when = first
        why = "%s is %s old, under %d days" % (c, age(when), self.min_age)
        return self.told("~", label, "waiting: " + why, name, ref, pin, "waiting", c, when, major(c), why)

    def image(self, ref):
        """One pin, written name:tag@sha256:<index digest>."""
        image, _, digest = ref.partition("@")
        path, _, tag = image.rpartition(":")
        words = (path or image).split("/")
        # The image, or its publisher where the image's name says nothing.
        name = words[-2] if words[-1] in ("server", "app", "web") and len(words) > 1 else words[-1]
        self.seen.add(path)
        if "${" in image or not path or "/" in tag:
            why = "unresolved variable, not checked" if "${" in image else "has no explicit tag, not checked"
            self.untagged += "${" not in image
            return self.unverified(image, name, image, None, why, "?" if "${" in image else "!!")
        registry, _, repo = path.partition("/")
        if registry not in ("docker.io", "ghcr.io"):
            return self.unverified(image, name, image, tag, "names no registry this asks: write docker.io/ before it", "!!")
        by_date = path in self.by_date and dated(tag) is not None
        try:
            tags = tags_of(registry, repo, "" if by_date else literal(tag))
            present = tag in tags or (registry == "docker.io" and bool(hub_tag(repo, tag)))
            archs = platforms(registry, repo, tag) if present else set()
        except Exception as exc:                          # noqa: BLE001 - report, count
            return self.unverified(image, name, image, tag, "could not query: %s" % exc)
        if not present:
            return self.unverified(image, name, image, tag, "pinned tag does not exist upstream", "!!")
        # A tag that exists and is current can still be unrunnable here:
        # mvance/unbound 1.22.0 was amd64-only, and nothing noticed.
        if self.arch not in archs:
            return self.unverified(image, name, image, tag, "publishes no linux/%s image (%s)"
                                   % (self.arch, ",".join(sorted(archs)) or "none"), "!!")
        same, other = newer_than(repo, tag, tags, by_date)
        # A held pin is judged within its line alone.
        line, why = self.held.get(path, ("", ""))
        beyond = [t for t in same + other if not re.search(line, release(t))]
        same, other = ([t for t in group if re.search(line, release(t))] for group in (same, other))

        def major(c):
            return not by_date and version(c)[:1] != version(tag)[:1]

        def known(c):
            return stamp(HUB_DATES.get((repo, c))) if registry == "docker.io" else GHCR_DATES.get((repo, c), (0, None))[1]

        def published(c):
            if registry == "ghcr.io":
                return ghcr_dates(repo, c, self.arch)[1]
            info = hub_tag(repo, c)
            return stamp(info.get("tag_last_pushed") or info.get("last_updated"))

        how, cands = ("newer", same) if same else ("newer in another tag shape", other)
        if cands and registry == "ghcr.io":
            # A newer version must also be a newer image. Relics that survive
            # the shape, qbittorrent 14.3.9 built in 2021 among them, fail this.
            # Read lazily: the first ten of the pin's shape at most, then those
            # of another, which are few.
            try:
                pinned_at = ghcr_dates(repo, tag, self.arch)[0]
                cands = [c for c in same[:LOOKUPS] if self.built_after(repo, c, pinned_at)]
                if not cands:
                    how, cands = "newer in another tag shape", [c for c in other if self.built_after(repo, c, pinned_at)]
            except Exception as exc:                      # noqa: BLE001 - report, count
                return self.unverified(image, name, image, tag, "could not date the candidates: %s" % exc)
        if cands:
            return self.newer(image, name, image, tag, cands, published, major, how, known,
                              self.moves_with.get(path, ""))
        # A tag that names another image than the pinned one was rebuilt under
        # the same name, which the weekly digest refresh takes and no release
        # does. A hold keeps the version, not the bytes.
        try:
            now = digest_now(registry, repo, tag) if digest else digest
        except Exception as exc:                          # noqa: BLE001 - report, count
            return self.unverified(image, name, image, tag, "could not read the digest its tag names: %s" % exc)
        if now and now != digest:
            return self.told("~>", image, "rebuilt: the tag names %s now, not %s" % (now[:19], digest[:19]),
                             name, image, tag, "rebuilt", tag, note="the tag now names %s" % now)
        if beyond:
            why = "%s (newest beyond the hold: %s)" % (why, max(beyond, key=lambda t: (lead(t) or (), version(t))))
            return self.told("--", image, "held: " + why, name, image, tag, "held", note=why)
        return self.told("ok", image, "current", name, image, tag, "current")

    def built_after(self, repo, tag, pinned_at):
        """Whether a GHCR tag's image was built after the pin's."""
        built = ghcr_dates(repo, tag, self.arch)[0]
        return bool(built and (pinned_at is None or built > pinned_at))

    def finish(self):
        """The holds that match no pin, then the document or the counts."""
        for key in sorted(set(self.held) - self.seen):
            self.unverified(key, key.rsplit("/", 1)[-1], key, None, "held, but no pin here is that reference: the hold is idle", "!!")
        if self.json:
            print(json.dumps({"repo": self.repo, "checked": NOW.strftime("%Y-%m-%dT%H:%M:%SZ"),
                              "min_age_days": self.min_age, "pins": self.records}, ensure_ascii=False, indent=1))
            return 0
        print()
        if self.waiting:
            print("%d pin(s) waiting: newer, but published less than %d days ago." % (self.waiting, self.min_age))
        if self.behind:
            print("%d pin(s) behind, missing, not %s or unverified. A '!' marks a change of version line:"
                  % (self.behind, self.arch))
            print("read the upstream release notes before moving it, and record it in AGENTS.md.")
            return 1
        print("Every %spin is current or deliberately held." % ("other " if self.waiting else ""))
        return 0
