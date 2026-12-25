#!/usr/bin/env bash
# The gateway's web front in the images its stacks pin, in throwaway
# containers on no network. First gw-waker's page: whether a request already
# in its file, of a moment ago, an hour ago, an hour ahead or no time at all,
# holds back the one that wakes the Proxmox host. Each case states what it
# expects, and the run exits 1 if any does not hold. Run it when
# gateway/config/static/waker/cgi-bin/wake or busybox's pin changes (the
# estate's AGENTS.md, section 6).
#
#   tests/gateway-web.sh   needs Podman or Docker
set -uo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
needs_engine
BUSYBOX="$(sed -n 's/^ *image: *\(docker.io\/library\/busybox:[^ ]*\).*/\1/p' "${ROOT}/gateway/stacks/core.yaml" | head -n 1)"

section "1. the page that wakes the Proxmox host"
# As gw-waker runs it: nobody, on a read-only root. A line for each request
# found, with whether the page left it there.
out="$("${engine}" run --rm -i --network none --user 65534:65534 --read-only --cap-drop ALL --tmpfs /run/wake:mode=1777 \
  -v "${ROOT}/gateway/config/static/waker:/www:ro" "${BUSYBOX}" sh -s 2>&1 <<'ASK'
for found in none moment hour ahead torn; do
  rm -f /run/wake/request
  case "${found}" in
    none) was="" ;;
    moment) was=$(($(date +%s) - 3)) ;;
    hour) was=$(($(date +%s) - 3600)) ;;
    ahead) was=$(($(date +%s) + 3600)) ;;
    torn) was="17664x" ;;
  esac
  [ -z "${was}" ] || echo "${was}" >/run/wake/request
  /www/cgi-bin/wake | grep -q '^Retry-After: 20' || echo "${found}: no page"
  is=""
  read -r is </run/wake/request
  [ "${is}" = "${was}" ] && echo "${found}: held back" || echo "${found}: written"
done
ASK
)"
expect "the first request is written" has "${out}" "none: written"
expect "one three seconds after another is not" has "${out}" "moment: held back"
expect "one an hour after another is" has "${out}" "hour: written"
expect "one stamped an hour ahead of the clock holds nothing back" has "${out}" "ahead: written"
expect "nor does one that is no time" has "${out}" "torn: written"
expect "each request got the page" lacks "${out}" "no page"

finish
