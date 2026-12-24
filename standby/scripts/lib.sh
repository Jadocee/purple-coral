# shellcheck shell=bash
# Shared helpers for the host-side scripts. Sourced, never executed.

# Debian gives /usr/sbin, where nft and logrotate are, to root's PATH alone,
# in a login and in a command ssh runs alike. Steps run as root find them
# through sudo's secure_path, and the operator's checks find them here.
case ":${PATH}:" in *:/usr/sbin:*) ;; *) PATH="${PATH}:/usr/sbin" ;; esac

# .env is a Compose env file, not a shell script. Sourcing it would execute
# anything it contains and would expand any doubled '$$' into a process ID, so
# every script parses it literally through here.
load_env() {
  local file="${1:?load_env needs a path}" line key value
  [[ -f "${file}" ]] || { echo "Missing ${file}: copy .env.example" >&2; exit 1; }
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^[[:space:]]*(#|$) ]] && continue
    key="${line%%=*}"
    value="${line#*=}"
    [[ "${key}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    export "${key}=${value}"
  done < "${file}"
}

# A key .env leaves out, as a .env made before the key existed does, takes
# .env.example's value. A line left empty is a choice too, and keeps it.
#   env_default ROOT KEY
env_default() {
  local key="${2:?env_default needs ROOT and KEY}"
  [[ -v "${key}" ]] && return 0
  export "${key}=$(sed -n "s/^${key}=//p" "${1:?}/.env.example" 2>/dev/null | tail -n 1)"
}

# Sets KEY to VALUE in an env file, in place of its line or after the last,
# through a file of its own beside it, at the file's mode and owner from the
# start, renamed over it, so an interrupted run leaves it as it was. The value
# arrives through the environment, never an argument, where every local user
# could read it from /proc while python ran.
#   env_put FILE KEY VALUE
env_put() {
  PUT_VALUE="$3" python3 -I - "$1" "$2" <<'PUT'
import os, re, sys
path, key = os.path.realpath(sys.argv[1]), sys.argv[2]
value = os.environ["PUT_VALUE"]
if "\n" in value or "\r" in value:
    sys.exit("%s's value holds a line break, which .env cannot hold" % key)
st = os.stat(path)
with open(path, encoding="utf-8") as fh:
    text = fh.read()
line = key + "=" + value
text, n = re.subn(r"(?m)^" + re.escape(key) + r"=.*$", lambda m: line, text)
if not n:
    text = text + ("" if text.endswith("\n") or not text else "\n") + line + "\n"
part = "%s.%d.tmp" % (path, os.getpid())
fd = os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL, st.st_mode & 0o7777)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(text)
        fh.flush()
        os.fsync(fh.fileno())
    if os.geteuid() == 0:
        os.chown(part, st.st_uid, st.st_gid)
    os.replace(part, path)
except BaseException:
    os.unlink(part)
    raise
PUT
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

require_root() {
  [[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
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
# shellcheck source=../../tools/podman.sh
source "${ROOT}/../tools/podman.sh" 2>/dev/null || {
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
