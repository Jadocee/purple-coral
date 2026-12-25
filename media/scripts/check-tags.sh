#!/usr/bin/env bash
# Reports which pinned images have moved on upstream: tools/tagcheck.py, which
# says how, with what is this directory's own, which is three pins that are no
# image. It takes --json and --min-age DAYS, both for the gateway's dashboard.
# Exit 1 when a pin is behind, missing, not amd64 or unverified. With --json,
# 0 whatever it reports.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
[[ -r "${ROOT}/../tools/tagcheck.py" ]] || {
  echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}
exec python3 -I -B - "$@" <<'PY'
import email.utils
import lzma
import re
import sys
sys.path.insert(0, "../tools")
import tagcheck

# Pins held on purpose, each within a release line. The reason is also beside
# the pin in its stack file and in AGENTS.md section 5.
HELD = {
    "docker.io/library/postgres": (r"^19\.", "a major moves once its data is carried to a new cluster, not with a tag"),
    "docker.io/santiagosayshey/profilarr": (r"^v1\.", "V2 is published but upstream calls it a closed beta"),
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

check = tagcheck.Check("media", "amd64", held=HELD, moves_with=WITH)
for ref in tagcheck.pins("media", also=[tagcheck.named("scripts/smoke.sh", "PROBE")]):
    check.image(ref)


def text(path):
    return open(path, encoding="utf-8").read()


def pinned(variable, path):
    """What a script or a Dockerfile holds in VARIABLE=, on a line of its own."""
    return re.search(r"(?m)^(?:ARG )?%s=(\S+)$" % variable, text(path)).group(1)


def report(name, path, pin, newer, published, move):
    """A pin that is no image. newer holds its newer releases, newest first."""
    label = "%s (%s)" % (name, path)
    if newer:
        check.newer("%s %s" % (label, pin), name, label, pin, newer, published,
                    lambda v: v.split(".")[0] != pin.split(".")[0], move=move)
    else:
        check.told("ok", "%s %s" % (label, pin), "current", name, label, pin, "current")


# Jellyfin's plugins, whose versions and hashes sit in the scripts that install
# them. Jellyfin loads a plugin whose targetAbi is no newer than its own
# version, compared in all four components, 12.4.0.0 for 12.4
# (PluginManager.cs L755 at v12.4, LoadManifest). Only a release it can load is
# a candidate, and only one built for its release line: major.minor for 10.x,
# the major alone from 12, whose plugins target x.0.
def target(release):
    return (tuple(int(x) for x in str(release.get("targetAbi", "0.0.0")).split(".")) + (0, 0, 0))[:4]


def line(v):
    return v[:1] if v[0] >= 12 else v[:2]


def server():
    m = re.search(r"linuxserver/jellyfin:(?:version-)?(\d+)\.(\d+)(?:\.(\d+))?(?![\d.])", text("stacks/library.yaml"))
    return (tuple(int(x or 0) for x in m.groups()) + (0,))[:4]


RELEASES = {}


def github_date(url):
    """When GitHub published the release a plugin build is downloaded from:
    the release whose tag the download names, or that carries it."""
    m = re.match(r"https://github\.com/([^/]+/[^/]+)/releases/download/(.+)/[^/]+$", url or "")
    if not m:
        raise LookupError("%s is not a GitHub release download" % url)
    repo, tag = m.groups()
    if repo not in RELEASES:
        RELEASES[repo] = tagcheck.fetch("https://api.github.com/repos/%s/releases?per_page=100" % repo,
                                        {"Accept": "application/vnd.github+json"})
    for rel in RELEASES[repo]:
        if rel.get("tag_name") == tag or any(a.get("browser_download_url") == url for a in rel.get("assets") or []):
            return tagcheck.stamp(rel.get("published_at"))
    raise LookupError("GitHub lists no release %s of %s" % (tag, repo))


def plugin(name, path, variable, manifest, move, guid=None):
    """A Jellyfin plugin pin against the manifest its author publishes, or for
    the plugin of that GUID in it. While none is built for the pinned
    Jellyfin's line, the line the pinned build targets stands: 4.0.0.4 for
    10.11 runs on 12.4 (AGENTS.md section 8)."""
    pin = None
    try:
        pin, now = pinned(variable, path), server()
        builds = {v["version"]: v for p in tagcheck.fetch(manifest % ".".join(str(x) for x in (line(now) + (0,))[:2])
                                                          if "%s" in manifest else manifest)
                  if guid is None or p.get("guid") == guid for v in p["versions"] if target(v) <= now}
        if pin not in builds:
            raise LookupError("the manifest lists no %s that the pinned Jellyfin loads" % pin)
        found = [v for v in builds if line(target(builds[v])) == line(now)] or \
                [v for v in builds if line(target(builds[v])) == line(target(builds[pin]))]
        newer = sorted((v for v in found if tagcheck.version(v) > tagcheck.version(pin)), key=tagcheck.version, reverse=True)
        report(name, path, pin, newer, lambda v: github_date(builds[v].get("sourceUrl")), move)
    except Exception as exc:                              # noqa: BLE001 - report, count
        check.unverified("%s (%s)" % (name, path), name, path, pin, "could not query: %s" % exc)


plugin("jellyfin-plugin-sso", "scripts/jellyfin-sso.sh", "SSO_VERSION",
       "https://raw.githubusercontent.com/9p4/jellyfin-plugin-sso/manifest-release/manifest.json",
       "move SSO_VERSION, SSO_SHA256 and SSO_ASSEMBLIES together")
# Intro Skipper publishes a manifest per release line: 10.11/, and 12.0/ for
# every 12.x.
plugin("intro-skipper", "scripts/jellyfin-plugins.sh", "INTRO_SKIPPER_VERSION",
       "https://raw.githubusercontent.com/intro-skipper/manifest/main/%s/manifest.json",
       "move INTRO_SKIPPER_VERSION, INTRO_SKIPPER_SHA256, INTRO_SKIPPER_ASSEMBLIES and INTRO_SKIPPER_ABI together",
       pinned("INTRO_SKIPPER_GUID", "scripts/jellyfin-plugins.sh"))


# Chromium in images/flaresolverr is the newest the Debian security archive
# holds at build, and no older than CHROMIUM_FLOOR, which is among the image
# inputs: a newer Chromium in the archive is a rebuild that waits for the
# floor to move. The archive dates no package, so one is dated by when its
# file was written there. renovate.json5 says why Renovate does not ask.
def chromium(path="images/flaresolverr/Dockerfile", archive="https://deb.debian.org/debian-security/"):
    pin = None
    try:
        pin = pinned("CHROMIUM_FLOOR", path)
        codename = {"12": "bookworm", "13": "trixie"}[re.search(r"~deb(\d+)u\d+$", pin).group(1)]
        with tagcheck.urllib.request.urlopen(archive + "dists/%s-security/main/binary-amd64/Packages.xz" % codename,
                                             timeout=tagcheck.TIMEOUT) as resp:
            # Bounded, as the index is some 2 MB once expanded: a stream that
            # would expand past 64 MiB is a broken or hostile one.
            unxz = lzma.LZMADecompressor()
            index = unxz.decompress(resp.read(16 * 1048576), max_length=64 * 1048576).decode("utf-8", "replace")
            if not unxz.eof:
                raise LookupError("the Debian security index did not end within 64 MiB")
        stanza = next((s for s in index.split("\n\n") if re.search(r"(?m)^Package: chromium$", s)), None)
        if stanza is None:
            raise LookupError("Debian %s-security lists no chromium" % codename)
        current, filename = (re.search(r"(?m)^%s: (\S+)$" % key, stanza).group(1) for key in ("Version", "Filename"))

        def written(_):
            head = tagcheck.fetch(archive + filename, method="HEAD")
            return email.utils.parsedate_to_datetime(head["Last-Modified"])
        report("chromium", path, pin, [current] if current != pin else [], written,
               "move CHROMIUM_FLOOR to it, which rebuilds the image, and run a solve")
    except Exception as exc:                              # noqa: BLE001 - report, count
        check.unverified("chromium (%s)" % path, "chromium", path, pin, "could not query: %s" % exc)


chromium()
sys.exit(check.finish())
PY
