#!/usr/bin/env bash
# This VM's firewall: table inet personal, and table inet personal_netns
# inside the stack's account's network namespace, where the bridges are.
# Rendered from .env, checked, applied, and put back unless 'keep' is typed
# from a session that still works (../tools/vm-firewall.sh).
#
#   --check   render and check only. Exit 0 when both match what is loaded
#             and what the next boot and the next container start load
#
# Only these two tables are ever touched. Any other sits beside them and is
# never flushed, snapshotted or restored from here, netavark's inside the
# namespace among them: a restore of a whole ruleset would bring back such
# rules as they were before the containers started since.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

# shellcheck disable=SC2034  # read by ../tools/vm-firewall.sh
HOLDS_CHAIN=input
# shellcheck disable=SC2329  # called by ../tools/vm-firewall.sh
holds() {
  grep -q 'ip saddr @pi ip daddr .* tcp dport .* accept' <<<"$1" && return 0
  echo "The applied ruleset lacks the Pi's accept: refusing to keep it." >&2
  return 1
}
# shellcheck disable=SC2034  # read by ../tools/vm-firewall.sh
REACH=(personal-actual budget)

# shellcheck source=../tools/vm-firewall.sh
source "${STACK_TOOLS}/vm-firewall.sh"
