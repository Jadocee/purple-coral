#!/usr/bin/env bash
# Reports which pinned images have moved on upstream: tools/tagcheck.py, which
# says how, with what is this directory's own. It takes --json and --min-age
# DAYS, both for the admin dashboard's Updates group
# (scripts/updates-summary.sh).
#
# Drift is reported, not failed: moving a pin is a decision. An image with no
# tag has no pin to drift from, so it fails the run.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
[[ -r "${ROOT}/../tools/tagcheck.py" ]] || {
  echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}
exec python3 -I -B - "$@" <<'PY'
import re
import sys
sys.path.insert(0, "../tools")
import tagcheck

# Pins held on purpose, each to the tags its pattern matches. The reason lives
# beside the pin in the stack file and in docs/decisions.md. This list only
# stops a decided question being re-asked daily.
HELD = {
    "docker.io/library/postgres": (r"^19\.", "a major moves with its release notes read and the upgrade run "
                                             "(scripts/pg-upgrade.sh), not with a tag"),
    "docker.io/ubuntu/squid": (r"-26\.04_edge$", "tracks the 26.04 LTS rock, as a 26.10 or 27.04 track is an "
                                                "interim base, not a supported upgrade"),
}

# The Pi runs linux/arm64, the scripts' throwaway container with the rest.
check = tagcheck.Check("gateway", "arm64", held=HELD)
for ref in tagcheck.pins("gw", also=[tagcheck.named("scripts/lib.sh", "HELPER_IMAGE")]):
    check.image(ref)

# A plugin pin is no image. The address images/traefik/Dockerfile fetches the
# CrowdSec plugin from names a Go module, and proxy.golang.org answers for any
# public one. Upper-case letters in a module path are escaped as !x there.
text = open("images/traefik/Dockerfile", encoding="utf-8").read()
for module, pin in zip(re.findall(r"(?m)^ADD\s.*https://plugins\.traefik\.io/public/download/(\S+)/\$\{PLUGIN_VERSION\}\s", text),
                       re.findall(r"(?m)^ARG PLUGIN_VERSION=(\S+)$", text)):
    base = "https://proxy.golang.org/%s/" % re.sub(r"[A-Z]", lambda m: "!" + m.group(0).lower(), module)
    name = module.rsplit("/", 1)[-1]
    try:
        with tagcheck.urllib.request.urlopen(base + "@v/list", timeout=tagcheck.TIMEOUT) as resp:
            listed = resp.read().decode().split()
        newer = sorted({v for v in listed + [tagcheck.fetch(base + "@latest")["Version"]]
                        if tagcheck.version(v) > tagcheck.version(pin) and not tagcheck.PRE.search(v)},
                       key=tagcheck.version, reverse=True)
    except Exception as exc:                              # noqa: BLE001 - report, count
        check.unverified("plugin " + name, name, module, pin, "could not query proxy.golang.org: %s" % exc)
        continue
    if newer:
        check.newer("plugin " + name, name, module, pin, newer,
                    lambda v: tagcheck.stamp(tagcheck.fetch(base + "@v/%s.info" % v).get("Time")),
                    lambda v: tagcheck.version(v)[:1] != tagcheck.version(pin)[:1])
    else:
        check.told("ok", "plugin " + name, "current (%s)" % pin, name, module, pin, "current")
check.finish()
sys.exit(1 if check.untagged and not check.json else 0)
PY
