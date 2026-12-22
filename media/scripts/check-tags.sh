#!/usr/bin/env bash
# Reports which pinned images have moved on upstream. It changes nothing:
# bumping a tag is a decision, recorded in AGENTS.md, not a chore.
#
#   ./scripts/check-tags.sh                  a line per pin. Exits 1 when one is
#                                            behind, missing or unverified
#   ./scripts/check-tags.sh --min-age DAYS   a newer release counts only once it
#                                            was published DAYS days ago or more.
#                                            A pin whose newer releases are all
#                                            younger is reported as waiting
#   ./scripts/check-tags.sh --json           one JSON document on stdout and
#                                            nothing else, exiting 0 unless the
#                                            options are wrong or it fails
#
# The two options combine: the Pi's admin dashboard runs each directory's
# copy as --json --min-age 3 and merges the documents (AGENTS.md section 6).
# A release is dated by when it was published: on Docker Hub, the tag's last
# push, from the tag listing. On GHCR, the OCI annotation
# org.opencontainers.image.created on the index or its manifests, else the
# image config's creation time. For a plugin, its GitHub release. One that
# cannot be dated is never reported as an update.
#
# Adapted from the gateway's scripts/check-tags.sh, with five differences:
# the platform asserted is linux/amd64, which the VM is. GHCR tag lists are
# paged, because the linuxserver repositories hold more than 6000 tags and a
# single page would report a stale pin as current. On linuxserver, a candidate
# in another shape is a build tag ending -ls<N>, and one in the pin's shape a
# release that has such a build tag. A candidate on GHCR, in the pin's shape or
# another, counts only once its image is dated newer than the pin's, and HELD
# below is this stack's own. A registry that could not be asked is counted,
# not passed over.
#
# A '!' marks a candidate whose leading version component differs from the
# pin. Those are not drop-in: read the upstream release notes first.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
command -v python3 >/dev/null || { echo "python3 is required." >&2; exit 1; }

json=false min_age=0
while (( $# > 0 )); do
  case "$1" in
    --json) json=true ;;
    --min-age)
      [[ "${2:-}" =~ ^[0-9]+$ ]] || { echo "usage: $0 [--json] [--min-age DAYS], DAYS a whole number" >&2; exit 2; }
      min_age="$2"
      shift ;;
    *) echo "usage: $0 [--json] [--min-age DAYS]" >&2; exit 2 ;;
  esac
  shift
done

# The smoke test's probe is named in no stack file, so its pin is read from
# the line scripts/smoke.sh keeps it on, as apps/ reads its own. Without that
# line, the probe is reported as unverified rather than left out unseen.
probe="$(sed -n 's/^PROBE=//p' scripts/smoke.sh 2>/dev/null)"
# shellcheck disable=SC2016  # the name itself, printed as a pin it cannot check
[[ -n "${probe}" ]] || probe='${PROBE}, no longer in scripts/smoke.sh'
# An image built here (images/, media-<service>:<tag> in its stack) is
# checked by the release its Dockerfile's upstream stage builds from, which
# validate.sh holds its tag to, and by any other stage it takes from a
# registry, Valkey's among them.
{
  grep -rhE '^[[:space:]]+image:[[:space:]]*' stacks/*.yaml |
    sed -E 's/^[[:space:]]+image:[[:space:]]*//; s/[[:space:]]+(#.*)?$//' |
    grep -vE '^media-[a-z0-9-]+:'
  sed -nE 's#^FROM[[:space:]]+((docker\.io|ghcr\.io)/[^[:space:]]+)[[:space:]]+AS[[:space:]]+[a-z0-9-]+[[:space:]]*$#\1#p' images/*/Dockerfile 2>/dev/null
  printf '%s\n' "${probe}"
} |
  sort -u |
python3 -c '
import datetime, json, re, sys, urllib.error, urllib.request

TIMEOUT = 25
# The options, as the shell above read them.
JSON = sys.argv[1] == "true"
MIN_AGE = int(sys.argv[2])
NOW = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
CREATED = "org.opencontainers.image.created"

# Pins held on purpose, each within a release line: a candidate in it is
# reported like any other, and one beyond it is shown and not counted, as
# personal/ holds its pins and renovate.json5 its majors. The reason is also
# beside the pin in its stack file and in AGENTS.md section 5.
HELD = {
    "docker.io/library/postgres": ("19.", "a major moves once its data is carried to a new cluster, not with a tag"),
    "docker.io/santiagosayshey/profilarr": ("v1.", "V2 is published but upstream calls it a closed beta"),
}

# What else must move with a pin, said beside it when it is behind.
WITH = {
    "ghcr.io/homarr-labs/homarr": "move the media-homarr tag in stacks/dashboard.yaml with it, and fetch in"
                                  " images/homarr/Dockerfile the icon of any integration the boards gain",
    "ghcr.io/haveagitgat/tdarr": "move the media-tdarr tag in stacks/automation.yaml with it, and fetch in"
                                 " images/tdarr/Dockerfile the Monaco release its page asks for",
    "ghcr.io/linuxserver/bazarr": "move the media-bazarr tag in stacks/vpn.yaml with it",
    "ghcr.io/dispatcharr/dispatcharr": "move both of its pins in stacks/vpn.yaml together, and read docker/entrypoint.celery.sh"
                                       " and docker/uwsgi.modular.ini at the new tag for a change to what"
                                       " stacks/vpn.yaml gives them",
    "ghcr.io/flaresolverr/flaresolverr": "move the media-flaresolverr tag in stacks/vpn.yaml with it",
    "ghcr.io/lklynet/aurral": "move the media-aurral tag in stacks/library.yaml with it, and read the notes of"
                              " the release for a change to the settings, the onboarding or the Lidarr plugin API"
                              " that scripts/aurral.sh drives",
    "ghcr.io/advplyr/audiobookshelf": "move the media-audiobookshelf tag in stacks/library.yaml with it, build"
                                      " images/audiobookshelf, whose bake-base-path.mjs runs the client rewrite"
                                      " of the release itself, and read the notes of the release for a change to"
                                      " the sign-in settings, /init or the library API that"
                                      " scripts/audiobookshelf.sh drives",
}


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


# When each tag the Docker Hub listing returned was last pushed, as it says.
HUB_DATES = {}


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
            HUB_DATES[repo, r["name"]] = r.get("tag_last_pushed") or r.get("last_updated") or ""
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


GHCR_DATES = {}


def ghcr_dates(repo, tag):
    """When the linux/amd64 image of a tag was built, from its config blob, and
    when it was published: the OCI annotation org.opencontainers.image.created
    on the index, the amd64 entry or its manifest, where one is set, else that
    build time. Each tag is asked once."""
    if (repo, tag) not in GHCR_DATES:
        auth = {"Authorization": "Bearer " + ghcr_token(repo)}
        accept = ", ".join(("application/vnd.oci.image.index.v1+json",
                            "application/vnd.docker.distribution.manifest.list.v2+json",
                            "application/vnd.oci.image.manifest.v1+json",
                            "application/vnd.docker.distribution.manifest.v2+json"))
        man = fetch("https://ghcr.io/v2/%s/manifests/%s" % (repo, tag), dict(auth, Accept=accept))
        stamp, built = (man.get("annotations") or {}).get(CREATED, ""), ""
        amd64 = [m for m in man.get("manifests", [])
                 if m.get("platform", {}).get("architecture") == "amd64" and m.get("platform", {}).get("os") == "linux"]
        if amd64 or "manifests" not in man:
            if amd64:
                stamp = stamp or (amd64[0].get("annotations") or {}).get(CREATED, "")
                man = fetch("https://ghcr.io/v2/%s/manifests/%s" % (repo, amd64[0]["digest"]), dict(auth, Accept=accept))
                stamp = stamp or (man.get("annotations") or {}).get(CREATED, "")
            built = fetch("https://ghcr.io/v2/%s/blobs/%s" % (repo, man["config"]["digest"]), auth).get("created", "")
        GHCR_DATES[repo, tag] = (built, stamp or built)
    return GHCR_DATES[repo, tag]


def ghcr_created(repo, tag):
    """When the linux/amd64 image of a tag was built, from its config blob."""
    return ghcr_dates(repo, tag)[0]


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
    pin is an alias that moves with its line, and names a release only once
    the line has one, as many parts long and no pre-release: personal/
    found valkey/valkey 9.2-alpine to be 9.2.0-rc1-alpine, digest for digest,
    on 2026-10-10, when 9.2 had no release."""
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


def target(release):
    """The targetAbi of a plugin release as Jellyfin compares it with its own
    version: as four components, the missing ones 0."""
    return (tuple(int(x) for x in str(release.get("targetAbi", "0.0.0")).split(".")) + (0, 0, 0))[:4]


def when(stamp):
    """A registry or GitHub timestamp, as a time in UTC to the second."""
    m = re.match(r"(\d{4})-(\d\d)-(\d\d)[T ](\d\d):(\d\d):(\d\d)(?:\.\d+)?(Z|[+-]\d\d:?\d\d)?$", stamp or "")
    if not m:
        raise ValueError("no date in %r" % (stamp,))
    t = datetime.datetime(*(int(x) for x in m.groups()[:6]), tzinfo=datetime.timezone.utc)
    zone = m.group(7) or "Z"
    if zone != "Z":
        t -= (1 if zone[0] == "+" else -1) * datetime.timedelta(hours=int(zone[1:3]), minutes=int(zone[-2:]))
    return t


def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M:%SZ") if t else None


def days(t):
    return (NOW - t).total_seconds() / 86400


def settle(cands, date):
    """With --min-age, the newest of cands, which run newest first, published
    MIN_AGE days ago or more: ("update", it, its date). When none of the first
    ten is, ("waiting", the newest, its date). date(c) gives the publication
    date, or None for a candidate that is no release. One that cannot be read
    ends the walk, as the pin cannot then be judged."""
    first = None
    for c in cands[:10]:
        try:
            stamp = date(c)
            t = None if stamp is None else when(stamp)
        except Exception as exc:                          # noqa: BLE001 - reported as unverified
            raise LookupError("could not date %s: %s" % (c, exc)) from exc
        if t is None:
            continue
        first = first or (c, t)
        if days(t) >= MIN_AGE:
            return "update", c, t
    if first is None:
        raise LookupError("none of %s could be dated as a release" % ", ".join(cands[:10]))
    return ("waiting",) + first


pins = []


def emit(line, name, ref, pin, status, candidate=None, published=None, major=False, note=""):
    """One pin: its line in text mode, its object in the JSON document."""
    if not JSON:
        print(line)
    pins.append({"name": name, "ref": ref, "pin": pin, "status": status, "candidate": candidate,
                 "published": iso(published), "major": major, "note": note})


def stamped(candidate, t):
    """A candidate as an update line names it: with --min-age, with its date."""
    return "%s (published %s)" % (candidate, t.date().isoformat()) if MIN_AGE and t else candidate


def waiting(subject, candidate, t):
    return "  .. %-52s waiting: %s, published %s, %.1f days ago, under --min-age %d" % (
        subject, candidate, t.date().isoformat(), days(t), MIN_AGE)


def parts(image):
    """The short name of an image as written, and its tag or digest."""
    path, _, digest = image.partition("@")
    short, _, tag = path.rpartition("/")[2].partition(":")
    return short, digest or tag


behind = waits = 0
for image in (l.strip() for l in sys.stdin):
    if not image:
        continue
    image, _, digest = image.partition("@")
    short, pin_as_written = parts(image)
    if "${" in image or "@" in image:
        emit("  ?  %-52s not a plain tag, so not checked" % image, short, image, pin_as_written, "unverified",
             note="not a plain tag, so not checked")
        behind += 1
        continue
    registry, _, rest = image.partition("/")
    repo, _, tag = rest.rpartition(":")
    name = registry + "/" + repo
    try:
        tags = ghcr_tags(repo) if registry == "ghcr.io" else hub_tags(repo, literal(tag))
        present = tag in tags or (registry == "docker.io" and hub_has(repo, tag))
        archs = platforms(registry, repo, tag) if present else set()
    except Exception as exc:
        emit("  ?  %-52s could not query: %s" % (image, exc), short, image, tag, "unverified",
             note="could not query: %s" % exc)
        behind += 1
        continue
    if not present:
        emit("  !! %-52s pinned tag does not exist upstream" % image, short, image, tag, "unverified",
             note="pinned tag does not exist upstream")
        behind += 1
        continue
    if "amd64" not in archs:
        what = "publishes no linux/amd64 image (%s)" % (",".join(sorted(archs)) or "none")
        emit("  !! %-52s %s" % (image, what), short, image, tag, "unverified", note=what)
        behind += 1
        continue
    rx = shape(tag)
    candidates = {t for t in tags if rx.fullmatch(t)}
    # linuxserver keeps years-old tags of the same shape (jellyfin 2021.12.16,
    # lidarr 8.1.2135, qbittorrent 20.04.1), and every live release of theirs
    # also carries build tags ending -ls<N>. A candidate without one is a relic.
    if repo.startswith("linuxserver/"):
        built = [t for t in tags if re.search(r"-ls\d+$", t)]
        candidates = {c for c in candidates
                      if any(re.match(r"^v?%s[^0-9]" % re.escape(release(c)), b) for b in built)}
    newer = sorted((c for c in candidates if version(c) > version(tag)), key=version, reverse=True)
    # A tag-shape change upstream (jellyfin 10.11.11 -> 12.1ubu2604-ls51, a v
    # prefix gained or dropped) leaves nothing newer in the shape of the pin,
    # and "current" would be reported for ever. The gateway compares leading
    # versions across shapes. Here, on linuxserver, only build tags, since its
    # relics in other shapes (2021.12.16, 20.04.1) carry none. Those that do
    # (qbittorrent 14.3.8.99202110081405-...-ls157) fail the dating below,
    # which is why these are not capped at ten. As in the gateway, the
    # leading version orders them, so the digits of a suffix (ubu2604) never
    # outrank a third component. The build breaks a tie. A pin of two
    # components (jellyfin version-12.4ubu2604) still sees a third, 12.4.1, as
    # newer. A tag naming only a line, fewer components than the pin, counts
    # once that line holds a release, since until then it can be a release
    # candidate under another name. sonarr 5.14-2.0.0.5344-ls15, a build of
    # 2021 that the dating once turned away, is now passed over here.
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
        # A newer version must also be a newer image. Relics that survive the
        # filter above, qbittorrent 14.3.9 built in 2021 among them, fail this.
        try:
            newest = newest_built(repo, tag, newer[:10]) if newer else tag
            if newest == tag and cross:
                newest, how = newest_built(repo, tag, cross), "newer in another tag shape"
        except Exception as exc:
            emit("  ?  %-52s could not date the candidates: %s" % (image, exc), short, image, tag, "unverified",
                 note="could not date the candidates: %s" % exc)
            behind += 1
            continue
    elif newer:
        newest = newer[0]
    elif cross:
        newest, how = cross[0], "newer in another tag shape"
    # Each candidate above was judged newer already, one in another shape by
    # its leading version, which every run of digits would misjudge against a
    # pin whose suffix has them: 12.4.1ubu2604-ls61 against version-12.4ubu2604.
    if newest == tag and beyond:
        top = max(beyond, key=lambda t: (lead(t) or (), version(t)))
        # A hold keeps the version, not the bytes. A tag rebuilt under it is
        # the weekly digest refresh, as it is for any other pin.
        try:
            moved = rebuilt(registry, repo, tag, digest)
        except Exception as exc:                          # noqa: BLE001 - report, count
            emit("  ?  %-52s could not read the digest its tag names: %s" % (image, exc), short, image, tag,
                 "unverified", note="could not read the digest its tag names: %s" % exc)
            behind += 1
            continue
        if moved:
            emit("  ~> %-52s rebuilt, held in %sx: the tag names %s now, not %s"
                 % (image, line_of, moved[:19], digest[:19]), short, image, tag, "rebuilt", tag,
                 note="the tag now names %s, and %s" % (moved, why))
            behind += 1
            continue
        emit("  -- %-52s current in %sx, held there: %s (newest %s)" % (image, line_of, why, top), short, image,
             tag, "held", top, None, version(top)[:1] != version(tag)[:1],
             "%s (newest beyond the %sx line: %s)" % (why, line_of, top))
        continue
    if newest == tag:
        try:
            moved = rebuilt(registry, repo, tag, digest)
        except Exception as exc:                          # noqa: BLE001 - report, count
            emit("  ?  %-52s could not read the digest its tag names: %s" % (image, exc), short, image, tag,
                 "unverified", note="could not read the digest its tag names: %s" % exc)
            behind += 1
            continue
        if moved:
            emit("  ~> %-52s rebuilt: the tag names %s now, not %s" % (image, moved[:19], digest[:19]), short,
                 image, tag, "rebuilt", tag, note="the tag now names %s" % moved)
            behind += 1
        else:
            emit("  ok %-52s current" % image, short, image, tag, "current")
        continue
    # The candidates newest first, from the one judged above: on GHCR among
    # those it was judged against, each dated by its own image, and a relic
    # built before the pin passed over. On Docker Hub, by the listing.
    if registry == "ghcr.io":
        pool, pinned_at = (newer[:10] if how == "newer" else cross), ghcr_created(repo, tag)
        date = lambda c: ghcr_dates(repo, c)[1] if ghcr_created(repo, c) > pinned_at else None
        known = GHCR_DATES.get((repo, newest), ("", ""))[1]
    else:
        pool = newer if how == "newer" else cross
        date = lambda c: HUB_DATES.get((repo, c), "")
        known = HUB_DATES.get((repo, newest), "")
    pool = pool[pool.index(newest):]
    try:
        known = when(known) if known else None
    except ValueError:
        known = None
    major = version(newest)[:1] != version(tag)[:1]
    if not MIN_AGE:
        emit(" %s-> %-52s %s: %s%s" % ("!" if major else " ", image, how, newest, ", " + WITH[name] if name in WITH else ""),
             short, image, tag, "update", newest, known, major, WITH.get(name, ""))
        behind += 1
        continue
    try:
        status, candidate, t = settle(pool, date)
    except Exception as exc:                              # noqa: BLE001 - report, count
        emit("  ?  %-52s %s" % (image, exc), short, image, tag, "unverified", note=str(exc))
        behind += 1
        continue
    major = version(candidate)[:1] != version(tag)[:1]
    if status == "waiting":
        emit(waiting(image, candidate, t), short, image, tag, "waiting", candidate, t, major,
             "%s is %.1f days old, under --min-age %d" % (candidate, days(t), MIN_AGE))
        waits += 1
    else:
        emit(" %s-> %-52s %s: %s%s" % ("!" if major else " ", image, how, stamped(candidate, t),
                                         ", " + WITH[name] if name in WITH else ""),
             short, image, tag, "update", candidate, t, major, WITH.get(name, ""))
        behind += 1

# The one pin that is not an image: the SSO plugin for Jellyfin, whose version
# and hash sit in scripts/jellyfin-sso.sh. Jellyfin loads a plugin whose
# targetAbi is no newer than its own version, compared in all four components,
# 12.4.0.0 for 12.4 (PluginManager.cs L755 at v12.4, LoadManifest). Only a
# release it can load is a candidate: one built for its release line, or,
# while none is, for the line the pinned build targets, as 4.0.0.4 for 10.11
# runs on 12.4 (AGENTS.md section 8).
def jellyfin():
    """The pinned Jellyfin release in four components, and its release line:
    major.minor for 10.x, the major alone from 12, whose plugins target x.0."""
    m = re.search(r"linuxserver/jellyfin:(?:version-)?(\d+)\.(\d+)(?:\.(\d+))?(?![\d.])",
                  open("stacks/library.yaml").read())
    server = (tuple(int(x or 0) for x in m.groups()) + (0,))[:4]
    return server, line(server)


def line(v):
    return v[:1] if v[0] >= 12 else v[:2]


def vkey(v):
    return tuple(int(x) for x in v.split("."))


RELEASES = {}


def github_date(url):
    """When GitHub published the release a plugin build is downloaded from:
    the release whose tag the download names, or that carries it."""
    m = re.match(r"https://github\.com/([^/]+/[^/]+)/releases/download/(.+)/[^/]+$", url or "")
    if not m:
        raise LookupError("%s is not a GitHub release download" % url)
    repo, tag = m.groups()
    if repo not in RELEASES:
        RELEASES[repo] = fetch("https://api.github.com/repos/%s/releases?per_page=100" % repo,
                               {"Accept": "application/vnd.github+json"})
    for rel in RELEASES[repo]:
        if rel.get("tag_name") == tag or any(a.get("browser_download_url") == url for a in rel.get("assets") or []):
            return rel.get("published_at") or ""
    raise LookupError("GitHub lists no release %s of %s" % (tag, repo))


def report_plugin(label, short, pinned, found, builds, move):
    """Reports a plugin pin, from the versions found that the pinned Jellyfin
    loads, and the manifest entry of each (builds), for its download."""
    global behind, waits
    subject = "%s %s" % (label, pinned)
    newest = max(found, key=vkey)
    if newest == pinned:
        emit("  ok %-52s current" % subject, short, label, pinned, "current")
        return
    newer = sorted({v for v in found if vkey(v) > vkey(pinned)}, key=vkey, reverse=True) or [newest]
    major = newest.split(".")[0] != pinned.split(".")[0]
    if not MIN_AGE:
        emit("  -> %-52s newer: %s, so %s" % (subject, newest, move), short, label, pinned, "update", newest, None, major)
        behind += 1
        return
    try:
        status, candidate, t = settle(newer, lambda v: github_date(builds[v].get("sourceUrl")))
    except Exception as exc:                              # noqa: BLE001 - report, count
        emit("  ?  %-52s %s" % (subject, exc), short, label, pinned, "unverified", note=str(exc))
        behind += 1
        return
    major = candidate.split(".")[0] != pinned.split(".")[0]
    if status == "waiting":
        emit(waiting(subject, candidate, t), short, label, pinned, "waiting", candidate, t, major,
             "%s is %.1f days old, under --min-age %d" % (candidate, days(t), MIN_AGE))
        waits += 1
    else:
        emit("  -> %-52s newer: %s, so %s" % (subject, stamped(candidate, t), move), short, label, pinned, "update",
             candidate, t, major)
        behind += 1


label, pinned = "jellyfin-plugin-sso (scripts/jellyfin-sso.sh)", None
try:
    pinned = re.search(r"(?m)^SSO_VERSION=(\S+)$", open("scripts/jellyfin-sso.sh").read()).group(1)
    server, own = jellyfin()
    manifest = fetch("https://raw.githubusercontent.com/9p4/jellyfin-plugin-sso/manifest-release/manifest.json")
    loads = [v for plugin in manifest for v in plugin["versions"] if target(v) <= server]
    pinned_line = next((line(target(v)) for v in loads if v["version"] == pinned), None)
    if pinned_line is None:
        raise LookupError("the manifest lists no %s that the pinned Jellyfin loads" % pinned)
    found = [v["version"] for v in loads if line(target(v)) == own] or \
            [v["version"] for v in loads if line(target(v)) == pinned_line]
    report_plugin(label, "jellyfin-plugin-sso", pinned, found, {v["version"]: v for v in loads},
           "move SSO_VERSION, SSO_SHA256 and SSO_ASSEMBLIES together")
except Exception as exc:                                  # noqa: BLE001 - report, count
    emit("  ?  %-52s could not query: %s" % (label, exc), "jellyfin-plugin-sso", label, pinned, "unverified",
         note="could not query: %s" % exc)
    behind += 1

# Intro Skipper publishes a manifest per Jellyfin release line: 10.11/ for
# 10.11, and 12.0/ for every 12.x. Only a build the pinned Jellyfin can load is
# a candidate: its line, and a target no newer than the image.
label, pinned = "intro-skipper (scripts/jellyfin-plugins.sh)", None
try:
    script = open("scripts/jellyfin-plugins.sh").read()
    pinned = re.search(r"(?m)^INTRO_SKIPPER_VERSION=(\S+)$", script).group(1)
    guid = re.search(r"(?m)^INTRO_SKIPPER_GUID=(\S+)$", script).group(1)
    server, own = jellyfin()
    manifest = fetch("https://raw.githubusercontent.com/intro-skipper/manifest/main/%s/manifest.json"
                     % ".".join(str(x) for x in (own + (0,))[:2]))
    builds = {v["version"]: v for plugin in manifest if plugin.get("guid") == guid for v in plugin["versions"]
              if line(target(v)) == own and target(v) <= server}
    report_plugin(label, "intro-skipper", pinned, list(builds), builds,
           "move INTRO_SKIPPER_VERSION, INTRO_SKIPPER_SHA256, INTRO_SKIPPER_ASSEMBLIES and INTRO_SKIPPER_ABI together")
except Exception as exc:                                  # noqa: BLE001 - report, count
    emit("  ?  %-52s could not query: %s" % (label, exc), "intro-skipper", label, pinned, "unverified",
         note="could not query: %s" % exc)
    behind += 1

# Chromium in images/flaresolverr is the newest the Debian security archive
# holds at build, and no older than CHROMIUM_FLOOR, which is among the image
# inputs: a newer Chromium in the archive is a rebuild that waits for the
# floor to move. The archive dates no package, so one is dated by when its
# file was written there. renovate.json5 says why Renovate does not ask.
label, pinned = "chromium (images/flaresolverr/Dockerfile)", None
try:
    import email.utils, lzma
    pinned = re.search(r"(?m)^ARG CHROMIUM_FLOOR=(\S+)$", open("images/flaresolverr/Dockerfile").read()).group(1)
    codename = {"12": "bookworm", "13": "trixie"}[re.search(r"~deb(\d+)u\d+$", pinned).group(1)]
    archive = "https://deb.debian.org/debian-security/"
    with urllib.request.urlopen(archive + "dists/%s-security/main/binary-amd64/Packages.xz" % codename,
                                timeout=TIMEOUT) as resp:
        # Bounded, as the Debian security index is some 2 MB once expanded: a
        # stream that would expand past 64 MiB is a broken or hostile one.
        unxz = lzma.LZMADecompressor()
        index = unxz.decompress(resp.read(16 * 1048576), max_length=64 * 1048576)
        if not unxz.eof:
            raise LookupError("the Debian security index did not end within 64 MiB")
        index = index.decode("utf-8", "replace")
    stanza = next((s for s in index.split("\n\n") if re.search(r"(?m)^Package: chromium$", s)), None)
    if stanza is None:
        raise LookupError("Debian %s-security lists no chromium" % codename)
    current = re.search(r"(?m)^Version: (\S+)$", stanza).group(1)
    filename = re.search(r"(?m)^Filename: (\S+)$", stanza).group(1)

    def debian_date(_):
        head = urllib.request.Request(archive + filename, method="HEAD")
        with urllib.request.urlopen(head, timeout=TIMEOUT) as resp:
            return iso(email.utils.parsedate_to_datetime(resp.headers["Last-Modified"]))

    subject = "%s %s" % (label, pinned)
    move = "move CHROMIUM_FLOOR to it, which rebuilds the image, and run a solve"
    if current == pinned:
        emit("  ok %-52s current" % subject, "chromium", label, pinned, "current")
    elif not MIN_AGE:
        emit("  -> %-52s newer: %s, so %s" % (subject, current, move), "chromium", label, pinned, "update", current)
        behind += 1
    else:
        status, candidate, t = settle([current], debian_date)
        if status == "waiting":
            emit(waiting(subject, candidate, t), "chromium", label, pinned, "waiting", candidate, t, False,
                 "%s is %.1f days old, under --min-age %d" % (candidate, days(t), MIN_AGE))
            waits += 1
        else:
            emit("  -> %-52s newer: %s, so %s" % (subject, stamped(candidate, t), move), "chromium", label, pinned,
                 "update", candidate, t)
            behind += 1
except Exception as exc:                                  # noqa: BLE001 - report, count
    emit("  ?  %-52s could not query: %s" % (label, exc), "chromium", label, pinned, "unverified",
         note="could not query: %s" % exc)
    behind += 1

if JSON:
    print(json.dumps({"repo": "media", "checked": iso(NOW), "min_age_days": MIN_AGE, "pins": pins},
                     indent=2))
    sys.exit(0)
print()
if waits:
    print("%d pin(s) waiting: newer, but published less than %d days ago." % (waits, MIN_AGE))
if behind:
    print("%d pin(s) behind, missing, not amd64 or unverified." % behind)
    sys.exit(1)
print("Every %spin is current or deliberately held." % ("other " if waits else ""))
' "${json}" "${min_age}"
