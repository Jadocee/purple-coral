#!/usr/bin/env bash
# This VM's firewall: table inet renovate, rendered from .env, checked,
# applied, and put back unless 'keep' is typed from a session that still
# works (../tools/vm-firewall.sh).
#
#   --check   render and check only. Exit 0 when it matches what is loaded
#             and what the next boot loads
#
# Only table inet renovate is ever touched. Any other table sits beside it
# and is never flushed, snapshotted or restored from here, as on every host,
# where the rootful ones keep netavark's for Podman: a restore of the whole
# ruleset would bring back such rules as they were before the containers
# started since.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

# shellcheck disable=SC2034  # read by ../tools/vm-firewall.sh
HOLDS_CHAIN=input
# shellcheck disable=SC2329  # called by ../tools/vm-firewall.sh
holds() {
  grep -q 'ip saddr @ssh_from tcp dport 22 accept' <<<"$1" && return 0
  echo "The applied ruleset lacks SSH's accept: refusing to keep it." >&2
  return 1
}

# shellcheck source=../tools/vm-firewall.sh
source "${STACK_TOOLS}/vm-firewall.sh"
