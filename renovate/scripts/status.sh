#!/usr/bin/env bash
# The Renovate VM's state, for the gateway's dashboard: one JSON document,
# saying how the weekly run last went and when, when it runs next, when a run
# last ended well, and what Renovate proposes on GitHub as the last refresh
# found it (the gateway's docs/04-services.md, "Renovate on the dashboard").
#
#   status.sh            print the document. It is all the gateway's key may
#                        run: host-prep.sh writes it as that key's command in
#                        renovate-status's authorized_keys, with restrict, so
#                        whatever the Pi asks for, this runs, with no
#                        terminal, forwarding or agent. It reads systemd and
#                        one file, as any account may, and no secret.
#   status.sh --refresh  as root, after each run and every six hours: ask
#                        GitHub, with RENOVATE_TOKEN in a header as Renovate
#                        sends it, which pull requests are open on Renovate's
#                        branches and how many moves its dashboard holds for
#                        approval, and keep the answer, which holds no
#                        secret, where the first mode reads it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STATE=/var/lib/selfhost-renovate
PROPOSALS="${STATE}/proposals.json"

case "${1:-}" in
  "") MODE=print ;;
  --refresh) MODE=refresh ;;
  *) echo "Usage: $0 [--refresh]" >&2; exit 2 ;;
esac

if [[ "${MODE}" == print ]]; then
  # Unix times, '@' and seconds, or nothing where a unit has none yet. The
  # timer's next run is a calendar time, which systemctl show writes in the
  # local zone whatever --timestamp asks, so it comes from list-timers' JSON,
  # in microseconds.
  show() { systemctl show --timestamp=unix --value -p "$2" "$1" 2>/dev/null || true; }
  stamp="$(stat -c %Y "${STATE}/last-success" 2>/dev/null || true)"
  env -i PATH=/usr/bin:/bin ACTIVE="$(show renovate-run.service ActiveState)" \
    RESULT="$(show renovate-run.service Result)" \
    STARTED="$(show renovate-run.service ExecMainStartTimestamp)" \
    ENDED="$(show renovate-run.service ExecMainExitTimestamp)" \
    TIMERS="$(systemctl list-timers --all --output=json renovate-run.timer 2>/dev/null || true)" STAMP="${stamp}" \
    python3 -I - "${PROPOSALS}" <<'PY'
import datetime, json, os, sys

def iso(raw):
    """A Unix time, as systemctl's '@' form or seconds, in UTC, or None without one."""
    raw = (raw or "").strip().lstrip("@")
    try:
        t = int(raw.split(".")[0])
    except ValueError:
        return None
    if t <= 0:
        return None
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).isoformat().replace("+00:00", "Z")

env = os.environ
started, ended = iso(env.get("STARTED")), iso(env.get("ENDED"))
try:
    timers = json.loads(env.get("TIMERS") or "[]")
    following = next((int(t.get("next") or 0) // 1000000 for t in timers
                      if isinstance(t, dict) and t.get("unit") == "renovate-run.timer"), 0)
except (ValueError, TypeError):
    following = 0
if env.get("ACTIVE") in ("activating", "deactivating"):
    state = "running"
elif not started:
    state = "never"
elif env.get("RESULT") == "success":
    state = "succeeded"
else:
    state = "failed"
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        proposals = json.load(f)
    if not isinstance(proposals, dict):
        raise ValueError
except (OSError, ValueError):
    proposals = {"refreshed": None, "error": "not refreshed yet"}
now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
print(json.dumps({
    "version": 1,
    "generated": now.isoformat().replace("+00:00", "Z"),
    "run": {"state": state, "result": env.get("RESULT") or None, "started": started, "ended": ended},
    "last_success": iso(env.get("STAMP")),
    "next": iso(str(following)),
    "proposals": proposals,
}, ensure_ascii=True, sort_keys=True))
PY
  exit 0
fi

# --- --refresh ---------------------------------------------------------------
[[ ${EUID} -eq 0 ]] || { echo "--refresh runs as root, which alone may read .env." >&2; exit 1; }
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"
API="${STATUS_GITHUB_API:-https://api.github.com}"
mkdir -p "${STATE}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

# The answer goes where status.sh reads it, replaced by a rename, so a read
# meets the old file or the new one, never half of one. Mode 0644: it names
# pull requests and no secret, and renovate-status reads it.
keep() {
  python3 -I -c 'import json, os, sys
doc = json.loads(sys.stdin.read())
tmp = sys.argv[1] + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(doc, f, ensure_ascii=True, sort_keys=True)
    f.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, sys.argv[1])' "${PROPOSALS}"
}
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
failed() {
  python3 -I -c 'import json, sys; print(json.dumps({"refreshed": sys.argv[1], "error": sys.argv[2]}))' \
    "${now}" "$1" | keep
  echo "$1" >&2
  # A refresh that could not ask GitHub says so on the dashboard. The daily
  # smoke test is what alerts on the token.
  exit 0
}
[[ -n "${RENOVATE_TOKEN:-}" ]] || failed "RENOVATE_TOKEN is empty"
[[ "${RENOVATE_REPOSITORY:-}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || failed "RENOVATE_REPOSITORY is not owner/name"
follow_rename "${API}"

# GitHub is asked as smoke.sh asks it: the token in a header from curl's
# standard input, never an argument every local account could read.
ask() {
  printf 'header = "Authorization: Bearer %s"\n' "${RENOVATE_TOKEN}" |
    curl -K - -sS -m 30 -o "${work}/$2" -w '%{http_code}' -H 'Accept: application/vnd.github+json' \
      -H 'X-GitHub-Api-Version: 2022-11-28' "${API}/repos/${RENOVATE_REPOSITORY}/$1" 2>"${work}/$2.err" || true
}
code="$(ask 'pulls?state=open&per_page=100' pulls.json)"
[[ "${code}" == 200 ]] || failed "GitHub answered ${code:-nothing} for the open pull requests"
code="$(ask 'issues?state=open&per_page=100' issues.json)"
[[ "${code}" == 200 ]] || failed "GitHub answered ${code:-nothing} for the open issues"

# Renovate's branches, its base and its dashboard's title as renovate.json5,
# at the checkout's root, sets them. Renovate's defaults where it sets none.
if ! answer="$(NOW="${now}" REPO="${RENOVATE_REPOSITORY}" python3 -I - "${ROOT}/../renovate.json5" "${work}/pulls.json" "${work}/issues.json" \
                 2>"${work}/read.err" <<'PY'
import json, os, re, sys

try:
    config = open(sys.argv[1], encoding="utf-8").read()
except OSError:
    config = ""

def setting(name, default):
    m = re.search(r"(?m)^\s*%s:\s*\"([^\"]+)\"" % name, config)
    return m.group(1) if m else default

prefix = setting("branchPrefix", "renovate/")
bases = re.search(r"(?m)^\s*baseBranchPatterns:\s*\[\s*\"([^\"]+)\"", config)
base = bases.group(1) if bases else None
board = re.search(r"dependencyDashboard:\s*\{[^}]*title:\s*\"([^\"]+)\"", config, re.S)
title = board.group(1) if board else "Dependency Dashboard"

pulls = json.load(open(sys.argv[2], encoding="utf-8"))
issues = json.load(open(sys.argv[3], encoding="utf-8"))
# On a branch of this repository, never a fork's of the same name.
repo = os.environ["REPO"].lower()
mine = [p for p in pulls if isinstance(p, dict)
        and str(((p.get("head") or {}).get("repo") or {}).get("full_name", "")).lower() == repo
        and str((p.get("head") or {}).get("ref", "")).startswith(prefix)
        and (base is None or (p.get("base") or {}).get("ref") == base)]
labels = lambda p: {str(l.get("name")) for l in p.get("labels") or [] if isinstance(l, dict)}
dashboard = next((i for i in issues if isinstance(i, dict) and "pull_request" not in i
                  and i.get("title") == title), None)
# Renovate's own mark for a move held for approval, an unticked box
# (lib/workers/repository/dependency-dashboard.ts, pendingApprovalRe).
waiting = len(re.findall(r"(?m)^ - \[ \] <!-- approve-branch=\S+ -->", str((dashboard or {}).get("body") or "")))
print(json.dumps({
    "refreshed": os.environ["NOW"],
    "open": len(mine),
    "notes": sum("read-the-notes" in labels(p) for p in mine),
    "awaiting": waiting if dashboard else None,
    "pulls": [{"number": int(p.get("number") or 0), "title": str(p.get("title") or "")[:200]}
              for p in sorted(mine, key=lambda p: -int(p.get("number") or 0))[:20]],
}))
PY
)"; then
  failed "GitHub's answer could not be read: $(tail -n 1 "${work}/read.err" | cut -c1-160)"
fi
printf '%s\n' "${answer}" | keep
