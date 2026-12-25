#!/usr/bin/env bash
# The install order, and the only place it exists. Run as the operator, not
# as root: the steps that need root escalate one by one, so .env stays the
# operator's, and Renovate's Podman is the account renovate's, never root's.
# The apps VM's driver, with this VM's steps.
#
#   ./scripts/setup.sh                 every step, in order
#   ./scripts/setup.sh --list          the steps
#   ./scripts/setup.sh --from STEP     resume after fixing something
#   ./scripts/setup.sh --only STEP     run one step
#   ./scripts/setup.sh --dry-run       print what would run
#   ./scripts/setup.sh --reload        apply a changed .env or checkout
#
# Exits 0 with every step done, 1 where a step stopped the run, 2 for an
# option or a step it does not know, and 3 where it went on past the pull
# step, which its last lines name with what tries it again
# (../tools/setup-vm.sh).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/setup-vm.sh
source "${STACK_TOOLS}/setup-vm.sh"

# No stack starts here: Renovate is a job, which the schedule step's timer
# runs. Nothing is generated either: the one secret is a GitHub token, which
# only its owner can make (docs/02-install.md, section 2).
STEPS=(packages preflight validate host firewall pull schedule)
declare -A WHAT=(
  [packages]="Podman and Debian's other packages at their floors (root)"
  [preflight]="the tools, and that .env describes this host"
  [validate]="scripts/validate.sh --install: .env and what it makes, printing only what fails"
  [host]="the account renovate, its Podman, and the OS baseline (root)"
  [firewall]="table inet renovate, with a 120-second revert unless kept (root)"
  [pull]="pull Renovate's and Trivy's images, pinned in compose.yaml, as the account renovate"
  [schedule]="the weekly run and scan, the resources check and the smoke test's timers (root)"
)
RELOAD_STEPS=(packages validate host firewall pull schedule)
# Each timer's run pulls its image again where it is missing.
LATE=(pull)

# --- steps ------------------------------------------------------------------
# First: every later step runs something this installs. A changed pin moves
# at the next make reload (../tools/host-packages.txt).
step_packages() { as_root "${STACK_TOOLS}/host-packages.sh" "${ROOT}"; }

step_preflight() { preflight podman newuidmap nft python3 curl sudo ip runuser loginctl; }

step_validate() { ./scripts/validate.sh --install; }
step_host() { as_root ./scripts/host-prep.sh; }
step_firewall() { unless_in_force ./scripts/firewall.sh; }
# Pulled here, into the account renovate's images, not at the first run, so
# that a registry or a pin that cannot be had shows now rather than on a
# Monday morning (../tools/podman.sh). Every image but the pins then goes:
# a move leaves the old release's layers behind, and the disk is sized for
# the pins and a scan's databases (docs/01-proxmox.md, section 2). One a
# container still uses stays.
step_pull() {
  local ref id keep=" " gone=0
  COMPOSE_PROFILES=job,scan stack_pull || return 1
  while IFS= read -r ref; do
    id="$(pm image inspect --format '{{.Id}}' "${ref}")" || return 1
    keep+="${id#sha256:} "
  done < <(COMPOSE_PROFILES=job,scan python3 "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --images --pulled)
  [[ "${keep}" != " " ]] || { echo "compose.yaml names no image, so none was removed" >&2; return 1; }
  while IFS= read -r id; do
    [[ -z "${id}" || "${keep}" == *" ${id#sha256:} "* ]] && continue
    if pm image rm "${id}" >/dev/null 2>&1; then gone=$((gone + 1)); fi
  done < <(pm image ls --quiet --no-trunc)
  (( gone == 0 )) || echo "Removed ${gone} of the account's images, which no pin here names."
}
step_schedule() { as_root ./scripts/schedule.sh; }

# --- run --------------------------------------------------------------------
setup_run "$@"
