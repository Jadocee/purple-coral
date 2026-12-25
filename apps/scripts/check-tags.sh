#!/usr/bin/env bash
# Reports which pinned images have moved on upstream: tools/tagcheck.py, which
# says how, with what is this directory's own. It takes --json and --min-age
# DAYS, both for the gateway's dashboard. Exit 1 when a pin is behind,
# missing, not amd64 or unverified. With --json, 0 whatever it reports.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
[[ -r "${ROOT}/../tools/tagcheck.py" ]] || {
  echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}
exec python3 -I -B - "$@" <<'PY'
import sys
sys.path.insert(0, "../tools")
import tagcheck

# What else must move with a pin, said beside it when it is behind.
WITH = {
    "docker.io/bentopdfteam/bentopdf-simple": "move the apps-bentopdf tag in stacks/tools.yaml with it, and the"
                                              " packages images/bentopdf/Dockerfile adds to those the release names",
    "docker.io/searxng/searxng": "move the apps-searxng tag in stacks/search.yaml with it",
    "docker.io/sharevb/it-tools": "move the apps-it-tools tag in stacks/tools.yaml with it",
    "docker.io/dgtlmoon/changedetection.io": "move the apps-changedetection tag in stacks/extras.yaml with it, and the"
                                             " scripts images/changedetection/Dockerfile adds to those the diff page names",
}

# SearXNG tags every merge by its day and commit, and IT-Tools releases by
# their day. The release notes of both are worth reading at every bump.
check = tagcheck.Check("apps", "amd64", moves_with=WITH,
                       by_date=("docker.io/searxng/searxng", "docker.io/sharevb/it-tools"))
for ref in tagcheck.pins("apps", also=[tagcheck.named("scripts/smoke.sh", "PROBE")]):
    check.image(ref)
sys.exit(check.finish())
PY
