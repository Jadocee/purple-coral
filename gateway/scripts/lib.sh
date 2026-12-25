# shellcheck shell=bash
# Shared helpers for the host-side scripts. Sourced, never executed.

# A key .env leaves out, as a .env made before the key existed does, takes
# .env.example's value. A line left empty is a choice too, and keeps it.
#   env_default ROOT KEY
env_default() {
  local key="${2:?env_default needs ROOT and KEY}"
  [[ -v "${key}" ]] && return 0
  export "${key}=$(sed -n "s/^${key}=//p" "${1:?}/.env.example" 2>/dev/null | tail -n 1)"
}

# Every substitution goes through scripts/render.sh, so the host-side scripts
# and the config-render container cannot drift apart on what a variable means.
render_trees() {
  local root="${1:?}" out="${2:?}"
  shift 2
  RENDER_SRC="${root}/config/templates" RENDER_OUT="${out}" RENDER_TREES="$*" \
    sh "${root}/scripts/render.sh"
}

# The blueprints and the monitors are YAML, read by python3 through PyYAML,
# which Raspberry Pi OS does not install with python3. Asked first, so a step
# does not fail on it after minutes of waiting for what it would read.
require_pyyaml() {
  python3 -c 'import yaml' 2>/dev/null && return 0
  echo "PyYAML is missing, and ${1:?} reads YAML with it: sudo apt install python3-yaml" >&2
  return 1
}

# The stacks run under root's Podman, each service a unit Quadlet makes from
# the one tools/quadlet.py renders, its environment kept apart
# (../tools/podman.sh). This file is the gateway's and the standby's alike,
# so the project is the one compose.yaml names.
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_PROJECT="$(sed -n 's/^name: *//p' "${ROOT}/compose.yaml" 2>/dev/null)" STACK_ROOTLESS=0
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_ENV_DIR="/etc/selfhost-${STACK_PROJECT:?compose.yaml names no project}/env"
# A file a service binds from config/static is read as it starts. The
# gateway's stack step follows each by its content (setup.sh, STATIC_READS).
# The standby has no such step, so an up restarts its Unbound once
# gateway.conf or unbound.conf is newer than its start.
# shellcheck disable=SC2034  # read by ../tools/podman.sh
case "${STACK_PROJECT}" in
  standby) STACK_STATIC=1 ;;
  *) STACK_STATIC=0 ;;
esac
# shellcheck source=../../tools/host-lib.sh
source "${ROOT}/../tools/host-lib.sh" 2>/dev/null || {
  echo "tools/ is not checked out beside this directory, and the stacks run through it:" >&2
  echo "  git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}

# The image of a throwaway container that copies, empties or measures a
# volume, which no stack names. check-tags.sh reads this line, and Renovate
# moves it with the scripts' other helper images (renovate.json5).
# shellcheck disable=SC2034  # read by the scripts that source this file
HELPER_IMAGE=docker.io/library/alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e

# Resolves a volume to its path on the host. Used by the log and restore
# tooling, which has to work on files the containers are not running for.
volume_path() {
  pm volume inspect --format '{{ .Mountpoint }}' "${1:?}"
}
