#!/usr/bin/env bash
# Scans the estate's images for vulnerabilities a newer package fixes:
# weekly, by renovate-scan.timer an hour after Renovate's run, and by make
# scan. Trivy, compose.yaml's second job, runs rootless as the account
# renovate, once for each line of estate-images.txt, on the platform the line
# names, which is its host's (docs/decisions.md, "The estate's images are
# scanned here weekly").
#
#   scan.sh           the scan
#   scan.sh --clean   Trivy's databases and the scan's files removed, which
#                     the unit runs after every scan, however it ended
#
# The list is read from GitHub's default branch, the branch every host
# deploys, so a pin merged there is scanned before this checkout is pulled.
# This checkout's copy stands in when GitHub does not give it. Trivy's two
# databases are fetched for each scan, the Java index first, which keeps the
# disk's peak lowest, and removed after it: together they hold 3.3 GiB, and
# a week later they are stale. What Trivy found in each layer stays in its
# volume, so a week's scan reads only the layers a move brought.
#
# The first scan's findings are taken as known, silently. Those of a later
# scan that are not known are sent to ALERT_URL, and become known once
# delivered (scripts/findings.py). make findings lists them.
#
# Exits 1 when an image could not be scanned twice over, or the alert could
# not be delivered, so the unit fails and alert.sh reports it. What the scan
# did read counts all the same.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
require_root
load_env "${ROOT}/.env"

state=/var/lib/selfhost-renovate/scan
# Overridable only to test this script against a stand-in.
GITHUB_API="${SCAN_GITHUB_API:-https://api.github.com}"

# Without Trivy's image here, no scan has fetched a database since its
# pull, and the next scan's own clean, after its pull, removes any older.
clean() {
  local image
  image="$(COMPOSE_PROFILES=scan python3 "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --images 2>/dev/null | head -n1)"
  if [[ -n "${image}" ]] && pm image exists "${image}" 2>/dev/null; then
    stack_run --pull=never -- trivy clean --vuln-db --java-db --quiet </dev/null >/dev/null 2>&1 ||
      echo "Trivy's databases could not be removed, and hold 3.3 GiB until a scan removes them." >&2
  fi
  rm -rf -- "${state:?}"/work.*
}

case "${1:-}" in
  "") ;;
  --clean) clean; exit 0 ;;
  *) echo "usage: scan.sh [--clean]" >&2; exit 2 ;;
esac

command -v podman >/dev/null 2>&1 ||
  { echo "podman is missing: setup's packages step installs it." >&2; exit 1; }
install -d -m 0700 "${state}"
# Trivy's image as compose.yaml pins it, should a reload not have pulled it.
stack_pull scan || exit 1
# A scan killed before its own end may have left the databases.
clean
if ! why="$(scan_room)"; then
  echo "Nothing was scanned: ${why}." >&2
  exit 1
fi
work="$(mktemp -d "${state}/work.XXXXXX")" || exit 1
trap clean EXIT

# The list as GitHub's default branch holds it, with Renovate's token in a
# header on curl's standard input, as smoke.sh asks GitHub, never on its
# command line, where every local account could read it.
list="${work}/estate-images.txt"
from="GitHub's default branch"
if [[ -n "${RENOVATE_TOKEN:-}" && -n "${RENOVATE_REPOSITORY:-}" ]]; then
  follow_rename "${GITHUB_API}"
fi
if [[ -z "${RENOVATE_TOKEN:-}" || -z "${RENOVATE_REPOSITORY:-}" ]] ||
   ! printf 'header = "Authorization: Bearer %s"\n' "${RENOVATE_TOKEN}" |
     curl -K - -fsS -m 30 -o "${list}" -H 'Accept: application/vnd.github.raw+json' \
       -H 'X-GitHub-Api-Version: 2022-11-28' \
       "${GITHUB_API}/repos/${RENOVATE_REPOSITORY}/contents/renovate/estate-images.txt"; then
  cp estate-images.txt "${list}" || exit 1
  from="this checkout, as GitHub did not give it"
fi
plan="$(python3 -I scripts/findings.py plan "${list}")"
listed=$?
[[ -n "${plan}" ]] || { echo "The list from ${from} names no image to scan." >&2; exit 1; }
total="$(wc -l <<<"${plan}")"
echo "Scanning ${total} images, as the list in ${from} names them."

echo "Fetching Trivy's databases, the Java index first."
if ! stack_run trivy image --download-java-db-only --skip-version-check --quiet </dev/null ||
   ! stack_run trivy image --download-db-only --skip-version-check --quiet </dev/null; then
  echo "Trivy could not fetch its databases, so nothing was scanned." >&2
  exit 1
fi

# One image on one platform, by Trivy's own pull from the image's registry
# rather than Podman's, so that no image is kept here whole: its report goes
# to N.json, and what went wrong to N.err.
scan() {
  local n="$1" platform="$2" ref="$3"
  if stack_run trivy image --skip-db-update --skip-java-db-update --skip-version-check \
       --image-src remote --platform "${platform}" --scanners vuln --severity HIGH,CRITICAL \
       --ignore-unfixed --list-all-pkgs=false --format json --quiet --timeout 30m "${ref}" \
       </dev/null >"${work}/${n}.json" 2>"${work}/${n}.err"; then
    rm -f -- "${work}/${n}.err"
    return 0
  fi
  rm -f -- "${work}/${n}.json"
  return 1
}

# Each image once, then each that failed once more, after the rest: a
# registry that refused it a moment may answer by then.
failed=()
i=0
while IFS=$'\t' read -r n platform ref; do
  i=$((i + 1))
  if scan "${n}" "${platform}" "${ref}"; then
    echo "${i} of ${total}: ${ref%%@*} on ${platform}"
  else
    echo "${i} of ${total}: ${ref%%@*} on ${platform} was not scanned, and is tried again at the end: $(tail -n1 "${work}/${n}.err" 2>/dev/null | cut -c1-200)"
    failed+=("${n}"$'\t'"${platform}"$'\t'"${ref}")
  fi
done <<<"${plan}"
still=()
for entry in "${failed[@]}"; do
  IFS=$'\t' read -r n platform ref <<<"${entry}"
  scan "${n}" "${platform}" "${ref}" || still+=("${ref%%@*} on ${platform}")
done

if ! alert="$(python3 -I scripts/findings.py collect "${list}" "${work}" "${state}")"; then
  echo "What the scan found was not kept, for the reason above." >&2
  exit 1
fi
if [[ -n "${alert}" ]]; then
  printf '%s\n' "${alert}"
  if [[ -n "${ALERT_URL:-}" ]] && ! send_alert "${alert%%$'\n'*}" "$(hostname): ${alert#*$'\n'}"; then
    echo "The new findings were not delivered, so the next scan reports them again." >&2
    exit 1
  fi
fi
python3 -I scripts/findings.py commit "${state}" || exit 1

rc=0
if (( listed != 0 )); then
  echo "The list holds lines that name no image, given above, and those were not scanned." >&2
  rc=1
fi
if (( ${#still[@]} )); then
  echo "Not scanned, twice over, as make findings says why:" >&2
  printf '  %s\n' "${still[@]}" >&2
  rc=1
fi
exit "${rc}"
