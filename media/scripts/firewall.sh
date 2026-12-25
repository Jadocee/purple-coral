#!/usr/bin/env bash
# This VM's firewall: table inet media, rendered from .env, checked, applied,
# and put back unless 'keep' is typed from a session that still works
# (../tools/vm-firewall.sh).
#
#   --check   render and check only. Exit 0 when it matches what is loaded
#             and what the next boot loads
#
# Only table inet media is ever touched. netavark's table, inet netavark,
# sits beside it and is never flushed, snapshotted or restored from here: a
# restore of the whole ruleset would bring back netavark's rules as they were
# before the containers Podman has since started.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

# shellcheck disable=SC2034  # read by ../tools/vm-firewall.sh
HOLDS_CHAIN=forward
# The Pi's accept, and below it the drop of every other connection to a
# published port, unconditional: nothing but its counter, as nft lists it,
# between the match and the drop. Above the accept it would drop the Pi's
# connections too. Narrowed to one interface, it would let every other
# bridge's containers into the apps round the gateway's forward
# authentication.
# shellcheck disable=SC2329  # called by ../tools/vm-firewall.sh
holds() {
  local below_pi
  grep -q 'ct status dnat ip saddr @pi accept' <<<"$1" || {
    echo "The applied ruleset lacks the Pi's accept: refusing to keep it." >&2
    return 1
  }
  below_pi="$(sed -n '/ct status dnat ip saddr @pi accept/,$p' <<<"$1")"
  grep -qE '^[[:space:]]*ct status dnat counter packets [0-9]+ bytes [0-9]+ drop( comment .*)?$' <<<"${below_pi}" || {
    echo "The applied ruleset lacks the drop of a container's connection to a published port, below the Pi's accept: refusing to keep it." >&2
    return 1
  }
}
# shellcheck disable=SC2034  # read by ../tools/vm-firewall.sh
REACH=(media-jellyfin media)

# shellcheck source=../tools/vm-firewall.sh
source "${STACK_TOOLS}/vm-firewall.sh"
