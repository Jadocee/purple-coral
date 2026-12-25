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
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/progress.sh
source "${ROOT}/../tools/progress.sh" ||
  { echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2; exit 1; }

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

mode=all from="" only="" dry=false
while (( $# )); do
  case "$1" in
    --list) for s in "${STEPS[@]}"; do printf '  %-10s %s\n' "${s}" "${WHAT[${s}]}"; done; exit 0 ;;
    --from) from="${2:?--from needs a step}"; shift ;;
    --only) only="${2:?--only needs a step}"; shift ;;
    --dry-run) dry=true ;;
    --reload) mode=reload ;;
    *) echo "unknown option: $1 (see --list)" >&2; exit 2 ;;
  esac
  shift
done

if [[ $EUID -eq 0 ]]; then
  echo "Run this as the operator, not with sudo: .env must stay yours, and the" >&2
  echo "steps that need root ask for it themselves." >&2
  exit 1
fi

as_root() { sudo "$@"; }

# --- steps ------------------------------------------------------------------
# First: every later step runs something this installs. A changed pin moves
# at the next make reload (../tools/host-packages.txt).
step_packages() {
  local tool
  tool="$(cd "${ROOT}/.." && pwd)/tools/host-packages.sh"
  if [[ ! -x "${tool}" ]]; then
    echo "tools/ is not checked out beside this directory: git -C ${ROOT}/.. sparse-checkout add tools" >&2
    return 1
  fi
  as_root "${tool}" "${ROOT}"
}

step_preflight() {
  local missing=()
  for tool in podman newuidmap nft python3 curl sudo ip runuser loginctl; do
    command -v "${tool}" >/dev/null || missing+=("${tool}")
  done
  if (( ${#missing[@]} )); then
    echo "Missing: ${missing[*]}. The packages step installs them: ./scripts/setup.sh --only packages" >&2
    return 1
  fi
  if [[ ! -f .env ]]; then
    cp .env.example .env
    chmod 600 .env
    echo "Created .env from .env.example. Fill it in, then run this again." >&2
    return 1
  fi
  chmod 600 .env
  load_env .env
  # A file that agrees with itself can still describe another network.
  # Matched in the shell, not by ip into grep -q: under pipefail, grep leaving
  # at its first match can cost ip a SIGPIPE, which would refuse a sound host.
  if [[ "$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null)" != *" ${VM_RENOVATE_HOST}/"* ]]; then
    echo "${LAN_IF} does not hold ${VM_RENOVATE_HOST} on this host:" >&2
    ip -4 -br addr >&2
    echo "The firewall filters LAN_IF, and Proxmox's admits only VM_RENOVATE_HOST, so both must be this VM's." >&2
    return 1
  fi
  echo "Preflight passed: $(podman --version), ${LAN_IF} holds ${VM_RENOVATE_HOST}."
}

step_validate() { ./scripts/validate.sh --install; }
step_host() { as_root ./scripts/host-prep.sh; }
step_firewall() {
  if [[ "${mode}" == reload ]] && as_root ./scripts/firewall.sh --check; then
    return 0
  fi
  as_root ./scripts/firewall.sh
}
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
if [[ "${mode}" == reload ]]; then
  run=("${RELOAD_STEPS[@]}")
else
  run=("${STEPS[@]}")
fi
# Each name is looked for in a here-string, not piped from printf: grep -q
# leaving at its first match can cost printf a SIGPIPE, and under pipefail a
# step that exists would then read as unknown, now and then.
steps="$(printf '%s\n' "${run[@]}")"
if [[ -n "${only}" ]]; then
  grep -qxF -- "${only}" <<<"${steps}" || { echo "No step '${only}' (see --list)." >&2; exit 2; }
  run=("${only}")
elif [[ -n "${from}" ]]; then
  grep -qxF -- "${from}" <<<"${steps}" || { echo "No step '${from}' (see --list)." >&2; exit 2; }
  while [[ "${run[0]}" != "${from}" ]]; do run=("${run[@]:1}"); done
fi

# With FROM_PI=1 the Pi's make proxmox-vm runs this. It is what to run again
# after a failure, and it runs the smoke test next itself.
step_failed() {
  local again="./scripts/setup.sh --from ${s}"
  [[ "${mode}" != reload ]] || again+=" --reload"
  [[ "${FROM_PI:-}" != 1 ]] || again="make proxmox-vm VM=renovate, on the Pi"
  progress_fail "stopped at ${s}"
  echo "Step '${s}' failed. Fix it, then: ${again}" >&2
}
progress_start "${#run[@]}"
for s in "${run[@]}"; do
  progress_step "${s}" "${WHAT[${s}]}"
  ${dry} && continue
  # Called bare: as a condition, set -e would be off for the whole step, and
  # a command failing part-way through it would pass unnoticed.
  trap step_failed EXIT
  "step_${s}"
  trap - EXIT
done
progress_end "done"
[[ -n "${only}" || "${FROM_PI:-}" == 1 ]] || ${dry} || echo "Next: sudo make smoke proves the result, and its daily timer runs it from now on."
