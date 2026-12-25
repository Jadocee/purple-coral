#!/usr/bin/env bash
# The images a directory builds from its own Dockerfiles: pulled from the
# estate's registry when CI has published them for exactly these inputs, and
# built here when it has not, as before. Podman builds and holds them as the
# host runs its stacks: root's on a rootful host, the service account's on a
# rootless one (tools/podman.sh), and the runner's own in CI.
#
#   tools/images.sh <dir>           pull each enabled one, or build it (root)
#   tools/images.sh <dir> --list    name each one, with the reference its inputs give
#   tools/images.sh <dir> --push    CI on main: build and publish each one not yet
#                                   published
#   tools/images.sh <dir> --build   CI on a release candidate: build the ones
#                                   --push would, and publish none
#
# An image's reference is IMAGE_REGISTRY/<name>:<tag>-<inputs>, where <inputs>
# is a hash of its Dockerfile's directory, file by file, its build arguments as
# the stacks resolve them from .env (tools/quadlet.py, as Compose did), and the
# platform it runs on. The same inputs give the same reference wherever it is
# worked out, so a host pulls only what CI built from the files the host has.
# Anything else is built here. A reference is written once, by CI on main, and
# never replaced. A release candidate, a pull request from dev into main,
# builds what it would publish, so a release that breaks a patch fails there.
#
# .env may set IMAGE_REGISTRY (ghcr.io/jadocee/purple-coral unless it does,
# where CI publishes, ghcr.io/ and the repository's name in lower case), and
# GHCR_USER and GHCR_TOKEN, a token that reads packages and nothing else. With
# no token, or one the registry refuses, each image is pulled as anyone may
# pull it, which GHCR allows while the packages are public (docs/registry.md),
# and built here where the registry refuses it. A login left from an earlier
# run goes first, so a revoked token never stands in the way. The token goes
# to podman login on stdin, never in an argument.
set -euo pipefail

usage() { echo "usage: tools/images.sh <dir> [--list|--push|--build]" >&2; exit 2; }
TOOLS="$(cd "$(dirname "$0")" && pwd)"
dir="$(cd "${1:?usage: tools/images.sh <dir> [--list|--push|--build]}" && pwd)"
mode="${2:-pull}"
case "${mode}" in pull|--list|--push|--build) ;; *) usage ;; esac
cd "${dir}"

# The host's Podman, as its lib.sh says it runs the stacks. CI's is the
# runner's own, as the job's user.
# shellcheck disable=SC2034  # read by the lib.sh sourced next
ROOT="${dir}"
# shellcheck source=/dev/null
source "${dir}/scripts/lib.sh"
[[ "${GITHUB_ACTIONS:-}" == true ]] && STACK_ROOTLESS=0
if [[ "${mode}" == pull && $EUID -ne 0 ]]; then
  echo "Run as root: the images are root's, or the service account's, and only root reaches both." >&2
  exit 1
fi

# The value .env gives a key, the last line's, as the stacks read it. None
# without a .env, where every image is built.
env_value() { [[ -f .env ]] || return 0; sed -n "s/^$1=//p" .env | tail -n1; }

registry="${IMAGE_REGISTRY:-$(env_value IMAGE_REGISTRY)}"
# A .env made before the repository was renamed names its old registry, where
# CI has published nothing since, so every image would be built here.
if [[ "${registry}" == ghcr.io/jadocee/estate ]]; then
  echo "note: IMAGE_REGISTRY names the repository's old name, so ghcr.io/jadocee/purple-coral is read. Empty it in .env" >&2
  registry=""
fi
registry="${registry:-ghcr.io/jadocee/purple-coral}"
case "$(basename "${dir}")" in
  gateway|standby) platform=linux/arm64 ;;
  *) platform=linux/amd64 ;;
esac

# Every service the stacks would build: with --push or --build all of them,
# every profile on. Otherwise those COMPOSE_PROFILES enables. One line for
# each reference: the services that run it, such as personal/'s household job
# and its bills' calendar, which share one image, then the local image, the
# reference, the context, the Dockerfile and the build arguments as
# KEY=VALUE. So a reference is built once in a run, however many run it.
profiles=()
[[ "${mode}" == --push || "${mode}" == --build ]] && profiles=(--profile '*')
plan="$(python3 -I "${TOOLS}/quadlet.py" config "${dir}" "${profiles[@]}" --format json |
  REGISTRY="${registry}" PLATFORM="${platform}" python3 -I -c "$(cat <<'PY'
import hashlib, json, os, sys

model = json.load(sys.stdin)
registry, platform = os.environ["REGISTRY"], os.environ["PLATFORM"]
rows = {}
for name, svc in sorted((model.get("services") or {}).items()):
    build = svc.get("build")
    if not build or not svc.get("image"):
        continue
    context = build["context"]
    dockerfile = os.path.join(context, build.get("dockerfile") or "Dockerfile")
    args = {k: "" if v is None else str(v) for k, v in (build.get("args") or {}).items()}
    h = hashlib.sha256()
    h.update(("image %s\nplatform %s\n" % (svc["image"], platform)).encode())
    for k in sorted(args):
        h.update(("arg %s=%s\n" % (k, args[k])).encode())
    files = []
    for root, dirs, names in os.walk(context):
        dirs.sort()
        files += [os.path.join(root, n) for n in names]
    for path in sorted(files, key=lambda p: os.path.relpath(p, context)):
        with open(path, "rb") as fh:
            h.update(("file %s %s\n" % (os.path.relpath(path, context), hashlib.sha256(fh.read()).hexdigest())).encode())
    local = svc["image"]
    repo, _, tag = local.rpartition(":")
    ref = "%s/%s:%s-%s" % (registry, repo, tag, h.hexdigest()[:12])
    rows.setdefault(ref, [[], local, ref, context, dockerfile] + ["%s=%s" % (k, args[k]) for k in sorted(args)])[0].append(name)
for names, *rest in rows.values():
    print("\t".join([" and ".join(names)] + rest))
PY
)")"

if [[ -z "${plan}" ]]; then
  echo "$(basename "${dir}"): builds no image here"
  exit 0
fi

if [[ "${mode}" == --list ]]; then
  cut -f1-3 <<<"${plan}"
  exit 0
fi

# One image built from its context, under the name given, for the platform
# given, each argument as the stacks give it, a doubled $ one $. A rootless
# account cannot read an operator's checkout, so its context is a copy of its
# own, made and removed here.
stage=""
trap '[[ -z "${stage}" ]] || rm -rf -- "${stage}"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
build_image() {
  local tag="$1" context="$2" dockerfile="$3" args="$4" rc=0 build_args=() kv pairs
  why=""
  if [[ -n "${args}" ]]; then
    IFS=$'\t' read -r -a pairs <<<"${args}"
    for kv in "${pairs[@]}"; do build_args+=(--build-arg "${kv//\$\$/\$}"); done
  fi
  if [[ "${STACK_ROOTLESS:-0}" == 1 ]]; then
    stage="$(mktemp -d)" || return 1
    # Called as a condition, so nothing here ends it by itself.
    cp -R "${context}/." "${stage}/" || { rm -rf -- "${stage}"; stage=""; return 1; }
    # By name: chown finds the login group a trailing colon asks for only
    # through a name, and refuses a bare UID's, "invalid spec" (observed).
    { chown -R "$(stack_account):" "${stage}" && chmod 0755 "${stage}"; } || { rm -rf -- "${stage}"; stage=""; return 1; }
    dockerfile="${stage}/${dockerfile#"${context}/"}"
    context="${stage}"
  fi
  # A base image's registry can take the request and then say nothing for good.
  why="$(PM_LIMIT="${STACK_PULL_LIMIT}" pm build --quiet --platform "${platform}" --tag "${tag}" --file "${dockerfile}" "${build_args[@]}" "${context}" 2>&1 >/dev/null)" || rc=$?
  (( rc != 124 )) || why+="nothing came of it in $(( STACK_PULL_LIMIT / 60 )) minutes"
  [[ -z "${why}" ]] || printf '%s\n' "${why}" >&2
  [[ -z "${stage}" ]] || rm -rf "${stage:?}"
  stage=""
  return "${rc}"
}

if [[ "${mode}" == --push || "${mode}" == --build ]]; then
  # The domain an image is built for is in its build arguments. One built for
  # the fixtures' would never be pulled by a host, so it is not published.
  status=0
  while IFS=$'\t' read -r name local ref context dockerfile args; do
    if [[ "${args}" == *fixture.test* ]]; then
      echo "skip ${name}: its build arguments name the fixtures' domain, so each host builds it with its own"
      continue
    fi
    if skopeo inspect --raw "docker://${ref}" >/dev/null 2>&1; then
      echo "published already: ${ref}"
      continue
    fi
    echo "building ${name} for ${platform} as ${ref}$([[ "${mode}" == --build ]] && echo ', publishing nothing')"
    if ! build_image "${ref}" "${context}" "${dockerfile}" "${args}"; then
      status=1
      continue
    fi
    [[ "${mode}" == --build ]] || pm push --quiet "${ref}" || status=1
  done <<<"${plan}"
  exit "${status}"
fi

user="$(env_value GHCR_USER)"
token="$(env_value GHCR_TOKEN)"
logged_in=0
if [[ -n "${user}" && -n "${token}" ]] &&
  PM_LIMIT=120 pm login "${registry%%/*}" -u "${user}" --password-stdin <<<"${token}" >/dev/null 2>&1; then
  logged_in=1
else
  [[ -z "${user}" || -z "${token}" ]] ||
    echo "note: could not log in to ${registry%%/*} as ${user}, so each image is pulled without a token" >&2
  # Without a login to forget, Podman asks the registry (observed, 5.4.2).
  PM_LIMIT=120 pm logout "${registry%%/*}" >/dev/null 2>&1 || true
fi

# A build is tried again after 10 seconds, then after 30. Some take up to 41
# files from npm and GitHub, one by one, and Podman asks again after a lost
# connection, never after a 429 or a 503 (observed, buildah 1.39.4).
build_again() {
  local wait
  for wait in 10 30; do
    build_image "$@" && return 0
    # A base image's registry that refuses for its limit, which lifts in
    # hours, or does not answer.
    ! stack_unanswered "${why}" || return 1
    echo "The build failed, as above. It is tried again in ${wait} seconds." >&2
    sleep "${wait}"
  done
  build_image "$@"
}

# The pull of one image made here. After a refusal for its limit, or none at
# all, the registry is asked for no other.
unanswered=""
pull_made() {
  why="${unanswered}"
  [[ -z "${why}" ]] || return 1
  why="$(PM_LIMIT="${STACK_PULL_LIMIT}" pm pull -q "$1" 2>&1 >/dev/null)" && return 0
  (( $? != 124 )) || why="nothing came of it in $(( STACK_PULL_LIMIT / 60 )) minutes"
  ! stack_unanswered "${why}" || unanswered="${why}"
  return 1
}

# Podman's words for the refusal: manifest unknown where the package has no
# such tag, and a 401 or 403 for its token where the package is one this
# login, or no login, may not read (observed). An image that cannot be built
# keeps none of the others from being made.
status=0
while IFS=$'\t' read -r name local ref context dockerfile args; do
  if pm image exists "${ref}"; then
    pm tag "${ref}" "${local}"
    echo "${name}: ${local} is ${ref}, already here"
  elif pull_made "${ref}"; then
    pm tag "${ref}" "${local}"
    echo "${name}: ${local} pulled as ${ref}"
  else
    case "${why}" in
      *"manifest unknown"*) why="the registry has none for these inputs" ;;
      *" 401 "* | *" 403 "* | *denied* | *unauthorized*)
        if (( logged_in )); then why="the registry refused ${user}'s token for it"
        else why="the registry refused it without a token, as it does a private package and one never published"; fi ;;
      *) why="the registry did not answer (${why##*: })" ;;
    esac
    echo "${name}: building ${local} here, ${why}. That takes some minutes, and nothing is said until it ends"
    if build_again "${local}" "${context}" "${dockerfile}" "${args}"; then
      pm tag "localhost/${local}" "${ref}"
    else
      echo "${name}: ${local} could not be built. make build tries it again" >&2
      status=1
    fi
  fi
done <<<"${plan}"
exit "${status}"
