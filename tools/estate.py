#!/usr/bin/env python3
"""Checks across the estate's six directories, from the files themselves.

    tools/estate.py facts [--write]   docs/facts.md, the images each directory
                                      pins and builds and the packages each
                                      host runs, and renovate/estate-images.txt,
                                      the images the Renovate VM scans each
                                      week. Without --write, fail when either
                                      committed file differs
    tools/estate.py citations         fail an image reference, or a version
                                      beside an image's name, on a page of
                                      current state that is not its pin
    tools/estate.py links             fail a relative link to nothing
    tools/estate.py operator          fail a page, a comment or a message that
                                      has sudo run setup.sh, or a make target
                                      that does, which are the operator's
    tools/estate.py typography        fail an em dash, a semicolon or a spaced
                                      dash in a page's prose or a diagram's
                                      labels, records and history aside, an
                                      em dash in any other file, and a
                                      semicolon or a spaced dash in a
                                      comment, a docstring or a message
    tools/estate.py parity            fail a file kept in several directories
                                      whose copies no longer match, a link to
                                      a script in tools/ that is not one, a
                                      host's input chain that does not end as
                                      every other's, or a .env.example whose
                                      DOMAIN is not example.com
    tools/estate.py postgres          fail a Postgres that does not start
                                      through start.sh with its share of the
                                      host's memory, or whose health is not
                                      asked over TCP, or a host whose shares
                                      add up past half of its memory
    tools/estate.py health            fail a health check, on any host,
                                      without a start-up check of 1 to 10
                                      seconds, run more often than every two
                                      minutes, or with nothing to end it when
                                      its server never answers
    tools/estate.py examples          fail a variable a stack names, or an
                                      OpenID client's ID or secret, with no
                                      line in its directory's .env.example
    tools/estate.py diagrams          fail a mermaid block outside the six
                                      directories that GitHub cannot render
    tools/estate.py digests           fail an image pulled, or an upstream
                                      stage, not pinned by tag and digest
    tools/estate.py packages          fail tools/host-packages.txt where
                                      host-packages.sh would refuse it, a key
                                      in tools/apt-keys/ not the one recorded
                                      here, or a host without the Podman its
                                      lib.sh runs, rootful or rootless
    tools/estate.py schedules         fail a timer a host's schedule.sh writes
                                      whose OnCalendar= names no zone, and a
                                      unit with tools/unit-sandbox.conf that
                                      runs Podman
    tools/estate.py workflows         fail a workflow that pins an action or
                                      an image short of a commit or a
                                      digest, grants more than reading at
                                      its top, runs on a fork's trigger with
                                      this repository's secrets, reads a
                                      repository variable, puts ${{ }} in a
                                      script or checks out leaving its token
                                      behind
    tools/estate.py sync-local-tags   give each image built here the tag of
                                      the release it builds from, as every
                                      validate.sh requires. Renovate runs it
                                      after moving a pin
    tools/estate.py floors [--write] [--json] [--cache DIR]
                                      Debian's floors in tools/host-packages.txt
                                      against Debian's archive, trixie, its
                                      point updates and its security suite, on
                                      both architectures the hosts run: name
                                      each floor under the archive's newest
                                      build, or with --write raise it there.
                                      Fail one the archive cannot meet. --json
                                      is the dashboard's, and --cache keeps
                                      each index to ask again only whether it
                                      changed. A Debian release after trixie
                                      is named too. It asks the network, so
                                      check does not run it
    tools/estate.py vm-image [--write]
                                      the Debian cloud image each VM is made
                                      from, gateway/scripts/proxmox-vm.sh's
                                      IMAGE_URL: its IMAGE_SHA512 against the
                                      SHA512SUMS beside it, or with --write
                                      set from it, and a newer weekly build
                                      named. Renovate runs it with --write
                                      after moving IMAGE_URL. It asks the
                                      network, so check does not run it
    tools/estate.py check             every check above but sync-local-tags,
                                      floors and vm-image, as CI runs them

Standard library only. Under GitHub Actions each failure is also printed as an
annotation on its line. A warning is printed in the log alone.
"""
import base64
import datetime
import functools
import hashlib
import importlib.util
import itertools
import json
import lzma
import os
import pathlib
import re
import shlex
import subprocess
import sys
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
DIRS = ("gateway", "standby", "media", "apps", "personal", "renovate")
FACTS = ROOT / "docs" / "facts.md"
SCAN_LIST = ROOT / "renovate" / "estate-images.txt"
# The platform each directory's host runs its images on: the Pis' arm64, the
# standby's 64-bit Raspberry Pi OS among them, and the VMs' amd64.
PLATFORMS = {"gateway": "linux/arm64", "standby": "linux/arm64", "media": "linux/amd64",
             "apps": "linux/amd64", "personal": "linux/amd64", "renovate": "linux/amd64"}
PACKAGES = ROOT / "tools" / "host-packages.txt"
APT_KEYS = ROOT / "tools" / "apt-keys"
# The primary key of each vendor's repository that tools/apt-keys/ holds, by
# its fingerprint: CrowdSec's is the one packagecloud.io/crowdsec/crowdsec/gpgkey
# served on 2026-11-07, and NVIDIA's the one
# nvidia.github.io/libnvidia-container/gpgkey served on 2026-12-10, each of
# which signs its repository's InRelease. A key file changed without this
# fails.
KEY_FINGERPRINTS = {
    "crowdsec": "6A89E3C2303A901A889971D3376ED5326E93CD0C",
    "nvidia": "C95B321B61E88C1809C4F759DDCAE044F796ECB0",
}
# What every host runs its containers with, and what Debian's podman depends
# on beside it, PyYAML for tools/quadlet.py, which reads the stacks, and what
# a rootless host adds: pasta for its networks, newuidmap and newgidmap for
# its ID ranges, and a session bus for its account's systemd
# (tools/podman.sh).
PODMAN = ("podman", "netavark", "aardvark-dns", "crun", "conmon", "catatonit", "python3-yaml",
          "golang-github-containers-common", "golang-github-containers-image", "libgpgme11t64",
          "libseccomp2", "libsqlite3-0", "libsubid5")
ROOTLESS = ("passt", "uidmap", "dbus-user-session")
DEB_VERSION = re.compile(r"(\d+:)?\d[A-Za-z0-9.+~]*(-[A-Za-z0-9.+~]+)?")
GO_VERSION = re.compile(r"v\d+\.\d+\.\d+")
GO_MODULE = re.compile(r"[a-z0-9.-]+\.[a-z]+(/[A-Za-z0-9._-]+)*")
# What the hosts' Debian packages come from: trixie as its last point release
# left it, its point updates, and its security suite, each on the two
# architectures the hosts run, the Pis' arm64 and the VMs' amd64. Raspberry
# Pi OS adds an archive of its own, which rebuilds none of these packages.
DEBIAN_SUITES = (
    ("trixie", "https://deb.debian.org/debian/dists/trixie/main/binary-%s/Packages.xz"),
    ("trixie-updates", "https://deb.debian.org/debian/dists/trixie-updates/main/binary-%s/Packages.xz"),
    ("trixie-security", "https://deb.debian.org/debian-security/dists/trixie-security/main/binary-%s/Packages.xz"),
)
# What a backports line comes from: the release's backports suite alone, whose
# pin on the hosts takes its builds over the release's.
BACKPORTS_SUITES = (
    ("trixie-backports", "https://deb.debian.org/debian/dists/trixie-backports/main/binary-%s/Packages.xz"),
)
FLOOR_SOURCES = {"debian": DEBIAN_SUITES, "backports": BACKPORTS_SUITES}
# The cloud image each VM is made from, and its sum (proxmox-vm.sh).
VM_IMAGE = re.compile(r'^IMAGE_URL="(https://cloud\.debian\.org/images/cloud/([a-z]+)/(\d{8}-\d+)/'
                      r'([A-Za-z0-9._-]+\.qcow2))"$', re.M)
VM_SUM = re.compile(r'^IMAGE_SHA512="([0-9a-f]{128})"$', re.M)
# The release the hosts run, and where Debian names its stable release. When
# the two differ, the floors say so: docs/decisions.md sets when the estate
# follows.
DEBIAN_RELEASE = DEBIAN_SUITES[0][0]
DEBIAN_STABLE = "https://deb.debian.org/debian/dists/stable/Release"
DEBIAN_ARCHES = ("amd64", "arm64")
ANNOTATE = os.environ.get("GITHUB_ACTIONS") == "true"

# Pages that record what was so on a date rather than what is so now. A
# version quoted there is evidence, not a claim about the pin.
HISTORY = re.compile(r"(^|/)(records|decisions|gaps|failure-modes)\.md$|/docs/plans/")
# A line on a page of current state may quote another version on purpose: an
# example of a pin that never existed, or the version a test ran against. It
# says so with this marker.
NOT_A_PIN = "<!-- not a pin -->"

problems = []
warnings = []


def tracked(pattern="*"):
    out = subprocess.run(["git", "-C", str(ROOT), "ls-files", "-z", "--cached", "--others",
                          "--exclude-standard", pattern], capture_output=True, text=True, check=True).stdout
    return sorted(p for p in out.split("\0") if p and (ROOT / p).is_file())


def report(kind, path, line, message):
    (problems if kind == "error" else warnings).append("%s:%d: %s" % (path, line, message))
    if ANNOTATE and kind == "error":
        print("::error file=%s,line=%d::%s" % (path, line, message.replace("\n", " ")))


def split_ref(ref):
    """name, tag, digest of an image reference. Tag or digest may be empty."""
    digest = ""
    if "@" in ref:
        ref, digest = ref.split("@", 1)
    name, tag = ref, ""
    if ":" in ref.rsplit("/", 1)[-1]:
        name, tag = ref.rsplit(":", 1)
    return name, tag, digest


def compose_files(d):
    files = [ROOT / d / "compose.yaml"] + sorted((ROOT / d / "stacks").glob("*.yaml"))
    return [f for f in files if f.is_file()]


def example_values(d):
    path = ROOT / d / ".env.example"
    text = path.read_text(encoding="utf-8") if path.is_file() else ""
    return dict(re.findall(r"(?m)^([A-Za-z_][A-Za-z0-9_]*)=(.*)$", text))


def interpolate(value, env):
    """value with each ${VAR}, ${VAR:-default} or ${VAR:?message} as .env.example sets it."""
    def sub(m):
        var, op, rest = m.group(1), m.group(2) or "", m.group(3) or ""
        if env.get(var):
            return env[var]
        return rest if op in (":-", "-") else m.group(0)
    return re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)(?:(:?[-?])([^}]*))?\}", sub, value)


def services(d):
    """Each service of directory d: name, image, context, profiles, file, line."""
    out = []
    env = example_values(d)
    for f in compose_files(d):
        inside, svc = False, None
        # Top-level x- blocks a service merges with <<: *name, and the image
        # each sets, at its line, since a pin there is every merging service's.
        anchors, anchor = {}, None
        lines = f.read_text(encoding="utf-8").split("\n")
        for n, line in enumerate(lines, 1):
            m = re.match(r"^x-[A-Za-z0-9_-]+:\s*&([A-Za-z0-9_-]+)\s*$", line)
            if m:
                anchor = m.group(1)
                continue
            if anchor and re.match(r"^\S", line):
                anchor = None
            if anchor:
                m = re.match(r"^  image:\s*(.+?)\s*(?:\s#.*)?$", line)
                if m:
                    anchors.setdefault(anchor, {})["image"] = (interpolate(m.group(1).strip("'\""), env), n)
                m = re.match(r"^  profiles:\s*\[([^\]]*)\]", line)
                if m:
                    anchors.setdefault(anchor, {})["profiles"] = [
                        p.strip().strip("'\"") for p in m.group(1).split(",") if p.strip()]
                continue
            if re.match(r"^services:\s*$", line):
                inside = True
                continue
            if inside and re.match(r"^\S", line):
                inside, svc = False, None
            if not inside:
                continue
            m = re.match(r"^  ([A-Za-z0-9][A-Za-z0-9_.-]*):\s*$", line)
            if m:
                svc = {"dir": d, "service": m.group(1), "image": "", "context": "", "profiles": [],
                       "file": str(f.relative_to(ROOT)), "line": n, "image_line": n}
                out.append(svc)
                continue
            if svc is None:
                continue
            m = re.match(r"^    <<:\s*\[?([^\]#]*)\]?", line)
            if m:
                for ref in re.findall(r"\*([A-Za-z0-9_-]+)", m.group(1)):
                    held = anchors.get(ref) or {}
                    if "image" in held and not svc["image"]:
                        svc["image"], svc["image_line"] = held["image"]
                    if held.get("profiles") and not svc["profiles"]:
                        svc["profiles"] = list(held["profiles"])
            m = re.match(r"^    image:\s*(.+?)\s*(?:\s#.*)?$", line)
            if m:
                svc["image"], svc["image_line"] = interpolate(m.group(1).strip("'\""), env), n
            m = re.match(r"^      context:\s*['\"]?([^'\"\s#]+)", line)
            if m:
                svc["context"] = m.group(1)
            m = re.match(r"^    profiles:\s*\[([^\]]*)\]", line)
            if m:
                svc["profiles"] = [p.strip().strip("'\"") for p in m.group(1).split(",") if p.strip()]
    return out


def dockerfile_bases(context, compose_file):
    """The upstream images a build context's Dockerfile starts from: not its
    own stages, nor scratch, which is no image."""
    base = ((ROOT / compose_file).parent / context).resolve()
    df = base / "Dockerfile"
    if not df.is_file():
        return []
    args, stages, out = {}, set(), []
    for n, line in enumerate(df.read_text(encoding="utf-8").split("\n"), 1):
        m = re.match(r"^ARG\s+([A-Za-z_][A-Za-z0-9_]*)=(\S+)", line)
        if m:
            args[m.group(1)] = m.group(2)
        m = re.match(r"^FROM\s+(?:--platform=\S+\s+)?(\S+)(?:\s+AS\s+(\S+))?", line, re.I)
        if m:
            ref = re.sub(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?", lambda v: args.get(v.group(1), v.group(0)), m.group(1))
            if ref not in stages and ref != "scratch":
                out.append((ref, str(df.relative_to(ROOT)), n))
            if m.group(2):
                stages.add(m.group(2))
    return out


def inventory():
    """The services that pull an image, and those that run one built here: a
    service with a build context, or one running the image another service
    of its directory builds."""
    pulled, built = [], []
    for d in DIRS:
        svcs = [s for s in services(d) if s["image"]]
        contexts = {s["image"]: s for s in svcs if s["context"]}
        for s in svcs:
            maker = contexts.get(s["image"])
            if maker:
                s["context"] = s["context"] or maker["context"]
                s["bases"] = dockerfile_bases(maker["context"], maker["file"])
                built.append(s)
            else:
                pulled.append(s)
    return pulled, built


# The images a script, a test, a workflow or a shared build runs by name,
# outside every stack: the smoke tests' probes, the gateway's copier, the
# tests' Debian, the image build's binfmt and the Go build's base. Renovate's
# helper manager moves each (renovate.json5), which finds one only with its
# digest beside it.
HELPER_FILES = ("*/scripts/*.sh", "tests/*.sh", "tools/*.sh", "tools/*/Containerfile", ".github/workflows/*.yml")
HELPER_REF = re.compile(r"(?<![\w./-])((?:[a-z0-9-]+\.)+[a-z]{2,}/[a-z0-9][a-z0-9._/-]*:[A-Za-z0-9][A-Za-z0-9._-]*"
                        r"(?:@sha256:[0-9a-f]+)?)")
# A message's example of a tag's shape, not a pin.
PLACEHOLDER = re.compile(r"v?X\.Y\.Z")


def helpers():
    """Each helper image's reference, with its file and line."""
    out = []
    for f in sorted({p for pattern in HELPER_FILES for p in tracked(pattern)}):
        for n, line in enumerate((ROOT / f).read_text(encoding="utf-8").split("\n"), 1):
            for m in HELPER_REF.finditer(line):
                if not PLACEHOLDER.fullmatch(split_ref(m.group(1))[1]):
                    out.append((m.group(1), f, n))
    return out


def pins():
    """Every pinned image name, with each tag it is pinned at and where."""
    pulled, built = inventory()
    out = {}
    for s in pulled:
        name, tag, _ = split_ref(s["image"])
        out.setdefault(name, set()).add((tag, "%s:%d" % (s["file"], s["image_line"])))
    for s in built:
        for ref, f, n in s["bases"]:
            name, tag, _ = split_ref(ref)
            out.setdefault(name, set()).add((tag, "%s:%d" % (f, n)))
    for ref, f, n in helpers():
        name, tag, _ = split_ref(ref)
        out.setdefault(name, set()).add((tag, "%s:%d" % (f, n)))
    return out


def aliases(name):
    """The spellings of an image's name that mean the same image."""
    parts = name.split("/")
    out = {name}
    if parts[0] in ("docker.io", "index.docker.io"):
        rest = parts[1:]
        out.add("/".join(rest))
        if rest[:1] == ["library"]:
            out.add("/".join(rest[1:]))
    elif "." not in parts[0] and ":" not in parts[0]:
        out.add("docker.io/" + name)
        if len(parts) == 1:
            out.update({"library/" + name, "docker.io/library/" + name})
    return out


def facts_text():
    pulled, built = inventory()

    def cell(s):
        return s.replace("|", "\\|")

    lines = [
        "# Facts",
        "",
        "Generated by `tools/estate.py facts --write` from every directory's stack",
        "files, the Dockerfiles they build and `tools/host-packages.txt`. Do not",
        "edit by hand. CI fails while this page differs from what those files say,",
        "so it is never stale.",
        "",
        "## Images pulled",
        "",
        "| Directory | Service | Image | Tag | Digest | Profiles | Pinned at |",
        "|---|---|---|---|---|---|---|",
    ]
    for s in sorted(pulled, key=lambda s: (DIRS.index(s["dir"]), s["service"])):
        name, tag, digest = split_ref(s["image"])
        lines.append("| %s | %s | `%s` | `%s` | %s | %s | %s:%d |" % (
            s["dir"], s["service"], cell(name), cell(tag) if tag else "",
            "`%s`" % digest[:19] if digest else "none", ", ".join(s["profiles"]) or "always",
            s["file"], s["image_line"]))
    lines += [
        "",
        "## Images built here",
        "",
        "Each is built from an upstream image with this tree's changes. Its tag",
        "names the upstream release it starts from, and no registry is asked for",
        "it by that name.",
        "",
        "| Directory | Service | Image | Built from | Upstream | Profiles |",
        "|---|---|---|---|---|---|",
    ]
    for s in sorted(built, key=lambda s: (DIRS.index(s["dir"]), s["service"])):
        bases = "<br>".join("`%s` (%s:%d)" % (cell(r), f, n) for r, f, n in s["bases"]) or "none read"
        context = (pathlib.Path(s["file"]).parent / s["context"]).as_posix()
        context = os.path.normpath(context)
        lines.append("| %s | %s | `%s` | %s | %s | %s |" % (
            s["dir"], s["service"], cell(s["image"]), context, bases, ", ".join(s["profiles"]) or "always"))
    lines += [
        "",
        "## Packages on each host",
        "",
        "Outside the containers, from `tools/host-packages.txt`, which",
        "`tools/host-packages.sh` installs in each host's packages step and",
        "`make smoke` holds each host to: a version given as `=` exactly, held",
        "there with apt-mark. One given as `>=` at least, newer as",
        "unattended-upgrades brings it. `backports` is Debian's trixie-backports,",
        "pinned to the packages taken from it alone. `go` is a command built",
        "from its Go module's source at that version, in `/usr/local/bin`.",
        "",
        "| Package | From | Version | Hosts | Installed by |",
        "|---|---|---|---|---|",
    ]
    for e in host_packages():
        hosts = "all" if e["hosts"] == DIRS else ", ".join(e["hosts"])
        if e["when"]:
            var, _, value = e["when"].partition("=")
            hosts += (" (while `%s` is `%s`)" % (var, value)) if value else (" (while `%s` is set)" % var)
        origin = "go, `%s`" % e["module"] if e["src"] == "go" else e["src"]
        lines.append("| %s | %s | `%s%s` | %s | %s step |" % (
            e["pkg"], origin, e["rel"], cell(e["ver"]), hosts, e["by"] or "packages"))
    counts = {d: sum(1 for s in pulled if s["dir"] == d) for d in DIRS}
    local = {d: sum(1 for s in built if s["dir"] == d) for d in DIRS}
    lines += [
        "",
        "## Counts",
        "",
        "| Directory | Services pulled | Services built here |",
        "|---|---|---|",
    ]
    for d in DIRS:
        lines.append("| %s | %d | %d |" % (d, counts[d], local[d]))
    lines.append("| all | %d | %d |" % (sum(counts.values()), sum(local.values())))
    return "\n".join(lines) + "\n"


def scan_list_text():
    """renovate/estate-images.txt: each image a directory pulls, and each one
    a build here starts from, once for each platform it runs on, then where
    it is used. The Renovate VM's checkout holds renovate/ and tools/ alone,
    so its weekly scan reads the estate's images from here."""
    pulled, built = inventory()
    used = {}
    for s in pulled:
        used.setdefault((PLATFORMS[s["dir"]], s["image"]), set()).add("%s/%s" % (s["dir"], s["service"]))
    for s in built:
        for ref, _, _ in s["bases"]:
            used.setdefault((PLATFORMS[s["dir"]], ref), set()).add("%s/%s's build" % (s["dir"], s["service"]))
    lines = [
        "# The estate's images, which the Renovate VM scans each week",
        "# (scripts/scan.sh): each image a directory pulls, and each one a build here",
        "# starts from, on its host's platform, then where it is used. Generated by",
        "# tools/estate.py facts --write from every directory's stack files and the",
        "# Dockerfiles they build. Do not edit by hand: CI fails while this file",
        "# differs from what those files say.",
        "#",
        "# platform reference used-by",
    ]
    for (platform, ref), names in sorted(used.items()):
        lines.append("%s %s %s" % (platform, ref, ", ".join(sorted(names))))
    return "\n".join(lines) + "\n"


def cmd_facts(write):
    for path, text in ((FACTS, facts_text()), (SCAN_LIST, scan_list_text())):
        rel = path.relative_to(ROOT).as_posix()
        if write:
            path.write_text(text, encoding="utf-8")
            print("wrote %s" % rel)
            continue
        have = path.read_text(encoding="utf-8") if path.is_file() else ""
        if have != text:
            a, b = have.split("\n"), text.split("\n")
            first = next((i for i in range(max(len(a), len(b))) if i >= len(a) or i >= len(b) or a[i] != b[i]), 0)
            report("error", rel, first + 1,
                   "%s differs from the stack files: run python3 tools/estate.py facts --write" % rel)
        else:
            print("OK    %s says what the stack files say" % rel)


def cmd_citations():
    index = {}
    for name, entries in pins().items():
        for spelling in aliases(name):
            index.setdefault(spelling, set()).update(t for t, _ in entries)
    short = {}
    for name, entries in pins().items():
        short.setdefault(name.split("/")[-1].lower(), set()).update(t for t, _ in entries)
    ref = re.compile(r"(?<![\w./-])([a-z0-9][a-z0-9._-]*(?:/[a-z0-9][a-z0-9._-]*)*):([A-Za-z0-9][A-Za-z0-9._-]*)(?![\w.:/-])")
    # A version, not an address or a size: two or three parts, followed by
    # neither a fourth nor a unit.
    prose = re.compile(r"(?i)(?<![\w/.-])(" + "|".join(sorted(map(re.escape, short), key=len, reverse=True))
                       + r")(?:'s)?[  ]+(?:\*\*|`)?v?(\d+(?:\.\d+){1,2})(?![.\d])(?!\s*[KMGT]i?B\b)")
    # A tag named alone, backticked, in a shape that one image's pins alone
    # have, letters and all: a briefing named Jellyfin's linuxserver tag a
    # move had passed, with no image name beside it for the two checks above.
    def shape(tag):
        return re.sub(r"\d+", "#", tag)
    owners = {}
    for name, entries in pins().items():
        for t, _ in entries:
            owners.setdefault(shape(t), {}).setdefault(name, set()).add(t)
    shapes = {s: next(iter(o.items())) for s, o in owners.items()
              if len(o) == 1 and re.search(r"[A-Za-uw-z]", s.replace("#", ""))}
    bare = re.compile(r"`([A-Za-z0-9][A-Za-z0-9._-]*)`")
    pages = [p for p in tracked("*.md") if not HISTORY.search(p)]
    checked = prosed = alone = 0
    for page in pages:
        for n, line in enumerate((ROOT / page).read_text(encoding="utf-8").split("\n"), 1):
            if NOT_A_PIN in line:
                continue
            for m in ref.finditer(line):
                name, tag = m.groups()
                if name in index:
                    checked += 1
                    if tag not in index[name]:
                        report("error", page, n, "`%s:%s` is not the pin, %s" % (
                            name, tag, " or ".join(sorted(index[name]))))
            for m in prose.finditer(line):
                prosed += 1
                name, version = m.group(1).lower(), m.group(2)
                versions = {re.match(r"v?(\d+(?:\.\d+)*)", t).group(1) for t in short[name]
                            if re.match(r"v?\d", t)}
                if versions and not any(v == version or v.startswith(version + ".") for v in versions):
                    report("error", page, n, "%s %s beside the image's name, which is pinned at %s: move "
                           "it, or mark a version kept as evidence with %s on its line" % (
                               m.group(1), version, " or ".join(sorted(short[name])), NOT_A_PIN))
            for m in bare.finditer(line):
                hit = shapes.get(shape(m.group(1)))
                if hit:
                    alone += 1
                    if m.group(1) not in hit[1]:
                        report("error", page, n, "`%s` has the shape of %s's tag, which is pinned at %s: move "
                               "it, or mark a version kept as evidence with %s on its line" % (
                                   m.group(1), hit[0], " or ".join(sorted(hit[1])), NOT_A_PIN))
    print("OK    %d image references, %d versions beside an image's name and %d tags named alone, on %d pages "
          "of current state, checked against their pins" % (checked, prosed, alone, len(pages)))


def cmd_links():
    link = re.compile(r"(?<!!)\[[^\]]*\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
    count = 0
    for page in tracked("*.md"):
        if HISTORY.search(page) and "records" in page:
            continue
        text = (ROOT / page).read_text(encoding="utf-8")
        fence = False
        for n, line in enumerate(text.split("\n"), 1):
            if line.lstrip().startswith("```"):
                fence = not fence
            if fence:
                continue
            for m in link.finditer(line):
                target = m.group(1)
                if re.match(r"^[a-z][a-z0-9+.-]*:", target, re.I) or target.startswith("#"):
                    continue
                path = target.split("#", 1)[0]
                if not path:
                    continue
                count += 1
                resolved = ((ROOT / page).parent / path).resolve()
                if not resolved.exists():
                    report("error", page, n, "the link to %s leads nowhere" % target)
    print("OK    %d relative links checked" % count)


# sudo before setup.sh or a make target, the command wrapped or not.
AS_ROOT = re.compile(r"\bsudo[\s#]+(?:-\S+[\s#]+)*(?:make[\s#]+(?:(?:-C[\s#]+\S+|-\S+|[A-Z_]+=\S+)[\s#]+)*([a-z][a-z-]*)|(?:\./)?scripts/setup\.sh\b)")


def cmd_operator():
    """.env must stay the operator's, so they run every setup.sh, and each
    VM's refuses root. No line has sudo run one, or a make target that does:
    one of its own directory's, or outside the six, of any directory's."""
    own = {}
    for d in DIRS:
        text = (ROOT / d / "Makefile").read_text(encoding="utf-8")
        own[d] = set(re.findall(r"(?m)^([a-z][a-z-]*):(?!=).*\n(?:\t.*\n)*?\t.*(?<!sudo )\./scripts/setup\.sh\b", text))
        # A target that has one of those among what it needs runs it as well.
        needs = [(target, set(names.split())) for target, names in re.findall(r"(?m)^([a-z][a-z-]*):(?!=)([^#\n]*)", text)]
        while more := {target for target, names in needs if names & own[d]} - own[d]:
            own[d] |= more
        if "setup" not in own[d]:
            report("error", d + "/Makefile", 1, "setup runs no ./scripts/setup.sh that this check can find")
    every = set.union(*own.values())
    found = 0
    for f in tracked():
        try:
            text = (ROOT / f).read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        for m in AS_ROOT.finditer(text):
            if m.group(1) is None or m.group(1) in own.get(f.split("/")[0], every):
                found += 1
                report("error", f, text.count("\n", 0, m.start()) + 1,
                       "\"%s\" runs setup.sh as root, and .env must stay the operator's: write it without sudo"
                       % re.sub(r"[\s#]+", " ", m.group(0)))
    if not found:
        print("OK    nothing has sudo run setup.sh, or a make target that does: %s" % ", ".join(sorted(every)))


# An image built here whose tag names another pin than its Dockerfile's
# upstream stage: the household job is tagged with the Actual it speaks to.
LOCKSTEP = {"personal-household": "docker.io/actualbudget/actual-server"}


# The rule (AGENTS.md section 5): no em dash and no semicolon in a
# sentence a person reads, and no spaced hyphen or en dash standing for a dash.
# Pages only: a record keeps its words. Code is not prose, so a fenced block is
# read only for a diagram's quoted labels, and inline code, link targets, URLs,
# HTML comments and tags, and entities are masked before anything is read.
TYPOGRAPHY_SKIP = re.compile(r"(^|/)docs/records\.md$")
TYPOGRAPHY_MASKS = [re.compile(p, re.S) for p in (
    r"(`+)(?:(?!\1).)+?\1",
    r"<!--.*?-->",
    r"<https?://[^>]+>",
    r"</?[A-Za-z][^>\n]*>",
    r"\]\([^)\s]*(?:\s+\"[^\"]*\")?\)",
    r"https?://[^\s)>\]|]+",
    r"&#?\w+;",
    r"\\[|*_`\\\[\]()#.!-]",
)]
TYPOGRAPHY_FOUND = [
    ("an em dash", re.compile("\u2014")),
    ("a semicolon", re.compile(";")),
    ("a spaced en dash", re.compile(r"(?<=\S) \u2013 (?=\S)")),
    ("a spaced hyphen standing for a dash", re.compile(r"(?<=[A-Za-z)\"'\u2019*]) - (?=[A-Za-z(\"'*])")),
]


def cmd_typography():
    pages = [p for p in tracked("*.md") if not TYPOGRAPHY_SKIP.search(p)]
    found = 0
    for page in pages:
        prose, labels, fence = [], [], None
        for n, line in enumerate((ROOT / page).read_text(encoding="utf-8").split("\n"), 1):
            if fence:
                if re.match(r"^\s*%s{%d,}\s*$" % (re.escape(fence[0][0]), len(fence[0])), line):
                    fence = None
                elif fence[1] == "mermaid":
                    labels.extend((n, label) for label in re.findall(r'"([^"]*)"', line))
                continue
            m = re.match(r"^\s*(`{3,}|~{3,})(\S*)", line)
            if m:
                fence = (m.group(1), m.group(2))
                continue
            prose.append((n, line))
        text = "\n".join(line for _, line in prose)
        for rx in TYPOGRAPHY_MASKS:
            text = rx.sub(lambda m: re.sub(r"[^\n]", " ", m.group(0)), text)
        cells = [(n, re.sub(r"\|\s*-\s*(?=\|)", "|", line)) for (n, _), line in zip(prose, text.split("\n"), strict=True)]
        for n, line, where in [c + ("prose",) for c in cells] + [l + ("a diagram's label",) for l in labels]:
            for what, rx in TYPOGRAPHY_FOUND:
                m = rx.search(line)
                if m:
                    found += 1
                    report("error", page, n, "%s in %s, which the rule keeps out (AGENTS.md "
                           "section 5): ...%s..." % (what, where, line[max(0, m.start() - 40):m.end() + 40].strip()))
    if not found:
        print("OK    %d pages' prose and diagram labels hold no em dash, semicolon or spaced dash" % len(pages))
    code_typography()


TYPOGRAPHY_CODE_SKIP = re.compile(r"\.(md|png|jpe?g|svg|ico|gz|lock|css)$|^tests/fixtures/")
TYPOGRAPHY_COMMENT = re.compile(r"^\s*(?:#(?!!)|//|/\*+(?=\s|$)|\*(?=\s|$)|;(?=\s))\s?(.*)$")
TYPOGRAPHY_CODE_SEMI = re.compile(r"(?<=[A-Za-z0-9)\]]);(?:\s+(?=[A-Za-z])|\s*$)")
TYPOGRAPHY_SHELL = {"do", "done", "then", "fi", "else", "elif", "esac", "exit", "return", "break", "continue"}
# A spaced hyphen standing for a dash: between words, or ending the line to
# carry a sentence on. Not arithmetic, n - 1, nor a list's bullet.
TYPOGRAPHY_CODE_DASH = re.compile(r"(?<=[A-Za-z0-9)\"'\u2019*.,%}]) -(?: (?=[A-Za-z(\"'*`$%{][A-Za-z])|\s*$)")
# What a person reads besides comments: a docstring, a shell script's
# message printed by cat from a here-document, and a quoted message, which
# holds a sentence when words stand on each side of its semicolon and nothing
# in it reads as code. A variable or a placeholder in it reads as a word, and
# a message that opens on a semicolon carries on a sentence from the one
# before it. A here-document that opens on #! is a script another host runs,
# so its lines are read as code, as the script that carries it is.
TYPOGRAPHY_DOCSTRING = re.compile(r'^[ \t]*[rRuU]?"""(.*?)"""', re.S | re.M)
TYPOGRAPHY_HEREDOC = re.compile(r"(?<!\$\()\bcat(?:\s+>&2)?\s*<<(-?)\s*(['\"]?)(\w+)\2\s*$")
TYPOGRAPHY_STRING = re.compile(r"\"((?:[^\"\\\n]|\\.)*)\"|'((?:[^'\\\n]|\\.)*)'")
TYPOGRAPHY_PROSE_SEMI = re.compile(r"\b[A-Za-z][a-z'\u2019]+ [a-z'\u2019]+;(?:\s+[A-Za-z][a-z'\u2019]* [a-z]|\s*$)")
TYPOGRAPHY_NOT_PROSE = re.compile(r"[{}=<>$&^]| \| |\|\||\\[^n]|\.\*")
TYPOGRAPHY_PLACEHOLDER = re.compile(r"\$\{[^}\s]*\}|\$[A-Za-z_]\w*|%[-\d.]*[dsr]|\{\w*\}")
TYPOGRAPHY_LEAD_SEMI = re.compile(r"^\s*;\s+[A-Za-z][a-z'\u2019]* [a-z'\u2019]+ [a-z]")


def code_typography():
    """The rest of the tree: an em dash anywhere, a semicolon between words or a
    spaced hyphen standing for a dash in a comment, a docstring or a message
    printed from a here-document, and a semicolon in a quoted sentence or
    opening one."""
    files = [f for f in tracked() if not TYPOGRAPHY_CODE_SKIP.search(f)]
    found = 0

    def prose(f, n, text, where, shell_words):
        nonlocal found
        text = re.sub(r"`[^`]*`|'[^'\s]{1,20}'|\"[^\"]*\"", " ", text)
        for s in TYPOGRAPHY_CODE_SEMI.finditer(text):
            near = text[:s.start()].split()[-1:] + text[s.end():].split()[:1]
            if shell_words and any(w.strip(";,.") in TYPOGRAPHY_SHELL for w in near):
                continue
            found += 1
            report("error", f, n, "a semicolon in %s, which the rule keeps out (AGENTS.md section 5): "
                   "...%s..." % (where, text[max(0, s.start() - 40):s.end() + 30].strip()))
            return
        d = None if re.match(r"\s*-{1,2}\s", text) else TYPOGRAPHY_CODE_DASH.search(text)
        if d:
            found += 1
            report("error", f, n, "a spaced hyphen standing for a dash in %s, which the rule keeps out "
                   "(AGENTS.md section 5): ...%s..." % (where, text[max(0, d.start() - 40):d.end() + 30].strip()))

    for f in files:
        try:
            body = (ROOT / f).read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        lines = body.split("\n")
        ini = f.endswith((".ini", ".php"))
        message, heredoc = set(), None
        for n, line in enumerate(lines, 1):
            if heredoc:
                if (line.lstrip("\t") if heredoc[0] else line) == heredoc[1]:
                    heredoc = None
                    continue
                if heredoc[2] is None:
                    heredoc = heredoc[:2] + (line.startswith("#!"),)
                if not heredoc[2]:
                    message.add(n)
                continue
            m = TYPOGRAPHY_HEREDOC.search(line)
            if m and f.endswith(".sh"):
                heredoc = (m.group(1), m.group(3), None)
        for m in TYPOGRAPHY_DOCSTRING.finditer(body):
            first = body.count("\n", 0, m.start(1)) + 1
            for i, text in enumerate(m.group(1).split("\n")):
                prose(f, first + i, text, "a docstring", True)
        for n, line in enumerate(lines, 1):
            if "\u2014" in line:
                found += 1
                report("error", f, n, "an em dash, which the rule keeps out of comments and "
                       "messages as well (AGENTS.md section 5): %s" % line.strip()[:100])
                continue
            if n in message:
                prose(f, n, line, "a message", False)
                continue
            m = TYPOGRAPHY_COMMENT.match(line)
            if m and not (line.lstrip().startswith(";") and not ini):
                prose(f, n, m.group(1), "a comment", not ini)
                continue
            for s in TYPOGRAPHY_STRING.finditer(line):
                said = s.group(1) if s.group(1) is not None else s.group(2)
                text = TYPOGRAPHY_PLACEHOLDER.sub("x", said)
                if TYPOGRAPHY_NOT_PROSE.search(text):
                    continue
                semi = TYPOGRAPHY_PROSE_SEMI.search(text)
                if semi and any(w.strip(";,.") in TYPOGRAPHY_SHELL for w in semi.group(0).split()):
                    semi = None
                if TYPOGRAPHY_LEAD_SEMI.match(text) or semi and (
                        not semi.group(0).rstrip().endswith(";") or len(text.split()) > 3):
                    found += 1
                    report("error", f, n, "a semicolon in a quoted sentence, which the rule keeps out "
                           "(AGENTS.md section 5): %s" % said.strip()[:100])
                    break
    if not found:
        print("OK    %d other files hold no em dash, and their comments, docstrings and messages no "
              "semicolon between words and no spaced hyphen for a dash" % len(files))



# Each VM keeps its own copy, so a VM's directory stands alone, and the copies
# are one file: a change to one is a change to all three.
PARITY = [("scripts/proxmox-firewall.sh", ("apps", "media", "personal"))]
# A script a container mounts alone cannot source one in tools/, which it does
# not see, so each directory's is a link to it, and a unit's mount follows it.
LINKS = {"tools/render-pi.sh": ("scripts/render.sh", ("gateway", "standby")),
         "tools/render-vm.sh": ("scripts/render.sh", ("media", "apps", "personal", "renovate")),
         "tools/postgres-start.sh": ("config/static/postgres/start.sh", ("gateway", "media", "personal"))}
# The kernel's settings: every host but the Proxmox host installs the file
# from its checkout, and the Proxmox host's script, which travels over SSH
# alone, carries it in its kernel_text.
KERNEL_FILE = "tools/kernel-hardening.conf"
KERNEL_COPY = "gateway/scripts/proxmox-host.sh"
# The functions a script that travels to the Proxmox host alone carries as well
# as another, the same in both: a change to one copy is a change to all.
KERNEL_SCRIPTS = ("tools/host-baseline.sh", KERNEL_COPY)
FUNCTIONS = [("no_kvm", ("gateway/scripts/proxmox-host.sh", "gateway/scripts/proxmox-vm.sh")),
             ("in_container", KERNEL_SCRIPTS), ("kernel_differs", KERNEL_SCRIPTS),
             ("kernel_undone", KERNEL_SCRIPTS), ("first_three", KERNEL_SCRIPTS)]
# Every host's input chain ends in these three rules. What the LAN sends to
# every host at once is dropped without a line, below each accept that may
# take it and above the log it would fill.
INPUT_END = [re.compile(p) for p in (
    r'meta pkttype \{ broadcast, multicast \} counter drop comment "[^"]+"',
    r'limit rate 5/minute log prefix "[a-z]+-input-drop " level info',
    r'counter comment "dropped-input"')]
# What a render guard may leave out, by the marks each render.sh reads: the
# Pis' '# block requires: VAR', or requires-any, and the VMs' '#% if NAME'.
GUARDED = re.compile(r"^(?:[ \t]*# block requires(?:-any)?:.*?^[ \t]*# end block[ \t]*|#% if .*?^#% end)\n", re.M | re.S)


def cmd_parity():
    found = 0
    for rel, dirs in PARITY:
        copies = {d: (ROOT / d / rel).read_bytes() for d in dirs if (ROOT / d / rel).is_file()}
        missing = [d for d in dirs if d not in copies]
        if missing:
            found += 1
            report("error", "%s/%s" % (missing[0], rel), 1, "missing, where %s keep it" % ", ".join(sorted(copies)))
            continue
        first = copies[dirs[0]]
        apart = [d for d in dirs[1:] if copies[d] != first]
        if apart:
            found += 1
            report("error", "%s/%s" % (apart[0], rel), 1, "differs from %s/%s, and the copies are one file: "
                   "make the same change in each" % (dirs[0], rel))
    for target, (rel, dirs) in LINKS.items():
        for d in dirs:
            link = ROOT / d / rel
            if not link.is_symlink() or link.resolve() != (ROOT / target).resolve():
                found += 1
                report("error", "%s/%s" % (d, rel), 1, "is not a link to %s, the one file every host's is" % target)
    want = (ROOT / KERNEL_FILE).read_text(encoding="utf-8")
    script = (ROOT / KERNEL_COPY).read_text(encoding="utf-8")
    m = re.search(r"^kernel_text\(\) \{\n  cat <<'KERNEL'\n(.*?)^KERNEL\n\}$", script, re.M | re.S)
    if not m:
        found += 1
        report("error", KERNEL_COPY, 1, "holds no kernel_text, the copy of %s it installs on the Proxmox host"
               % KERNEL_FILE)
    elif m.group(1) != want:
        found += 1
        report("error", KERNEL_COPY, script.count("\n", 0, m.start()) + 1, "kernel_text differs from %s, "
               "and the two are one file: make the same change in each" % KERNEL_FILE)
    for name, files in FUNCTIONS:
        copies = {}
        for rel in files:
            text = (ROOT / rel).read_text(encoding="utf-8")
            m = re.search(r"^%s\(\) \{\n.*?^\}$" % re.escape(name), text, re.M | re.S)
            if m:
                copies[rel] = (m.group(0), text.count("\n", 0, m.start()) + 1)
        missing = [rel for rel in files if rel not in copies]
        if missing:
            found += 1
            report("error", missing[0], 1, "holds no %s(), which %s each carry" % (name, " and ".join(files)))
            continue
        apart = [rel for rel in files[1:] if copies[rel][0] != copies[files[0]][0]]
        if apart:
            found += 1
            report("error", apart[0], copies[apart[0]][1], "%s() differs from %s's, and the copies are one "
                   "function: make the same change in each" % (name, files[0]))
    for d in DIRS:
        rel = "%s/config/templates/nftables/%s.nft.tmpl" % (d, d)
        text = (ROOT / rel).read_text(encoding="utf-8")
        at = text.find("\n  chain input {\n")
        for kept, when in ((text, ""), (GUARDED.sub("", text), " while its render guards leave out what they may")):
            m = re.search(r"^  chain input \{\n(.*?)^  \}$", kept, re.M | re.S)
            rules = [r.strip() for r in m.group(1).splitlines() if r.strip()[:1] not in ("", "#")] if m else []
            end = rules[-len(INPUT_END):]
            if len(end) < len(INPUT_END) or not all(p.fullmatch(r) for p, r in zip(INPUT_END, end)) or \
                    any("pkttype" in r for r in rules[:-len(INPUT_END)]):
                found += 1
                report("error", rel, text.count("\n", 0, at + 1) + 1,
                       "its input chain does not end as every host's does%s: broadcast and multicast dropped with no "
                       "line in the log, a line for the rest at 5 a minute, and the counter" % when)
                break
    # validate.sh takes example.com in a value for one nobody has set, and a
    # real name would stand in a public repository, so no message repeats it.
    for d in DIRS:
        rel = "%s/.env.example" % d
        for n, line in enumerate((ROOT / rel).read_text(encoding="utf-8").split("\n"), 1):
            if line.startswith("DOMAIN=") and line != "DOMAIN=example.com":
                found += 1
                report("error", rel, n, "DOMAIN is not example.com, so validate.sh passes a copy nobody has filled in, "
                       "and a household's own name would be public here")
    if not found:
        print("OK    %d %s kept in several directories, every copy alike, %d links to a script in tools/, %s's copy "
              "of %s, %s alike in each script that carries %s, the %d hosts' input chains ending alike and each "
              "example's DOMAIN example.com"
              % (len(PARITY), "file" if len(PARITY) == 1 else "files", sum(len(dirs) for _, dirs in LINKS.values()),
                 KERNEL_COPY, KERNEL_FILE, "1 function" if len(FUNCTIONS) == 1 else "%d functions" % len(FUNCTIONS),
                 "it" if len(FUNCTIONS) == 1 else "them", len(DIRS)))

# Every Postgres starts through its directory's config/static/postgres/start.sh,
# a link to tools/postgres-start.sh, which refuses an empty cluster beside an
# older major's, serves one only once it is finished and sizes the server to its
# host. Each names its share of the host's memory, and a host's shares together
# leave the most of it to the rest. Its health check asks over TCP, which the
# image's temporary server never listens on.
POSTGRES_IMAGES = ("docker.io/library/postgres:", "docker.io/postgis/postgis:")
POSTGRES_START = "config/static/postgres/start.sh"
POSTGRES_ENTRY = ["/bin/sh", "/estate/start.sh"]
POSTGRES_SHARES = 50
HEALTH_EVERY = 120
# What ends a health check whose server takes the connection and never answers,
# as Podman 5.4.2 ends none. Each of these was run at such a server and ended,
# curl and wget by the timeout tools/quadlet.py gives them.
HEALTH_ENDS = {"curl", "wget", "test", "pg_isready", "drill", "traefik", "/app/extra/healthcheck", "/gluetun-entrypoint"}
# timeout ends any other, but BusyBox's leaves its timer to the container's
# PID 1, and a server that is PID 1 itself may collect no process: each check
# then leaves one, until pids_limit. In these containers none was left.
HEALTH_TIMED = {"valkey-cli", "ollama"}
# A script ends where its request names a limit.
HEALTH_LIMITS = {"node": "AbortSignal.timeout(", "python3": "timeout="}
# Dozzle's sets none, and its image holds nothing else that could.
HEALTH_ENDLESS = {"/dozzle"}
# Services with no check in their stack, each for a reason of its own. Podman
# reads an image's own check from Docker's format alone, so none of these has
# one, whatever its image declares (docs/decisions.md, A health check ends by
# itself).
HEALTH_NONE = {
    "gateway/config-render": "a job", "media/config-render": "a job", "personal/household": "a job",
    "personal/up-fetch": "a job", "personal/opennutrition-seed": "a job", "renovate/renovate": "a job",
    "renovate/trivy": "a job",
    "gateway/authentik-server": "smoke and Uptime Kuma ask it, and a first start's migrations take many minutes",
    "gateway/authentik-worker": "as Authentik's server",
    "gateway/wg-easy": "Uptime Kuma asks its page", "gateway/squid": "smoke asks it through a denied and a held name",
    "gateway/cloudflare-ddns": "smoke compares the record", "gateway/adguardhome-sync": "each sync reports itself",
    "gateway/docker-socket-proxy": "nothing in its image asks", "gateway/dashboard-socket-proxy": "as the other proxies",
    "gateway/dozzle-socket-proxy": "as the other proxies", "media/dozzle-socket-proxy": "as the other proxies",
    "media/unpackerr": "it serves nothing", "media/decluttarr": "it serves nothing", "media/soularr": "it serves nothing",
    "media/tdarr": "Uptime Kuma asks its page", "media/jellystat": "Uptime Kuma asks its page",
    "media/dispatcharr": "Uptime Kuma asks its page", "media/dispatcharr-celery": "it serves nothing",
}


def cmd_postgres():
    try:
        import yaml
    except ImportError:
        report("error", "tools/estate.py", 1, "PyYAML is missing, and the Postgres check reads the stacks with it")
        return
    found = total = 0
    for d in DIRS:
        shares = []
        for f in sorted((ROOT / d / "stacks").glob("*.yaml")):
            rel = str(f.relative_to(ROOT))
            text = f.read_text(encoding="utf-8")
            model = yaml.safe_load(text) or {}
            for name, svc in (model.get("services") or {}).items():
                if not str((svc or {}).get("image") or "").startswith(POSTGRES_IMAGES):
                    continue
                total += 1
                at = re.search(r"^  %s:" % re.escape(name), text, re.M)
                line = text.count("\n", 0, at.start()) + 1 if at else 1
                why = []
                if svc.get("entrypoint") != POSTGRES_ENTRY:
                    why.append("starts with %s, not %s" % (json.dumps(svc.get("entrypoint")), json.dumps(POSTGRES_ENTRY)))
                if svc.get("command") != ["postgres"]:
                    why.append("runs %s, not [\"postgres\"], which start.sh tunes" % json.dumps(svc.get("command")))
                mounts = [v for v in svc.get("volumes") or [] if isinstance(v, str) and ":/estate/start.sh" in v]
                if mounts != ["../%s:/estate/start.sh:ro" % POSTGRES_START]:
                    why.append("does not mount ../%s at /estate/start.sh read-only" % POSTGRES_START)
                if not any(isinstance(v, str) and v.endswith(":/var/lib/postgresql") for v in svc.get("volumes") or []):
                    why.append("keeps its data elsewhere than /var/lib/postgresql, the one place start.sh looks")
                share = str((svc.get("environment") or {}).get("PG_MEMORY_PERCENT", ""))
                if not re.fullmatch(r"[1-9][0-9]?", share):
                    why.append("names no PG_MEMORY_PERCENT from 1 to 99")
                else:
                    shares.append(int(share))
                test = (svc.get("healthcheck") or {}).get("test") or []
                if test[:2] != ["CMD", "pg_isready"] or ("-h", "127.0.0.1") not in zip(test, test[1:]):
                    why.append("does not ask its health with pg_isready -h 127.0.0.1, so the image's temporary "
                               "server would pass too")
                if why:
                    found += 1
                    report("error", rel, line, "%s %s" % (name, ", and ".join(why)))
        if sum(shares) > POSTGRES_SHARES:
            found += 1
            report("error", "%s/stacks" % d, 1, "its Postgres servers plan for %d%% of the host's memory together, "
                   "past the %d%% that leaves the most to the rest" % (sum(shares), POSTGRES_SHARES))
    if not found:
        print("OK    %d Postgres servers start through start.sh, each with its share of its host's memory and its "
              "health asked over TCP" % total)


def duration(text):
    """Seconds in a Compose duration such as 2m or 120s, or None."""
    parts = re.fullmatch(r"(?:(\d+)h)?(?:(\d+)m(?!s))?(?:(\d+)s)?", str(text or ""))
    if not parts or not any(parts.groups()):
        return None
    h, m, s = (int(p or 0) for p in parts.groups())
    return h * 3600 + m * 60 + s


def cmd_health():
    """Each run of a check is a process of Podman's and an exec into the
    container, so the regular check runs every two minutes, and a start-up
    check at most 10 seconds apart marks the container healthy as soon as it
    is (docs/decisions.md, Every host's health checks run every two minutes).
    One that hangs leaves the container's health as it was and no other
    starts, so each needs something that ends it (docs/decisions.md, A
    health check ends by itself)."""
    try:
        import yaml
    except ImportError:
        report("error", "tools/estate.py", 1, "PyYAML is missing, and the health check reads the stacks with it")
        return
    found = total = 0
    for d in DIRS:
        for f in compose_files(d):
            rel = str(f.relative_to(ROOT))
            text = f.read_text(encoding="utf-8")
            model = yaml.safe_load(text) or {}
            for name, svc in (model.get("services") or {}).items():
                hc = (svc or {}).get("healthcheck") or {}
                test = hc.get("test") or []
                first = test[0] if isinstance(test, list) and test else test
                if hc.get("disable") or not test or str(first).upper() == "NONE":
                    if "%s/%s" % (d, name) not in HEALTH_NONE:
                        found += 1
                        report("error", rel, 1, "%s has no health check, and Podman reads none of its image's: declare one,"
                               " or give HEALTH_NONE its reason" % name)
                    continue
                total += 1
                every, start = duration(hc.get("interval") or "30s"), duration(hc.get("start_interval"))
                command = " ".join(map(str, test[1:])) if isinstance(test, list) else str(test)
                # Each command of a shell's line, as a later one can hang behind a first that ends.
                parts = [command.split()]
                if str(first).upper() != "CMD":
                    lexer = shlex.shlex(command, posix=True, punctuation_chars="&|;")
                    lexer.whitespace_split = True
                    parts = [list(g) for sep, g in itertools.groupby(lexer, lambda w: set(w) <= set("&|;")) if not sep]
                timed = [p[2] for p in parts if p[0] == "timeout" and len(p) > 2]
                endless = [p[0] for p in parts if p[0] not in HEALTH_ENDS | HEALTH_ENDLESS | {"timeout", "grep", "exit"} and
                           HEALTH_LIMITS.get(p[0], "\0") not in " ".join(p)]
                why = None
                if start is None or not 0 < start <= 10:
                    why = "has no start_interval from 1s to 10s, so it reads starting for a whole interval after each start"
                elif every is None or every < HEALTH_EVERY:
                    why = "runs every %s, more often than every %d seconds" % (hc.get("interval") or "30s", HEALTH_EVERY)
                elif endless:
                    why = ("runs %s with nothing to end it if its server never answers, and Podman ends no check. Give its "
                           "request a limit, or ask over HTTP with curl or wget" % endless[0])
                elif set(timed) - HEALTH_TIMED:
                    why = ("runs %s through timeout, whose timer a container's PID 1 may never collect: count its processes "
                           "in state Z after ten checks, then add it to HEALTH_TIMED" % sorted(set(timed) - HEALTH_TIMED)[0])
                if why:
                    found += 1
                    at = re.search(r"^  %s:" % re.escape(name), text, re.M)
                    report("error", rel, text.count("\n", 0, at.start()) + 1 if at else 1, "%s's health check %s" % (name, why))
    if not found:
        print("OK    %d health checks start within 10 seconds, then run every %d seconds or less often, and each ends by "
              "itself but Dozzle's" % (total, HEALTH_EVERY))


# A host's own .env gains nothing by a pull, so what .env.example leaves out is
# otherwise found first by a host, whose stack or sign-in then lacks it: each
# variable a stack names, and each client's ID and secret, which
# tools/sso-secret.py fills in the VM's .env and in the gateway's.
def cmd_examples():
    spec = importlib.util.spec_from_file_location("sso_secret", ROOT / "tools" / "sso-secret.py")
    sso = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(sso)
    found = total = 0
    lines = {d: example_values(d) for d in DIRS}
    for d in DIRS:
        for f in compose_files(d):
            for n, line in enumerate(f.read_text(encoding="utf-8").split("\n"), 1):
                names = [] if line.lstrip().startswith("#") else re.findall(r"(?<!\$)\$\{([A-Za-z_][A-Za-z0-9_]*)", line)
                total += len(names)
                for var in names:
                    if var not in lines[d]:
                        found += 1
                        report("error", str(f.relative_to(ROOT)), n, "%s/.env.example has no line for %s" % (d, var))
    for vm, client in ((vm, client) for vm, clients in sso.CLIENTS.items() for client in clients):
        app = client.upper()
        for d, line in ((vm, "%s_SSO_CLIENT_ID=%s" % (app, client)), (vm, app + "_SSO_CLIENT_SECRET="),
                        ("gateway", app + "_OIDC_CLIENT_SECRET=")):
            total += 1
            key, _, value = line.partition("=")
            if key not in lines[d] or value and lines[d][key] != value:
                found += 1
                report("error", d + "/.env.example", 1, "no line is %s, and tools/sso-secret.py names the client %s"
                       % (line, client))
    if not found:
        print("OK    %d values the stacks and the OpenID clients name each have a line in .env.example" % total)


def cmd_sync_local_tags():
    pulled, built = inventory()
    changed = 0
    for s in built:
        name, tag, _ = split_ref(s["image"])
        want = None
        if name in LOCKSTEP:
            want = next((split_ref(p["image"])[1] for p in pulled
                         if p["dir"] == s["dir"] and split_ref(p["image"])[0] == LOCKSTEP[name]), None)
        elif s["bases"]:
            want = split_ref(s["bases"][0][0])[1]
        if not want or want == tag:
            continue
        path = ROOT / s["file"]
        lines = path.read_text(encoding="utf-8").split("\n")
        old = lines[s["image_line"] - 1]
        new = old.replace("%s:%s" % (name, tag), "%s:%s" % (name, want), 1)
        if new == old:
            report("error", s["file"], s["image_line"], "could not move %s:%s to %s" % (name, tag, want))
            continue
        lines[s["image_line"] - 1] = new
        path.write_text("\n".join(lines), encoding="utf-8")
        changed += 1
        print("moved %s from %s to %s (%s:%d)" % (name, tag, want, s["file"], s["image_line"]))
    print("OK    %d tags of images built here moved to the release each builds from" % changed)


def cmd_digests():
    pulled, built = inventory()
    refs = [(s["image"], s["file"], s["image_line"]) for s in pulled]
    refs += [b for s in built for b in s["bases"]]
    refs += helpers()
    seen = set()
    for ref, f, n in refs:
        if (f, n) in seen:
            continue
        seen.add((f, n))
        name, tag, digest = split_ref(ref)
        if not tag or not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
            report("error", f, n, "%s is not pinned as name:tag@sha256:<index digest>" % ref)
        # A short name is Docker's habit: Podman resolves one only through an
        # alias or a search registry, and Debian's Podman sets neither, so the
        # pull or the build fails ("did not resolve to an alias").
        host = name.split("/", 1)[0]
        if "/" not in name or not ("." in host or ":" in host or host == "localhost"):
            report("error", f, n, "%s names no registry, and Podman refuses a short name where no search "
                   "registry is set, as Debian's sets none: write the registry, docker.io/ for Docker Hub" % ref)
    print("OK    %d image references pinned by tag and digest, each naming its registry" % len(seen))


RENDERABLE = {
    "flowchart", "graph", "sequenceDiagram", "stateDiagram", "stateDiagram-v2", "classDiagram",
    "erDiagram", "journey", "gantt", "pie", "gitGraph", "mindmap", "timeline", "quadrantChart",
    "requirementDiagram", "C4Context", "sankey-beta", "block-beta", "xychart-beta",
}


def cmd_diagrams():
    known = set()
    for d in DIRS:
        example = ROOT / d / ".env.example"
        if example.is_file():
            known.update(re.findall(r"(?m)^([A-Za-z_][A-Za-z0-9_]*)=", example.read_text(encoding="utf-8")))
    blocks = 0
    for page in tracked("*.md"):
        if page.split("/", 1)[0] in DIRS:
            continue
        lines = (ROOT / page).read_text(encoding="utf-8").split("\n")
        inside, start, buf = False, 0, []
        for n, line in enumerate(lines, 1):
            if not inside and re.match(r"^\s*```mermaid\s*$", line):
                inside, start, buf = True, n, []
                continue
            if inside and re.match(r"^\s*```\s*$", line):
                inside, blocks = False, blocks + 1
                body = [b for b in buf if b.strip() and not b.strip().startswith("%%")]
                if not body:
                    report("error", page, start, "empty mermaid block")
                    continue
                kind = body[0].strip().split()[0].rstrip(";")
                if kind not in RENDERABLE:
                    report("error", page, start, "'%s' is not a diagram type GitHub renders" % kind)
                for b in buf:
                    if re.search(r"(?:fill|stroke|color)\s*:\s*#", b):
                        report("error", page, start, "a hardcoded colour, unreadable in one theme")
                    for var in re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", b):
                        if var not in known:
                            report("error", page, start, "${%s} is in no directory's .env.example" % var)
                continue
            if inside:
                buf.append(line)
        if inside:
            report("error", page, start, "mermaid fence is never closed")
    print("OK    %d mermaid diagrams outside the six directories well formed" % blocks)


def host_packages():
    """tools/host-packages.txt's lines, each a dict with its line number. One
    that tools/host-packages.sh would refuse is reported and left out."""
    out = []
    rel = "tools/host-packages.txt"
    for n, raw in enumerate(PACKAGES.read_text(encoding="utf-8").split("\n"), 1):
        f = raw.split()
        if not f or f[0].startswith("#"):
            continue
        if len(f) < 4:
            report("error", rel, n, "a line is <source> <package> <version> <hosts> [when=<VAR>[=<value>]] [by=<step>] "
                   "[src=<source package>] [mod=<module>]")
            continue
        src, pkg, ver, hosts = f[:4]
        problems_before = len(problems)
        if src not in ("crowdsec", "nvidia", "debian", "backports", "go"):
            report("error", rel, n, "no source is called '%s'" % src)
        m = re.fullmatch(r"(>=|=)(.+)", ver)
        if src == "go" and not (m and m.group(1) == "=" and GO_VERSION.fullmatch(m.group(2))):
            report("error", rel, n, "'%s' is not =v<major>.<minor>.<patch>, the exact version of a Go module" % ver)
            m = None
        elif src != "go" and (not m or not DEB_VERSION.fullmatch(m.group(2))):
            report("error", rel, n, "'%s' is neither =<version> nor >=<version>, as dpkg spells one" % ver)
        elif (src in FLOOR_SOURCES) != (m.group(1) == ">="):
            report("error", rel, n, "%s's packages take %s" % (
                src, "a floor, >=" if src in FLOOR_SOURCES else "an exact version, ="))
        named = hosts.split(",")
        for h in named:
            if h != "all" and h not in DIRS:
                report("error", rel, n, "no host is called '%s'" % h)
        extra = {}
        for kv in f[4:]:
            k, _, v = kv.partition("=")
            if k not in ("when", "by", "src", "mod") or not v:
                report("error", rel, n, "'%s' is none of when=<VAR>[=<value>], by=<step>, src=<source package> and "
                       "mod=<module>" % kv)
            extra[k] = v
        if src == "go" and not GO_MODULE.fullmatch(extra.get("mod", "")):
            report("error", rel, n, "a command from Go names its module, mod=<module>, whose cmd/%s is built" % pkg)
        elif src != "go" and "mod" in extra:
            report("error", rel, n, "mod= is for go's lines alone")
        if src == "go" and "by" in extra:
            report("error", rel, n, "a command from Go is built at the packages step, so by= is not for it")
        if src == "backports" and not re.fullmatch(r"[a-z0-9][a-z0-9.+-]+", extra.get("src", "")):
            report("error", rel, n, "a package from backports names its source package, src=<name>, which the "
                   "hosts' pin opens")
        elif src != "backports" and "src" in extra:
            report("error", rel, n, "src= is for backports' lines alone")
        if len(problems) > problems_before:
            continue
        out.append({"line": n, "src": src, "pkg": pkg, "rel": m.group(1), "ver": m.group(2),
                    "hosts": DIRS if "all" in named else tuple(named),
                    "when": extra.get("when"), "by": extra.get("by"), "source": extra.get("src"),
                    "module": extra.get("mod")})
    return out


def key_fingerprint(path):
    """The v4 fingerprint of the first public key in an armoured key file,
    as RFC 4880 section 12.2 computes it."""
    text = path.read_text(encoding="ascii")
    m = re.search(r"-----BEGIN PGP PUBLIC KEY BLOCK-----\n(.*?)\n-----END PGP PUBLIC KEY BLOCK-----", text, re.S)
    if not m:
        raise ValueError("no armoured public key block")
    lines = m.group(1).split("\n")
    if "" in lines:
        lines = lines[lines.index("") + 1:]
    raw = base64.b64decode("".join(l for l in lines if not l.startswith("=")))
    i = 0
    while i < len(raw):
        head = raw[i]
        i += 1
        if not head & 0x80:
            raise ValueError("not an OpenPGP packet at byte %d" % (i - 1))
        if head & 0x40:
            tag, o = head & 0x3F, raw[i]
            i += 1
            if o < 192:
                length = o
            elif o < 224:
                length, i = ((o - 192) << 8) + raw[i] + 192, i + 1
            elif o == 255:
                length, i = int.from_bytes(raw[i:i + 4], "big"), i + 4
            else:
                raise ValueError("a partial body length, which no key packet has")
        else:
            tag, size = (head >> 2) & 0x0F, {0: 1, 1: 2, 2: 4}.get(head & 3)
            if size is None:
                raise ValueError("an indeterminate length, which no key packet has")
            length, i = int.from_bytes(raw[i:i + size], "big"), i + size
        body, i = raw[i:i + length], i + length
        if tag == 6:
            if body[:1] != b"\x04":
                raise ValueError("a version %d key, whose fingerprint this does not compute" % body[0])
            return hashlib.sha1(b"\x99" + len(body).to_bytes(2, "big") + body).hexdigest().upper()
    raise ValueError("no public key packet")


def rootless_hosts():
    """The directories whose lib.sh runs the stacks rootless."""
    out = set()
    for d in DIRS:
        lib = ROOT / d / "scripts" / "lib.sh"
        if lib.is_file() and re.search(r"^STACK_PROJECT=\S+ STACK_ROOTLESS=1 ", lib.read_text(encoding="utf-8"), re.M):
            out.add(d)
    return out


def cmd_packages():
    before = len(problems)
    entries = host_packages()
    rel = "tools/host-packages.txt"
    for host in DIRS:
        seen = {}
        for e in entries:
            if host in e["hosts"]:
                if e["pkg"] in seen:
                    report("error", rel, e["line"], "%s is listed for %s at line %d too" % (e["pkg"], host, seen[e["pkg"]]))
                seen[e["pkg"]] = e["line"]
    modules = {}
    for e in entries:
        if e["src"] == "go":
            first = modules.setdefault(e["module"], e)
            if e["ver"] != first["ver"]:
                report("error", rel, e["line"], "%s is at %s, and %s of the same module, %s, at %s: one release builds both" % (
                    e["pkg"], e["ver"], first["pkg"], e["module"], first["ver"]))
    rootless = rootless_hosts()
    for host in DIRS:
        listed = {e["pkg"] for e in entries if host in e["hosts"] and not e["when"]}
        need = PODMAN + (ROOTLESS if host in rootless else ())
        lack = [pkg for pkg in need if pkg not in listed]
        if lack:
            report("error", rel, 1, "%s runs its stacks %s under Podman, and nothing installs %s there" % (
                host, "rootless" if host in rootless else "as root", ", ".join(lack)))
    sources = {e["src"] for e in entries if e["src"] not in FLOOR_SOURCES and e["src"] != "go"}
    for src in sorted(sources | set(KEY_FINGERPRINTS)):
        path = APT_KEYS / ("%s.asc" % src)
        where = path.relative_to(ROOT).as_posix()
        if src not in sources:
            report("error", where, 1, "no line of %s comes from %s, whose key this is" % (rel, src))
            continue
        if src not in KEY_FINGERPRINTS:
            report("error", rel, 1, "%s has no fingerprint in tools/estate.py's KEY_FINGERPRINTS" % src)
            continue
        if not path.is_file():
            report("error", where, 1, "%s's key is missing, and host-packages.sh installs it from here" % src)
            continue
        try:
            got = key_fingerprint(path)
        except (ValueError, IndexError) as exc:
            report("error", where, 1, "not an armoured OpenPGP public key: %s" % exc)
            continue
        if got != KEY_FINGERPRINTS[src]:
            report("error", where, 1, "the key's fingerprint is %s, not %s, the one tools/estate.py records for %s"
                   % (got, KEY_FINGERPRINTS[src], src))
    stray = sorted(p.name for p in APT_KEYS.glob("*") if p.stem not in KEY_FINGERPRINTS) if APT_KEYS.is_dir() else []
    for name in stray:
        report("error", "tools/apt-keys/%s" % name, 1, "no source of tools/host-packages.sh uses this key")
    if len(problems) == before:
        print("OK    %s: %d packages, %d of them pinned exactly, from keys recorded here. Podman on every host, "
              "rootless on %s" % (rel, len(entries), sum(1 for e in entries if e["rel"] == "="),
                                  ", ".join(sorted(rootless)) or "none"))


# A timer whose OnCalendar= names no zone runs in its host's own, which nothing
# here sets: a Pi left at UTC would back up at 14:00 in Sydney. Each names
# ${TZ}, from its host's .env, but Renovate's run and the image scan an hour
# after it, which name Sydney's in renovate/scripts/lib.sh whatever TZ says,
# and renovate/scripts/validate.sh holds to that form.
OWN_ZONE = {"renovate": ("${RENOVATE_RUN_AT}", "${RENOVATE_SCAN_AT}")}


# Each script a unit runs is started by systemd itself, which needs it
# executable: one committed without the bit fails every run as 203/EXEC.
STARTED = re.compile(r'\$\{ROOT\}/(scripts/[\w.-]+\.sh)\b|\$\(cd "\$\{ROOT\}/\.\." && pwd\)/(tools/[\w.-]+\.sh)\b')
# What the VMs' schedule.sh write their units with, which names the scripts of
# tools/ their units run.
SCHEDULE_LIB = "tools/schedule-vm.sh"


def cmd_schedules():
    count, scripts, before = 0, set(), len(problems)
    for d in DIRS:
        rel = "%s/scripts/schedule.sh" % d
        if not (ROOT / rel).is_file():
            report("error", rel, 1, "missing: each host installs its timers with it")
            continue
        for n, line in enumerate((ROOT / rel).read_text(encoding="utf-8").split("\n"), 1):
            if line.lstrip().startswith(("#", "source ")):
                continue
            for m in STARTED.finditer(line):
                name = "%s/%s" % (d, m.group(1)) if m.group(1) else m.group(2)
                scripts.add(name)
                if not (ROOT / name).is_file():
                    report("error", rel, n, "a unit runs %s, which is missing" % name)
                elif not os.access(ROOT / name, os.X_OK):
                    report("error", rel, n, "a unit runs %s, which is not executable, so systemd cannot start it: "
                           "git add --chmod=+x %s" % (name, name))
            for m in re.finditer(r"OnCalendar=([^\"\n]*)", line):
                count += 1
                value = m.group(1).strip()
                if not value.endswith(" ${TZ}") and value not in OWN_ZONE.get(d, ()):
                    report("error", rel, n, "OnCalendar=%s names no zone, so it runs in the host's own, which "
                           "nothing here sets: end it with ${TZ}" % value)
    for m in re.finditer(r"^[^#\n]*\$\{STACK_TOOLS\}/([\w.-]+\.sh) \$\{ROOT\}", (ROOT / SCHEDULE_LIB).read_text(
            encoding="utf-8"), re.M):
        scripts.add("tools/" + m.group(1))
        if not os.access(ROOT / "tools" / m.group(1), os.X_OK):
            report("error", SCHEDULE_LIB, 1, "a unit runs tools/%s, which is missing or not executable, so systemd "
                   "cannot start it" % m.group(1))
    if not count:
        report("error", "gateway/scripts/schedule.sh", 1, "no OnCalendar= in any schedule.sh: the pattern this "
               "check reads has changed")
    elif len(problems) == before:
        print("OK    %d schedules the hosts' schedule.sh write, each naming its zone, and the %d scripts their "
              "units run, each executable" % (count, len(scripts)))
    sandboxed()


# A unit that carries tools/unit-sandbox.conf runs no container, as Podman
# needs the namespaces, devices and new privileges it takes away. Each unit a
# schedule.sh writes with ${SANDBOX} is read for its Exec lines, and each
# script one runs for a call to Podman. A script reached only through a
# library it sources is not read. A VM's writes them by calling SCHEDULE_LIB:
# a service handed ${SANDBOX} runs its third argument, and SANDBOX_CALLS says
# what the units the library gives the sandbox itself run, an argument's
# place or the script.
SANDBOX_CONF = "tools/unit-sandbox.conf"
HEREDOC = re.compile(r"<<\s*'?(\w+)'?\n(.*?)\n\1\n", re.S)
RUNS_PODMAN = re.compile(r"\bpodman\b|\bpm\b|stack\.sh|\$\{KUMAPUSH\}")
SANDBOX_CALLS = {"schedule_begin": (1,), "offbox_timers": (1, "${STACK_TOOLS}/offbox-verify.sh")}
SCHEDULE_CALL = re.compile(r"^ *(service|%s) (?:.*\\\n)*.*$" % "|".join(SANDBOX_CALLS), re.M)


def sandbox_units(text):
    """Each unit with the sandbox a schedule.sh writes: where, whether the
    script has read SANDBOX_CONF by then, and what the unit runs."""
    for m in HEREDOC.finditer(text):
        if "${SANDBOX}" in m.group(2):
            yield m.start(), "SANDBOX=" in text[:m.start()], [
                x for x in m.group(2).split("\n") if x.startswith("Exec") or x == "${KUMAPUSH}"]
    for m in SCHEDULE_CALL.finditer(text):
        words = shlex.split(m.group(0).replace("\\\n", " "))
        runs = SANDBOX_CALLS.get(words[0], (3,) if "${SANDBOX}" in words else ())
        for script in runs:
            yield m.start(), True, ["ExecStart=" + (words[script] if isinstance(script, int) else script)]


def sandboxed():
    before, units = len(problems), 0
    conf = ROOT / SANDBOX_CONF
    if not conf.is_file():
        report("error", SANDBOX_CONF, 1, "missing: each host's schedule.sh reads it")
        return
    for n, line in enumerate(conf.read_text(encoding="utf-8").split("\n"), 1):
        if line and not line.startswith("#") and not re.fullmatch(r"[A-Z][A-Za-z]+=\S.*", line):
            report("error", SANDBOX_CONF, n, "%r is not a directive: schedule.sh writes every line but comments "
                   "and blank ones into a unit" % line)
    given = re.findall(r"^[^#\n]*\$\{SANDBOX\}", (ROOT / SCHEDULE_LIB).read_text(encoding="utf-8"), re.M)
    if len(given) != sum(len(runs) for runs in SANDBOX_CALLS.values()):
        report("error", SCHEDULE_LIB, 1, "it writes ${SANDBOX} into %d units, not the ones SANDBOX_CALLS in "
               "tools/estate.py lists: name there what each runs" % len(given))
    for d in DIRS:
        rel = "%s/scripts/schedule.sh" % d
        path = ROOT / rel
        if not path.is_file():
            continue
        text = path.read_text(encoding="utf-8")
        for start, read, execs in sandbox_units(text):
            units += 1
            line = text.count("\n", 0, start) + 1
            if not read:
                report("error", rel, line, "a unit names ${SANDBOX} before the script reads %s" % SANDBOX_CONF)
            for exec_line in execs:
                if RUNS_PODMAN.search(exec_line):
                    report("error", rel, line, "a unit with the sandbox runs Podman in %s, which the sandbox "
                           "stops: take ${SANDBOX} out of it" % exec_line)
                    continue
                cmd = exec_line.split("=", 1)[-1].lstrip("-").split()[0] if "=" in exec_line else ""
                script = re.sub(r'^(\$\{(?:STACK_TOOLS|tools)\}|\$\(cd "\$\{ROOT\}/\.\." && pwd\)/tools)/', "tools/", cmd)
                script = re.sub(r"^\$\{ROOT\}/", d + "/", script)
                if script.startswith(("tools/", d + "/")) and (ROOT / script).is_file():
                    code = [x for x in (ROOT / script).read_text(encoding="utf-8").split("\n")
                            if not x.lstrip().startswith("#")]
                    if any(RUNS_PODMAN.search(x) for x in code):
                        report("error", rel, line, "a unit with the sandbox runs %s, and it calls Podman, which the "
                               "sandbox stops: take ${SANDBOX} out of it" % script)
    if not units:
        report("error", SANDBOX_CONF, 1, "no schedule.sh writes ${SANDBOX} into a unit: the pattern this check "
               "reads has changed")
    elif len(problems) == before:
        print("OK    %d units the hosts' schedule.sh write carry %s, and none runs Podman" % (units, SANDBOX_CONF))


WORKFLOW_FORK_TRIGGERS = ("pull_request_target", "workflow_run")


def cmd_workflows():
    """Each workflow read line by line, as the standard library holds no YAML
    parser, and the workflows here keep to block style. An action is pinned
    by its commit's full SHA and an image by its digest, since a tag can be
    moved under the pin. The top grants reading at most, a job asking for
    more itself. No trigger runs a fork's code beside this repository's
    secrets. No repository variable is read, as a run's log prints it. No
    ${{ }} stands in a script, where a value becomes shell code, and a
    checkout leaves no token in .git/config for the steps after it."""
    files = tracked(".github/workflows/*.yml") + tracked(".github/workflows/*.yaml")
    before = len(problems)
    for rel in files:
        lines = (ROOT / rel).read_text(encoding="utf-8").split("\n")
        code = [re.sub(r"(^|\s)#.*$", "", line).rstrip() for line in lines]
        top = [n for n, line in enumerate(code) if re.match(r"permissions:", line)]
        if not top:
            report("error", rel, 1, "no permissions: at the top, so each job holds the token's default grants, "
                   "which may write: give the top contents: read, and a job that needs more its own")
        for n in top:
            value = code[n].split(":", 1)[1].strip()
            grants = [value] if value else []
            for line in code[n + 1:]:
                if line and not line.startswith(" "):
                    break
                if line.strip():
                    grants.append(line.strip())
            loose = [g for g in grants if g not in ("{}",) and not re.fullmatch(r"[\w-]+:\s*(read|none)", g)]
            if loose:
                report("error", rel, n + 1, "the top grants %s, which every job then holds: grant reading here "
                       "and more only in the job that needs it" % ", ".join(loose))
        for n, line in enumerate(code):
            m = re.match(r"^\s*(%s)\s*:" % "|".join(WORKFLOW_FORK_TRIGGERS), line)
            if m:
                report("error", rel, n + 1, "%s runs with this repository's secrets for an event a fork can "
                       "start: use pull_request, which gives a fork's change a token that reads alone" % m.group(1))
            m = re.search(r"\$\{\{[^}]*\bvars(?:\.|\[\s*['\"])(\w+)", line)
            if m:
                report("error", rel, n + 1, "%s is a repository variable, which each run's log prints for anyone "
                       "to read: make it a secret" % m.group(1))
            m = re.match(r"^\s*(?:-\s+)?uses:\s*['\"]?([^\s'\"]+)", line)
            if m:
                ref = m.group(1)
                if ref.startswith("./"):
                    pass
                elif ref.startswith("docker://"):
                    if not re.search(r"@sha256:[0-9a-f]{64}$", ref):
                        report("error", rel, n + 1, "%s is not pinned by digest" % ref)
                elif not re.fullmatch(r"[^@]+@[0-9a-f]{40}", ref):
                    report("error", rel, n + 1, "%s is not pinned by a commit's full SHA, so a tag moved under "
                           "it runs another action with this job's token" % ref)
            for ref in re.findall(r"\b(?:docker\.io|ghcr\.io|quay\.io|registry\.k8s\.io)/[\w./-]+:[\w.-]+(?:@\S+)?",
                                  line):
                if not re.search(r"@sha256:[0-9a-f]{64}$", ref):
                    report("error", rel, n + 1, "%s is not pinned by digest" % ref)
        # Scripts: a run: line's own text, or the block it opens.
        n = 0
        while n < len(code):
            m = re.match(r"^(\s*(?:-\s+)?)run:\s*(.*)$", code[n])
            if not m:
                n += 1
                continue
            col, value = len(m.group(1)), m.group(2)
            body = [(n, value)]
            if re.fullmatch(r"[|>][-+]?\d*", value):
                body = []
                k = n + 1
                while k < len(code) and (not code[k].strip() or len(code[k]) - len(code[k].lstrip()) > col):
                    body.append((k, lines[k]))
                    k += 1
                n = k
            else:
                n += 1
            for k, text in body:
                if "${{" in text:
                    report("error", rel, k + 1, "${{ }} in a script becomes shell code before the shell reads it: "
                           "pass the value through env: and quote it as a variable")
        # A checkout's step, from its dash to the next step or the step list's
        # end, must say persist-credentials: false.
        for n, line in enumerate(code):
            m = re.match(r"^(\s*)(-\s+)?uses:\s*['\"]?actions/checkout@", line)
            if not m:
                continue
            col = len(m.group(1)) + len(m.group(2) or "")
            start = n
            if not m.group(2):
                while start > 0 and not re.match(r"^\s{%d}-\s" % (col - 2), code[start]):
                    start -= 1
            end = start + 1
            while end < len(code) and not re.match(r"^\s{%d}-\s" % (col - 2), code[end]) and (
                    not code[end].strip() or len(code[end]) - len(code[end].lstrip()) >= col):
                end += 1
            if not any(re.match(r"^\s*persist-credentials:\s*false\s*$", t) for t in code[start:end]):
                report("error", rel, n + 1, "this checkout leaves the job's token in .git/config, where every "
                       "later step can read it: give it persist-credentials: false")
    if not files:
        report("error", ".github/workflows", 1, "no workflow found: the pattern this check reads has changed")
    elif len(problems) == before:
        print("OK    %d workflows: actions pinned by commit and images by digest, reading at the top, no fork's "
              "trigger, no repository variable, no ${{ }} in a script and no token left by a checkout" % len(files))


def _order(c):
    """dpkg's weight of one character of a version: '~' below the end, letters
    below everything else (lib/dpkg/version.c, order())."""
    if c == "~":
        return -1
    if c.isdigit() or not c:
        return 0
    if c.isalpha():
        return ord(c)
    return ord(c) + 256


def _verrevcmp(a, b):
    """dpkg's comparison of two upstream versions or two revisions
    (lib/dpkg/version.c, verrevcmp())."""
    i = j = 0
    while i < len(a) or j < len(b):
        while (i < len(a) and not a[i].isdigit()) or (j < len(b) and not b[j].isdigit()):
            ac = _order(a[i]) if i < len(a) else 0
            bc = _order(b[j]) if j < len(b) else 0
            if ac != bc:
                return ac - bc
            i, j = i + 1, j + 1
        while i < len(a) and a[i] == "0":
            i += 1
        while j < len(b) and b[j] == "0":
            j += 1
        first = 0
        while i < len(a) and a[i].isdigit() and j < len(b) and b[j].isdigit():
            first = first or ord(a[i]) - ord(b[j])
            i, j = i + 1, j + 1
        if i < len(a) and a[i].isdigit():
            return 1
        if j < len(b) and b[j].isdigit():
            return -1
        if first:
            return first
    return 0


def deb_compare(a, b):
    """Below zero, zero or above as Debian version a sorts below, with or
    above b, as dpkg --compare-versions does."""
    def split(v):
        epoch, _, rest = v.partition(":") if ":" in v else ("0", "", v)
        upstream, _, revision = rest.rpartition("-") if "-" in rest else (rest, "", "")
        return int(epoch), upstream, revision
    ea, ua, ra = split(a)
    eb, ub, rb = split(b)
    return (ea - eb) or _verrevcmp(ua, ub) or _verrevcmp(ra, rb)


def unrebuilt(ver):
    """A version without a rebuild's +bN, which differs between amd64 and
    arm64 and which the source's own build sorts below."""
    return re.sub(r"\+b\d+$", "", ver)


def unxz(raw, limit=256 * 1024 * 1024):
    """An xz stream decompressed, refused past limit bytes: Debian's largest
    index, trixie's main suite, is some 50 MB, and a stream that would expand
    past the limit is a broken or hostile one, which would otherwise take the
    Pi's memory with it."""
    out = lzma.LZMADecompressor()
    data = out.decompress(raw, max_length=limit)
    if not out.eof or out.unused_data:
        raise ValueError("an index that is not one whole xz stream under %d MiB" % (limit // 1048576))
    return data


def fetch_index(url, cache):
    """One Packages.xz, decompressed. With a cache directory, kept there with
    its ETag and asked again only whether it changed."""
    key = hashlib.sha256(url.encode()).hexdigest()[:24]
    body = meta = None
    req = urllib.request.Request(url, headers={"User-Agent": "selfhost-estate-floors/1"})
    if cache:
        body, meta = cache / (key + ".xz"), cache / (key + ".etag")
        if body.is_file() and meta.is_file():
            req.add_header("If-None-Match", meta.read_text(encoding="ascii").strip())
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            raw = r.read(64 * 1024 * 1024)
            etag = r.headers.get("ETag") or ""
    except urllib.error.HTTPError as e:
        if e.code != 304 or not body:
            raise
        raw, etag = body.read_bytes(), None
    data = unxz(raw)
    if cache and etag:
        tmp = cache / (key + ".tmp")
        tmp.write_bytes(raw)
        tmp.replace(body)
        meta.write_text(etag, encoding="ascii")
    return data.decode("utf-8", "replace")


def archive_newest(wanted, cache, suites=DEBIAN_SUITES):
    """Each wanted package's newest build in suites that every one of
    DEBIAN_ARCHES has, without a rebuild's +bN: what a floor can be raised to
    with every host still able to meet it."""
    per_arch = {a: {} for a in DEBIAN_ARCHES}
    for arch in DEBIAN_ARCHES:
        for _, url in suites:
            pkg = None
            for line in fetch_index(url % arch, cache).split("\n"):
                if line.startswith("Package: "):
                    pkg = line[9:].strip()
                elif line.startswith("Version: ") and pkg in wanted:
                    ver = unrebuilt(line[9:].strip())
                    have = per_arch[arch].get(pkg)
                    if have is None or deb_compare(ver, have) > 0:
                        per_arch[arch][pkg] = ver
                elif not line:
                    pkg = None
    out = {}
    for pkg in wanted:
        vers = [per_arch[a].get(pkg) for a in DEBIAN_ARCHES]
        if all(vers):
            out[pkg] = min(vers, key=functools.cmp_to_key(deb_compare))
    return out


def debian_stable():
    """Debian's stable release, its codename and version, from the head of
    the archive's Release file."""
    head = fetch_text(DEBIAN_STABLE, 4096)
    fields = dict(line.split(": ", 1) for line in head.split("\n")[:24] if ": " in line)
    codename, version = (fields.get(k, "").strip() for k in ("Codename", "Version"))
    if not re.fullmatch(r"[a-z]+", codename) or not re.fullmatch(r"\d+(\.\d+)*", version):
        raise ValueError("%s names no Codename and Version" % DEBIAN_STABLE)
    return {"codename": codename, "version": version}


def fetch_text(url, limit=1024 * 1024):
    req = urllib.request.Request(url, headers={"User-Agent": "selfhost-estate-floors/1"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read(limit).decode("utf-8", "replace")


def build_key(build):
    """A cloud image build's order: its date, then its serial."""
    return tuple(int(n) for n in build.split("-"))


def cmd_vm_image(write):
    rel = "gateway/scripts/proxmox-vm.sh"
    text = (ROOT / rel).read_text(encoding="utf-8")
    url, have = VM_IMAGE.search(text), VM_SUM.search(text)
    if not url or not have:
        report("error", rel, 1, "names no IMAGE_URL in Debian's cloud images with an IMAGE_SHA512 beside it")
        return
    at = text[:have.start()].count("\n") + 1
    base, name, build = url.group(1).rsplit("/", 1)[0], url.group(4), url.group(3)
    try:
        sums = fetch_text(base + "/SHA512SUMS")
        listing = "" if write else fetch_text("https://cloud.debian.org/images/cloud/%s/" % url.group(2))
    except (OSError, ValueError) as exc:
        report("error", rel, at, "Debian's cloud images were not read: %s" % exc)
        return
    want = next((f[0] for f in (line.split() for line in sums.splitlines())
                 if f[1:] == [name] and re.fullmatch(r"[0-9a-f]{128}", f[0])), None)
    if want is None:
        report("error", rel, at, "%s/SHA512SUMS names no %s" % (base, name))
    elif want == have.group(1):
        print("OK    %s: IMAGE_SHA512 is %s's in Debian's SHA512SUMS" % (rel, name))
    elif write:
        (ROOT / rel).write_text(text[:have.start(1)] + want + text[have.end(1):], encoding="utf-8")
        print("OK    %s: IMAGE_SHA512 set to %s's from Debian's SHA512SUMS" % (rel, name))
    else:
        report("error", rel, at, "IMAGE_SHA512 is not %s's in %s/SHA512SUMS, which gives %s...: "
               "python3 tools/estate.py vm-image --write sets it" % (name, base, want[:16]))
    builds = re.findall(r'href="(\d{8}-\d+)/"', listing)
    newest = max(builds, key=build_key) if builds else build
    if build_key(newest) > build_key(build):
        report("warning", rel, at - 1, "Debian's newest %s cloud image is %s and IMAGE_URL names %s: Renovate "
               "proposes it in a month's first week" % (url.group(2), newest, build))


def cmd_floors(write, as_json, cache):
    rel = "tools/host-packages.txt"
    floors = [e for e in host_packages() if e["src"] in FLOOR_SOURCES]
    if cache:
        cache = pathlib.Path(cache)
        cache.mkdir(parents=True, exist_ok=True)
    now = datetime.datetime.now(datetime.UTC).replace(microsecond=0).isoformat().replace("+00:00", "Z")
    try:
        newest = {}
        for src, suites in FLOOR_SOURCES.items():
            newest.update({(src, k): v for k, v in
                           archive_newest({e["pkg"] for e in floors if e["src"] == src}, cache, suites).items()})
        stable = debian_stable()
    except (OSError, ValueError, lzma.LZMAError) as exc:
        if as_json:
            print(json.dumps({"version": 1, "checked": now, "error": "the archive was not read: %s" % exc}))
        report("error", rel, 1, "Debian's archive was not read: %s" % exc)
        return
    behind, above, current = [], [], 0
    for e in floors:
        have = newest.get((e["src"], e["pkg"]))
        if have is None:
            report("error", rel, e["line"], "%s is in no index of %s for %s" % (
                e["pkg"], ", ".join(s for s, _ in FLOOR_SOURCES[e["src"]]), " and ".join(DEBIAN_ARCHES)))
            above.append({"package": e["pkg"], "floor": e["ver"], "archive": None})
        elif deb_compare(e["ver"], have) > 0:
            report("error", rel, e["line"], "%s's floor, %s, is above the archive's newest build on every "
                   "architecture, %s, so no host can meet it" % (e["pkg"], e["ver"], have))
            above.append({"package": e["pkg"], "floor": e["ver"], "archive": have})
        elif deb_compare(e["ver"], have) < 0:
            behind.append(dict(e, archive=have))
            newest[e["pkg"]] = have
        else:
            current += 1
    # One package listed for two sets of hosts, keepalived's way, is one
    # move: its lines rise together.
    names = sorted({b["pkg"] for b in behind})
    if as_json:
        print(json.dumps({"version": 1, "checked": now, "error": None, "floors": len({e["pkg"] for e in floors}),
                          "behind": [{"package": n, "floor": next(b["ver"] for b in behind if b["pkg"] == n),
                                      "archive": newest[n]} for n in names],
                          "above": above, "release": DEBIAN_RELEASE, "stable": stable}, sort_keys=True))
        return
    if stable["codename"] != DEBIAN_RELEASE:
        report("warning", rel, 1, "Debian %s, %s, is Debian's stable release and the hosts run %s: "
               "docs/decisions.md sets when the estate moves" % (stable["version"], stable["codename"], DEBIAN_RELEASE))
    if write and behind:
        lines = PACKAGES.read_text(encoding="utf-8").split("\n")
        for b in behind:
            raw = lines[b["line"] - 1]
            m = re.search(r"(>=%s)(\s+)" % re.escape(b["ver"]), raw)
            new = ">=" + b["archive"]
            pad = max(1, len(m.group(1)) + len(m.group(2)) - len(new))
            lines[b["line"] - 1] = raw[:m.start()] + new + " " * pad + raw[m.end():]
        PACKAGES.write_text("\n".join(lines), encoding="utf-8")
    for n in names:
        b = next(x for x in behind if x["pkg"] == n)
        print("%-6s  %-18s %s -> %s" % ("raised" if write else "behind", n, b["ver"], b["archive"]))
    where = "%s on %s" % (", ".join(s for suites in FLOOR_SOURCES.values() for s, _ in suites),
                          " and ".join(DEBIAN_ARCHES))
    if write and behind:
        print("OK    %s: %d floors raised to the archive's newest build in %s. make reload on each host "
              "installs them" % (rel, len(names), where))
    elif behind:
        print("OK    %s: %d of Debian's %d floors under the archive's newest build in %s: python3 "
              "tools/estate.py floors --write raises them" % (rel, len(names), len({e["pkg"] for e in floors}), where))
    elif not above:
        print("OK    %s: every one of Debian's %d floors at the archive's newest build in %s"
              % (rel, len({e["pkg"] for e in floors}), where))


def main(argv):
    if not argv or argv[0] not in ("facts", "citations", "links", "operator", "typography", "parity", "postgres",
                                   "health", "examples", "diagrams", "digests", "packages", "schedules", "workflows",
                                   "sync-local-tags", "floors", "vm-image", "check"):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    cmd = argv[0]
    if cmd in ("facts", "check"):
        cmd_facts("--write" in argv[1:] and cmd == "facts")
    if cmd in ("citations", "check"):
        cmd_citations()
    if cmd in ("links", "check"):
        cmd_links()
    if cmd in ("operator", "check"):
        cmd_operator()
    if cmd in ("typography", "check"):
        cmd_typography()
    if cmd in ("parity", "check"):
        cmd_parity()
    if cmd in ("postgres", "check"):
        cmd_postgres()
    if cmd in ("health", "check"):
        cmd_health()
    if cmd in ("examples", "check"):
        cmd_examples()
    if cmd in ("diagrams", "check"):
        cmd_diagrams()
    if cmd in ("digests", "check"):
        cmd_digests()
    if cmd in ("packages", "check"):
        cmd_packages()
    if cmd in ("schedules", "check"):
        cmd_schedules()
    if cmd in ("workflows", "check"):
        cmd_workflows()
    if cmd == "sync-local-tags":
        cmd_sync_local_tags()
    if cmd == "floors":
        args = argv[1:]
        cache = args[args.index("--cache") + 1] if "--cache" in args[:-1] else None
        cmd_floors("--write" in args, "--json" in args, cache)
        if "--json" in args:
            return 0
    if cmd == "vm-image":
        cmd_vm_image("--write" in argv[1:])
    for w in warnings:
        print("WARN  " + w)
    for p in problems:
        print("FAIL  " + p)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
