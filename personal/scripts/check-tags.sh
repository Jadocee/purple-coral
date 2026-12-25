#!/usr/bin/env bash
# Reports which pinned images have moved on upstream. It changes nothing:
# bumping a tag is a decision, recorded in AGENTS.md, not a chore.
#
# Ported from media/scripts/check-tags.sh, which adapted the
# gateway's: the platform asserted is linux/amd64, which the VM is. GHCR tag
# lists are paged. A candidate on GHCR counts only once its image is dated
# newer than the pin's, and on linuxserver only its build tags count. Three
# differences here:
#   - each image a Dockerfile under tools/ builds from, the household job's
#     Node and up-fetch's Rust among them, is a pin like any in the stacks,
#     and the images built here, on no registry, are not asked about.
#   - a hold keeps a pin within a release line, not at its tag: postgres's
#     next 18.x is still reported, and only 19 is held.
#   - Actual's server, the @actual-app/api the job is built from and the job's
#     image tag move together, and a check below says when they do not.
# A registry that could not be asked is counted, not passed over.
#
# A '!' marks a candidate whose leading version component differs from the
# pin. Those are not drop-in: read the upstream release notes first.
#
# Two options, for the gateway's dashboard, whose timer runs every
# repository's copy as check-tags.sh --json --min-age 3 and merges the
# results (docs/decisions.md):
#   --min-age DAYS  a newer release counts only once it was published DAYS
#                   days ago: Docker Hub's tag_last_pushed, else its
#                   last_updated. On GHCR the OCI annotation
#                   org.opencontainers.image.created, else the image config's
#                   created. The candidates are dated newest first, ten at
#                   most, and the first old enough is the update. A pin whose
#                   newer releases are all younger is reported as waiting,
#                   not behind, and one whose candidate has no date as
#                   unverified.
#   --json          one JSON document on stdout and nothing else, then exit
#                   0 whatever it found. Non-zero only for a usage error or a
#                   crash.
# With neither, what it prints and its exit status are as they always were.
set -uo pipefail

usage() {
  echo "usage: scripts/check-tags.sh [--json] [--min-age DAYS]" >&2
  exit 2
}
json=0
min_age=0
while (( $# )); do
  case "$1" in
    --json) json=1 ;;
    --min-age)
      [[ $# -ge 2 && "$2" =~ ^[0-9]+$ ]] || usage
      min_age="$2"
      shift
      ;;
    --min-age=*)
      [[ "${1#--min-age=}" =~ ^[0-9]+$ ]] || usage
      min_age="${1#--min-age=}"
      ;;
    *) usage ;;
  esac
  shift
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
command -v python3 >/dev/null || { echo "python3 is required." >&2; exit 1; }

# The smoke test's probe is named in no stack file, so its pin is read from
# the line scripts/smoke.sh keeps it on, as apps/ reads its own.
# Without that line, the probe is reported as unverified rather than left out
# unseen.
probe="$(sed -n 's/^PROBE=//p' scripts/smoke.sh 2>/dev/null)"
# shellcheck disable=SC2016  # the name itself, printed as a pin it cannot check
[[ -n "${probe}" ]] || probe='${PROBE}, no longer in scripts/smoke.sh'
{
  grep -rhE '^[[:space:]]+image:[[:space:]]*' stacks/*.yaml |
    sed -E 's/^[[:space:]]+image:[[:space:]]*//; s/[[:space:]]+(#.*)?$//'
  # Each image a Dockerfile builds from, marked so the check knows where it
  # stood; --platform and the like are not the image.
  cat tools/*/Dockerfile 2>/dev/null |
    sed -nE 's/^FROM[[:space:]]+(--[^[:space:]]+[[:space:]]+)*([^[:space:]]+).*/FROM \2/p'
  printf '%s\n' "${probe}"
} | sort -u |
python3 -c '
import datetime, json, re, sys, urllib.error, urllib.request

TIMEOUT = 25
JSON = sys.argv[1] == "1"
MIN_AGE = int(sys.argv[2])
NOW = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)

# Pins held on purpose, each within a release line: a candidate in it is
# reported like any other, and one beyond it is shown and not counted. The
# reason is also beside the pin in its stack file and in docs/decisions.md.
HELD = {
    "docker.io/library/postgres": ("19.", "a major moves once its data is carried to a new cluster, not with a tag"),
    "docker.io/library/node": ("26.", "the household job is built and tested on Node 26, an LTS line from"
                                      " 2026-10-28, in maintenance from 2027-10-20"),
}

# What else must move with a pin, said beside it when it is behind.
WITH = {
    "docker.io/actualbudget/actual-server": "move @actual-app/api in tools/household (package.json and its lock)"
                                            " and the personal-household tag in stacks/budget.yaml with it",
    "docker.io/bellamy/wallos": "move the personal-wallos tag in stacks/subscriptions.yaml with it",
    "ghcr.io/elie222/inbox-zero": "move the personal-inbox-zero tag in stacks/inbox.yaml with it, then build:"
                                  " the build checks the pages and runs the helpers tests on the new release",
}

# The dates Docker Hub lists beside each tag, kept from the listings read.
HUB_DATES = {}
OCI_CREATED = "org.opencontainers.image.created"


def say(text=""):
    """A line of the text report, which --json leaves out."""
    if not JSON:
        print(text)


def tell(text):
    """A diagnostic, on stderr under --json, where the report says it too."""
    if JSON:
        print(text, file=sys.stderr)


PINS = []


def record(image, status, candidate=None, published=None, major=False, note="", name=None, pin=None):
    if name is None and image.startswith("${"):
        name, pin = re.match(r"\$\{[^}]*\}", image).group(0), ""
    elif name is None:
        tail = image.partition("@")[0].rsplit("/", 1)[-1]
        name = tail.partition(":")[0]
        pin = image.partition("@")[2] if "@" in image else tail.partition(":")[2]
    entry = {"name": name, "ref": image, "pin": pin, "status": status, "candidate": candidate,
             "published": published.strftime("%Y-%m-%dT%H:%M:%SZ") if published else None,
             "major": major, "note": note}
    PINS.append(entry)
    return entry


def fetch(url, headers=None):
    req = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
        return json.load(resp)

# A pin is written name:tag@sha256:<index digest>. What its tag names now is
# what Docker Hub lists with the tag, or what GHCR answers a manifest request
# with. A tag that names another image than the pinned one was rebuilt under
# the same name, which the weekly digest refresh takes and no release does.
DIGEST_ACCEPT = ", ".join((
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
    "application/vnd.oci.image.manifest.v1+json",
    "application/vnd.docker.distribution.manifest.v2+json"))


def rebuilt(registry, repo, tag, digest):
    """The digest the tag names now, where it is not the pinned one."""
    if not digest:
        return None
    if registry == "docker.io":
        now = fetch("https://hub.docker.com/v2/repositories/%s/tags/%s" % (repo, tag)).get("digest")
    else:
        token = fetch("https://ghcr.io/token?scope=repository:%s:pull" % repo)["token"]
        req = urllib.request.Request("https://ghcr.io/v2/%s/manifests/%s" % (repo, tag), method="HEAD",
                                     headers={"Authorization": "Bearer " + token, "Accept": DIGEST_ACCEPT})
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
            now = resp.headers.get("Docker-Content-Digest")
    return now if now and now != digest else None


def ghcr_token(repo):
    return fetch("https://ghcr.io/token?scope=repository:%s:pull" % repo)["token"]


def ghcr_tags(repo):
    auth = {"Authorization": "Bearer " + ghcr_token(repo)}
    tags, last = [], None
    for _ in range(50):
        url = "https://ghcr.io/v2/%s/tags/list?n=1000" % repo + ("&last=%s" % last if last else "")
        page = fetch(url, auth).get("tags") or []
        tags += page
        if len(page) < 1000:
            return tags
        last = page[-1]
    raise RuntimeError("more than 50000 tags. The list was not read to its end")


def hub_tags(repo, needle):
    out = []
    for page in range(1, 4):
        url = ("https://hub.docker.com/v2/repositories/%s/tags?page_size=100&page=%d&ordering=last_updated"
               % (repo, page)) + ("&name=" + needle if needle else "")
        try:
            data = fetch(url)
        except urllib.error.HTTPError as exc:
            if exc.code != 404:
                raise
            break
        for r in data.get("results", []):
            out.append(r["name"])
            HUB_DATES.setdefault((repo, r["name"]), r.get("tag_last_pushed") or r.get("last_updated"))
        if not data.get("next"):
            break
    return out


def hub_has(repo, tag):
    try:
        fetch("https://hub.docker.com/v2/repositories/%s/tags/%s" % (repo, tag))
        return True
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return False
        raise


def platforms(registry, repo, tag):
    if registry == "docker.io":
        info = fetch("https://hub.docker.com/v2/repositories/%s/tags/%s" % (repo, tag))
        return {i.get("architecture") for i in info.get("images", [])} - {None, "unknown"}
    auth = {"Authorization": "Bearer " + ghcr_token(repo)}
    accept = ", ".join(("application/vnd.oci.image.index.v1+json",
                        "application/vnd.docker.distribution.manifest.list.v2+json",
                        "application/vnd.oci.image.manifest.v1+json",
                        "application/vnd.docker.distribution.manifest.v2+json"))
    man = fetch("https://ghcr.io/v2/%s/manifests/%s" % (repo, tag), dict(auth, Accept=accept))
    if "manifests" in man:
        return {m.get("platform", {}).get("architecture") for m in man["manifests"]} - {None, "unknown"}
    cfg = fetch("https://ghcr.io/v2/%s/blobs/%s" % (repo, man["config"]["digest"]), auth)
    return {cfg.get("architecture")}


def ghcr_created(repo, tag):
    """When the linux/amd64 image of a tag was built, from its config blob."""
    auth = {"Authorization": "Bearer " + ghcr_token(repo)}
    accept = ", ".join(("application/vnd.oci.image.index.v1+json",
                        "application/vnd.docker.distribution.manifest.list.v2+json",
                        "application/vnd.oci.image.manifest.v1+json",
                        "application/vnd.docker.distribution.manifest.v2+json"))
    man = fetch("https://ghcr.io/v2/%s/manifests/%s" % (repo, tag), dict(auth, Accept=accept))
    if "manifests" in man:
        amd64 = [m for m in man["manifests"]
                 if m.get("platform", {}).get("architecture") == "amd64" and m.get("platform", {}).get("os") == "linux"]
        if not amd64:
            return ""
        man = fetch("https://ghcr.io/v2/%s/manifests/%s" % (repo, amd64[0]["digest"]), dict(auth, Accept=accept))
    return fetch("https://ghcr.io/v2/%s/blobs/%s" % (repo, man["config"]["digest"]), auth).get("created", "")


def stamp(text):
    """A registry date as UTC, to the second. None for none or one unreadable."""
    m = re.match(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?(Z|[+-]\d\d:?\d\d)?$", (text or "").strip())
    if not m:
        return None
    when = datetime.datetime.strptime(m.group(1), "%Y-%m-%dT%H:%M:%S")
    zone = m.group(2) or "Z"
    if zone != "Z":
        sign = -1 if zone[0] == "-" else 1
        when -= sign * datetime.timedelta(hours=int(zone[1:3]), minutes=int(zone[-2:]))
    return when.replace(tzinfo=datetime.timezone.utc)


def hub_date(repo, tag, lookup=True):
    """When a tag was last pushed to Docker Hub: from the listing already read,
    else, when a lookup is allowed, from the tag itself."""
    when = HUB_DATES.get((repo, tag))
    if when is None and lookup:
        info = fetch("https://hub.docker.com/v2/repositories/%s/tags/%s" % (repo, tag))
        when = info.get("tag_last_pushed") or info.get("last_updated")
    return stamp(when)


def ghcr_date(repo, tag):
    """When a tag on GHCR was made: the OCI annotation on its index, on the
    entry or the manifest of its linux/amd64 image, else that image config."""
    auth = {"Authorization": "Bearer " + ghcr_token(repo)}
    accept = ", ".join(("application/vnd.oci.image.index.v1+json",
                        "application/vnd.docker.distribution.manifest.list.v2+json",
                        "application/vnd.oci.image.manifest.v1+json",
                        "application/vnd.docker.distribution.manifest.v2+json"))
    man = fetch("https://ghcr.io/v2/%s/manifests/%s" % (repo, tag), dict(auth, Accept=accept))
    when = (man.get("annotations") or {}).get(OCI_CREATED)
    if not when and "manifests" in man:
        amd64 = [m for m in man["manifests"]
                 if m.get("platform", {}).get("architecture") == "amd64" and m.get("platform", {}).get("os") == "linux"]
        if not amd64:
            return None
        when = (amd64[0].get("annotations") or {}).get(OCI_CREATED)
        if not when:
            man = fetch("https://ghcr.io/v2/%s/manifests/%s" % (repo, amd64[0]["digest"]), dict(auth, Accept=accept))
            when = (man.get("annotations") or {}).get(OCI_CREATED)
    if not when:
        when = fetch("https://ghcr.io/v2/%s/blobs/%s" % (repo, man["config"]["digest"]), auth).get("created")
    return stamp(when)


def days(when):
    return (NOW - when).total_seconds() / 86400


def shape(tag):
    return re.compile("".join(r"\d+" if p.isdigit() else re.escape(p) for p in re.split(r"(\d+)", tag)))


def version(tag):
    return tuple(int(n) for n in re.findall(r"\d+", tag))


def literal(tag):
    words = re.findall(r"[A-Za-z]+", tag)
    return max(words, key=len) if words else ""


PRE = re.compile(r"(?i)(^|[^a-z])(a|b|alpha|beta|rc|pre|dev|nightly|edge|unstable|pr|custom)([^a-z]|$)")


def release(t):
    """The release a tag names: a linuxserver version- tag, the newest build of
    one release, names it after the prefix."""
    return t[len("version-"):] if t.startswith("version-") else t


def lead_str(t):
    m = re.match(r"v?\d+(?:\.\d+)+", release(t))
    return m.group(0) if m else ""


def lead(t):
    """The leading dotted version of a tag, v-prefix ignored. None for a bare
    integer or a date stamp, which cannot be told apart from a build number."""
    m = lead_str(t)
    return tuple(int(n) for n in m.lstrip("v").split(".")) if m else None


def released(t, tags, pin):
    """Whether a tag names a release. One with fewer leading parts than the
    pin is an alias that moves with its line, as valkey/valkey 9.2-alpine
    does, and names a release only once the line has one, as many parts long
    and no pre-release: on 2026-10-10 that tag was 9.2.0-rc1-alpine, digest
    for digest, and 9.2 had no release."""
    if len(lead(t)) >= len(pin):
        return True
    return any(lead(r) and len(lead(r)) >= len(pin) and lead(r)[:len(lead(t))] == lead(t)
               and not PRE.search(release(r)[len(lead_str(r)):]) for r in tags)


def newest_built(repo, tag, newer):
    """The first of newer whose linux/amd64 image was built after the pin."""
    pinned_at = ghcr_created(repo, tag)
    for c in newer:
        if ghcr_created(repo, c) > pinned_at:
            return c
    return tag


def aged(walk, dater):
    """Newest first, ten at most: the first candidate at least MIN_AGE days
    old, the newest with its date, and the first that could not be dated."""
    newest = None
    for c in walk[:10]:
        when = dater(c)
        if when is None:
            return None, newest, c
        if newest is None:
            newest = (c, when)
        if days(when) >= MIN_AGE:
            return (c, when), newest, None
    return None, newest, None


behind = 0
waiting = 0
built_here = []
for line in (l.strip() for l in sys.stdin):
    if not line:
        continue
    image = line[len("FROM "):] if line.startswith("FROM ") else line
    image, _, digest = image.partition("@")
    # A FROM naming an earlier stage of its own Dockerfile is no image.
    if line.startswith("FROM ") and ":" not in image and "/" not in image:
        continue
    if "${" in image or "@" in image:
        say("  ?  %-52s not a plain tag, not checked" % image)
        record(image, "unverified", note="not a plain tag: an unresolved variable or a digest")
        behind += 1
        continue
    registry, _, rest = image.partition("/")
    # No registry host: in a stack file, an image Compose builds here, which
    # no registry holds. In a Dockerfile, a pin that names none, which Docker
    # would read as Docker Hub and validate.sh refuses in a stack.
    if not rest or "." not in registry:
        if line.startswith("FROM "):
            say("  !! %-52s names no registry: write docker.io/ before it" % image)
            record(image, "unverified", note="names no registry: write docker.io/ before it")
            behind += 1
        elif image.startswith(("personal-wallos:", "personal-inbox-zero:", "personal-up-fetch:")):
            tool = image.split(":")[0][len("personal-"):]
            say("  -- %-52s built here, on no upstream registry. Its FROM line is checked" % image)
            record(image, "current", note="built here, on no upstream registry. Its tag moves with the release"
                                          " tools/%s/Dockerfile builds from, which validate.sh holds it to" % tool)
        else:
            say("  -- %-52s built here, on no upstream registry. See the lockstep line below" % image)
            built_here.append(record(image, "current", note="built here, on no upstream registry. Its tag moves with"
                                                            " actual-server, as the household lockstep checks"))
        continue
    repo, _, tag = rest.rpartition(":")
    name = registry + "/" + repo
    try:
        tags = ghcr_tags(repo) if registry == "ghcr.io" else hub_tags(repo, literal(tag))
        present = tag in tags or (registry == "docker.io" and hub_has(repo, tag))
        archs = platforms(registry, repo, tag) if present else set()
    except Exception as exc:
        say("  ?  %-52s could not query: %s" % (image, exc))
        tell("%s: could not query: %s" % (image, exc))
        record(image, "unverified", note="registry unanswered: %s" % exc)
        behind += 1
        continue
    if not present:
        say("  !! %-52s pinned tag does not exist upstream" % image)
        record(image, "unverified", note="the pinned tag does not exist upstream")
        behind += 1
        continue
    if "amd64" not in archs:
        say("  !! %-52s publishes no linux/amd64 image (%s)" % (image, ",".join(sorted(archs)) or "none"))
        record(image, "unverified", note="no linux/amd64 image (%s)" % (",".join(sorted(archs)) or "none"))
        behind += 1
        continue
    rx = shape(tag)
    candidates = {t for t in tags if rx.fullmatch(t)}
    # linuxserver keeps years-old tags of the same shape, and every live
    # release of theirs also carries build tags ending -ls<N>. A candidate
    # without one is a relic.
    if repo.startswith("linuxserver/"):
        built = [t for t in tags if re.search(r"-ls\d+$", t)]
        candidates = {c for c in candidates
                      if any(re.match(r"^v?%s[^0-9]" % re.escape(release(c)), b) for b in built)}
    newer = sorted((c for c in candidates if version(c) > version(tag)), key=version, reverse=True)
    # A tag-shape change upstream (a v prefix gained or dropped, a suffix
    # renamed) leaves nothing newer in the shape of the pin, and "current"
    # would be reported for ever, so leading versions are compared across
    # shapes as well, pre-releases aside, and the alias of a line with them
    # while that line holds nothing else. The leading version orders them,
    # so the digits of a suffix never outrank a third component. The build
    # breaks a tie.
    pin = lead(tag)
    cross = sorted((t for t in tags if pin and lead(t) and lead(t)[:max(len(pin), 3)] > pin
                    and not PRE.search(release(t)[len(lead_str(t)):]) and t not in candidates
                    and released(t, tags, pin)
                    and (not repo.startswith("linuxserver/") or re.search(r"-ls\d+$", t))),
                   key=lambda t: (lead(t), version(t)), reverse=True)
    # A held pin is judged within its line alone. What lies beyond it is
    # shown, not counted.
    line_of, why = HELD.get(name, ("", ""))
    beyond = [c for c in newer + cross if not release(c).startswith(line_of)]
    newer = [c for c in newer if release(c).startswith(line_of)]
    cross = [c for c in cross if release(c).startswith(line_of)]
    newest, how = tag, "newer"
    if (newer or cross) and registry == "ghcr.io":
        # A newer version must also be a newer image.
        try:
            newest = newest_built(repo, tag, newer[:10]) if newer else tag
            if newest == tag and cross:
                newest, how = newest_built(repo, tag, cross), "newer in another tag shape"
        except Exception as exc:
            say("  ?  %-52s could not date the candidates: %s" % (image, exc))
            tell("%s: could not date the candidates: %s" % (image, exc))
            record(image, "unverified", note="could not date the candidates: %s" % exc)
            behind += 1
            continue
    elif newer:
        newest = newer[0]
    elif cross:
        newest, how = cross[0], "newer in another tag shape"
    if newest == tag and beyond:
        top = max(beyond, key=lambda t: (lead(t) or (), bool(rx.fullmatch(t)), version(t)))
        # A hold keeps the version, not the bytes. A tag rebuilt under it is
        # the weekly digest refresh, as it is for any other pin.
        try:
            moved = rebuilt(registry, repo, tag, digest)
        except Exception as exc:                          # noqa: BLE001 - report, count
            say("  ?  %-52s could not read the digest its tag names: %s" % (image, exc))
            record(image, "unverified", note="could not read the digest its tag names: %s" % exc)
            behind += 1
            continue
        if moved:
            say("  ~> %-52s rebuilt, held in %sx: the tag names %s now, not %s"
                % (image, line_of, moved[:19], digest[:19]))
            record(image, "rebuilt", tag, note="the tag now names %s, and %s" % (moved, why))
            behind += 1
            continue
        say("  -- %-52s current in %sx, held there: %s (newest %s)" % (image, line_of, why, top))
        record(image, "held", note="%s (newest beyond the %sx line: %s)" % (why, line_of, top))
        continue
    if newest == tag:
        try:
            moved = rebuilt(registry, repo, tag, digest)
        except Exception as exc:                          # noqa: BLE001 - report, count
            say("  ?  %-52s could not read the digest its tag names: %s" % (image, exc))
            record(image, "unverified", note="could not read the digest its tag names: %s" % exc)
            behind += 1
            continue
        if moved:
            say("  ~> %-52s rebuilt: the tag names %s now, not %s" % (image, moved[:19], digest[:19]))
            record(image, "rebuilt", tag, note="the tag now names %s" % moved)
            behind += 1
        else:
            say("  ok %-52s current" % image)
            record(image, "current")
        continue
    # Newer releases, newest first, from the one the report names down to
    # the pin: under --min-age the first old enough is the update.
    pool = newer if how == "newer" else cross
    walk = pool[pool.index(newest):] if newest in pool else [newest]
    pick, top = (newest, None), None
    if MIN_AGE > 0:
        try:
            pick, top, undated = aged(walk, (lambda c: ghcr_date(repo, c)) if registry == "ghcr.io"
                                      else (lambda c: hub_date(repo, c)))
        except Exception as exc:
            say("  ?  %-52s could not date the candidates: %s" % (image, exc))
            tell("%s: could not date the candidates: %s" % (image, exc))
            record(image, "unverified", note="could not date the candidates: %s" % exc)
            behind += 1
            continue
        if undated:
            say("  ?  %-52s could not date %s, newer than the pin" % (image, undated))
            tell("%s: could not date %s" % (image, undated))
            record(image, "unverified", note="could not date %s, newer than the pin" % undated)
            behind += 1
            continue
        if pick is None:
            age = days(top[1])
            say("  .. %-52s waiting: %s, %.1f days old, under the %d days asked" % (image, top[0], age, MIN_AGE))
            record(image, "waiting", top[0], top[1], version(top[0])[:1] != version(tag)[:1],
                   "%s is %.1f days old, under %d" % (top[0], age, MIN_AGE))
            waiting += 1
            continue
    elif registry == "docker.io":
        pick = (newest, hub_date(repo, newest, lookup=False))
    chosen, when = pick
    major = "!" if version(chosen)[:1] != version(tag)[:1] else " "
    young = " (%s waiting, %.1f days old)" % (top[0], days(top[1])) if top and top[0] != chosen else ""
    say(" %s-> %-52s %s: %s" % (major, image, how, chosen) + young + (", " + WITH[name] if name in WITH else ""))
    record(image, "update", chosen, when, major == "!")
    behind += 1

# The household job runs the budget engine itself through @actual-app/api,
# which one release apart from the server can refuse its sync messages or its
# migrations. Its version in package.json and in the lock npm installs from,
# the server pin and the job image tag that says which server it was built
# for must all be one.
label = "household lockstep (stacks/budget.yaml, tools/household)"
lockstep = {"name": "household lockstep", "pin": ""}
try:
    budget = open("stacks/budget.yaml").read()
    found = {
        "actual-server": re.search(r"(?m)^\s+image:\s*docker\.io/actualbudget/actual-server:([^\s@]+)", budget).group(1),
        "personal-household": re.search(r"(?m)^\s+image:\s*personal-household:(\S+)", budget).group(1),
        "package.json": json.load(open("tools/household/package.json"))["dependencies"]["@actual-app/api"],
        "package-lock.json": json.load(open("tools/household/package-lock.json"))
                             ["packages"]["node_modules/@actual-app/api"]["version"],
    }
    lockstep["pin"] = found["actual-server"]
    if len(set(found.values())) == 1:
        say("  ok %-52s %s" % (label, found["actual-server"]))
        record("stacks/budget.yaml, tools/household", "current",
               note="actual-server, @actual-app/api in package.json and its lock, and the job image tag agree",
               **lockstep)
    else:
        apart = ", ".join("%s %s" % kv for kv in found.items())
        say("  !! %-52s apart: %s" % (label, apart))
        record("stacks/budget.yaml, tools/household", "unverified", note="apart: " + apart, **lockstep)
        behind += 1
except Exception as exc:                                  # noqa: BLE001 - report, count
    say("  ?  %-52s could not read: %s" % (label, exc))
    tell("%s: could not read: %s" % (label, exc))
    record("stacks/budget.yaml, tools/household", "unverified", note="could not read: %s" % exc, **lockstep)
    behind += 1
for entry in built_here:
    if PINS[-1]["status"] != "current":
        entry["status"] = "unverified"
        entry["note"] += ", and it does not hold"

if JSON:
    print(json.dumps({"repo": "personal", "checked": NOW.strftime("%Y-%m-%dT%H:%M:%SZ"),
                      "min_age_days": MIN_AGE, "pins": PINS}, indent=2))
    sys.exit(0)
print()
if waiting:
    print("%d pin(s) with a newer release under %d days old, waiting." % (waiting, MIN_AGE))
if behind:
    print("%d pin(s) behind, missing, not amd64, apart or unverified." % behind)
    sys.exit(1)
print("Every other pin is current or deliberately held." if waiting else "Every pin is current or deliberately held.")
' "${json}" "${min_age}"
