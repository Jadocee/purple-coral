#!/usr/bin/env bash
# One run of Renovate against the repository, from compose.yaml's image. It
# is what renovate-run.service runs, which renovate-run.timer starts weekly
# and `make run` starts by hand, and what the GitHub workflow runs when it is
# started by hand, so every run is the same run.
#
# On this VM the token and the repository come from .env. In the workflow,
# where there is no .env, from the environment the workflow gives it. The
# token reaches Podman in a file only the run's account reads, and never as
# an argument, which every local account could read from /proc while the run
# lasted.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

if [[ -f .env ]]; then
  load_env .env
elif [[ "${GITHUB_ACTIONS:-}" != true ]]; then
  echo "Missing ${ROOT}/.env: copy .env.example, then fill it in (docs/02-install.md)." >&2
  exit 1
fi
if [[ -z "${RENOVATE_TOKEN:-}" ]]; then
  echo "RENOVATE_TOKEN is empty: Renovate cannot run. docs/02-install.md, section 2, says which token it needs." >&2
  exit 1
fi
if [[ ! "${RENOVATE_TOKEN}" =~ ${RENOVATE_TOKEN_FORM} ]]; then
  echo "RENOVATE_TOKEN is not a GitHub token as GitHub writes one (github_pat_... or ghp_...)." >&2
  exit 1
fi
if [[ -z "${RENOVATE_REPOSITORY:-}" ]]; then
  echo "RENOVATE_REPOSITORY is empty: name the repository as owner/name." >&2
  exit 1
fi
follow_rename https://api.github.com
export RENOVATE_TOKEN RENOVATE_REPOSITORY
# In the workflow, the runner's own Podman, as the user the job runs as. On
# the VM, the account renovate's (../tools/podman.sh).
# shellcheck disable=SC2034  # read by tools/podman.sh's runner
[[ "${GITHUB_ACTIONS:-}" == true ]] && STACK_ROOTLESS=0
command -v podman >/dev/null 2>&1 ||
  { echo "podman is missing: setup's packages step installs it." >&2; exit 1; }

# No terminal, so the journal receives the log as Renovate writes it. The
# container goes with the run, and its environment, token included, with it.
# The cache volume stays.
stack_run renovate
