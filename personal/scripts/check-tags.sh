#!/usr/bin/env bash
# Reports which pinned images have moved on upstream: tools/tagcheck.py, which
# says how, with what is this directory's own. It takes --json and --min-age
# DAYS, both for the gateway's dashboard. Exit 1 when a pin is behind,
# missing, not amd64, apart or unverified. With --json, 0 whatever it reports.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
[[ -r "${ROOT}/../tools/tagcheck.py" ]] || {
  echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}
exec python3 -I -B - "$@" <<'PY'
import json
import re
import sys
sys.path.insert(0, "../tools")
import tagcheck

# Pins held on purpose, each within a release line. The reason is also beside
# the pin in its stack file and in docs/decisions.md.
HELD = {
    "docker.io/library/postgres": (r"^19\.", "a major moves once its data is carried to a new cluster, not with a tag"),
    "docker.io/postgis/postgis": (r"^19-3\.7-", "Postgres's major as above, and PostGIS's minor changes the database's"
                                                " own functions, which nothing takes back"),
    "docker.io/library/node": (r"^26\.", "the household job is built and tested on Node 26, an LTS line from"
                                         " 2026-10-28, in maintenance from 2027-10-20"),
}

# What else must move with a pin, said beside it when it is behind.
WITH = {
    "docker.io/freikin/dawarich": "each start migrates its database, and never back. Read its changelog for a change to"
                                  " /setup, to the phones' paths and to the settings scripts/validate.sh holds",
    "docker.io/actualbudget/actual-server": "move @actual-app/api in tools/household (package.json and its lock)"
                                            " and the personal-household tag in stacks/budget.yaml with it",
    "docker.io/bellamy/wallos": "move the personal-wallos tag in stacks/subscriptions.yaml with it",
    "ghcr.io/elie222/inbox-zero": "move the personal-inbox-zero tag in stacks/inbox.yaml with it, then build:"
                                  " the build checks the pages and runs the helpers tests on the new release",
}

check = tagcheck.Check("personal", "amd64", held=HELD, moves_with=WITH)
for ref in tagcheck.pins("personal", also=[tagcheck.named("scripts/smoke.sh", "PROBE")],
                         dockerfiles="tools/*/Dockerfile"):
    check.image(ref)

# The household job runs the budget engine itself through @actual-app/api,
# which one release apart from the server can refuse its sync messages or its
# migrations. Its version in package.json and in the lock npm installs from,
# the server pin and the job image tag that says which server it was built
# for must all be one.
label, where, pin = "household lockstep", "stacks/budget.yaml, tools/household", ""
try:
    budget = open("stacks/budget.yaml", encoding="utf-8").read()
    found = {
        "actual-server": re.search(r"(?m)^\s+image:\s*docker\.io/actualbudget/actual-server:([^\s@]+)", budget).group(1),
        "personal-household": re.search(r"(?m)^\s+image:\s*personal-household:(\S+)", budget).group(1),
        "package.json": json.load(open("tools/household/package.json"))["dependencies"]["@actual-app/api"],
        "package-lock.json": json.load(open("tools/household/package-lock.json"))
                             ["packages"]["node_modules/@actual-app/api"]["version"],
    }
    pin = found["actual-server"]
    if len(set(found.values())) == 1:
        check.told("ok", "%s (%s)" % (label, where), pin, label, where, pin, "current",
                   note="the server, the job image tag, package.json and its lock agree")
    else:
        check.unverified("%s (%s)" % (label, where), label, where, pin,
                         "apart: " + ", ".join("%s %s" % kv for kv in found.items()), "!!")
except Exception as exc:                                  # noqa: BLE001 - report, count
    check.unverified("%s (%s)" % (label, where), label, where, pin, "could not read: %s" % exc)
sys.exit(check.finish())
PY
