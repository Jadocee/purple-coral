#!/usr/bin/env bash
# Runs each directory's scripts/validate.sh against tests/fixtures/<dir>.env,
# on a scratch copy of the tree, so a real .env is never read or touched.
#
#   tests/validate.sh                    all six, and the gateway again with
#                                        failover on, and again with no
#                                        Proxmox host
#   tests/validate.sh gateway media      these
#   tests/validate.sh --strict gateway   and fail a check skipped for want of a
#                                        tool or a sibling, as CI runs it
#   tests/validate.sh --pull gateway     first pull the images the gateway's
#                                        validate.sh compares its copies with,
#                                        and Vector's, which it runs
#   tests/validate.sh --env FILE media   FILE's KEY=value lines set over each
#                                        run's own .env, again if given again
#   tests/validate.sh --patch FILE apps  FILE, a diff from the tree's root,
#                                        applied to the copy, again if given
#                                        again
#   tests/validate.sh --since dev        the runs the tree's changes since
#                                        dev reach, committed or not, and
#                                        none if they reach none
#   tests/validate.sh --list --since dev name the runs chosen, a line each,
#                                        and run none
#
# --env and --patch plant a fault without touching the tree, so a check can be
# shown to fail on what it guards against while the tree is being changed.
#
# The copy holds what git tracks and any new file it does not ignore, so a
# change is validated before it is committed. Every fixture is installed,
# whichever directories run, since the gateway compares itself with its
# siblings. The gateway's own run, failover off, goes without standby/ beside
# it: a Pi without a standby must need none, and whatever still reads it
# shows. gateway-failover is the gateway with
# tests/fixtures/gateway-failover.env set over its fixture and a certificate
# for the standby made for the run, as the standby's adguard-setup.sh makes
# one, and compares itself with standby/. gateway-pi is the gateway's own run
# with PROXMOX_HOST, every VM_*_HOST and both DMZ hosts emptied, a Pi
# installed before its Proxmox host: it must need none of the host's guests,
# though media/, apps/ and personal/ sit beside it in a full clone.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIRS=(gateway standby media apps personal renovate)
ALL=(standby media apps personal renovate gateway gateway-failover gateway-pi)

strict=0
pull=0
list=0
since=""
runs=()
envs=()
patches=()
usage() {
  echo "usage: $0 [--strict] [--pull] [--list] [--env FILE]... [--patch FILE]... [--since REV | gateway|gateway-failover|gateway-pi|standby|media|apps|personal|renovate ...]" >&2
  exit 2
}
while (($#)); do
  case "$1" in
    --strict) strict=1 ;;
    --pull) pull=1 ;;
    --list) list=1 ;;
    --since)
      [[ -n "${2:-}" ]] || { echo "--since needs a revision." >&2; usage; }
      since="$2"
      shift ;;
    --env | --patch)
      [[ -f "${2:-}" ]] || { echo "$1 needs a file." >&2; usage; }
      if [[ "$1" == --env ]]; then envs+=("$(realpath "$2")"); else patches+=("$(realpath "$2")"); fi
      shift ;;
    gateway|gateway-failover|gateway-pi|standby|media|apps|personal|renovate) runs+=("$1") ;;
    *) usage ;;
  esac
  shift
done

# The runs a change reaches, from the paths it touches. A host's directory
# reaches its own run and the gateway's three, since the gateway compares
# itself with each sibling, but standby/ reaches gateway-failover alone of
# them, as the other two run with it set aside. What every run reads, the
# tools, the fixtures, this harness and CI's workflow, reaches them all, and
# Renovate's schedule and its workflow reach Renovate's run. A page outside
# the hosts' directories reaches none, since tools/estate.py check reads it.
reached_since() {
  local path
  { git -C "${ROOT}" diff -z --name-only --no-renames "$1" -- &&
      git -C "${ROOT}" ls-files -z --others --exclude-standard; } |
    while IFS= read -r -d '' path; do
      case "${path}" in
        tools/* | tests/validate.sh | tests/fixtures/* | .github/workflows/ci.yml) printf '%s\n' "${ALL[@]}" ;;
        standby/*) printf '%s\n' standby gateway-failover ;;
        gateway/*) printf '%s\n' gateway gateway-failover gateway-pi ;;
        media/* | apps/* | personal/* | renovate/*) printf '%s\n' "${path%%/*}" gateway gateway-failover gateway-pi ;;
        renovate.json5 | .github/workflows/renovate.yml) echo renovate ;;
      esac
    done
}

if [[ -n "${since}" ]]; then
  [[ ${#runs[@]} -eq 0 ]] || { echo "--since chooses the runs itself, so name none beside it." >&2; usage; }
  reached="$(reached_since "${since}")" || { echo "git cannot compare the tree with ${since}." >&2; exit 2; }
  for run in "${ALL[@]}"; do
    if grep -qxF "${run}" <<<"${reached}"; then
      runs+=("${run}")
    fi
  done
  if [[ ${#runs[@]} -eq 0 ]]; then
    [[ ${list} -eq 1 ]] || echo "Nothing changed since ${since} reaches a run of validate.sh."
    exit 0
  fi
fi
[[ ${#runs[@]} -gt 0 ]] || runs=("${ALL[@]}")
if [[ ${list} -eq 1 ]]; then
  printf '%s\n' "${runs[@]}"
  exit 0
fi

# A check that did not run is not a pass. On a host these are notes, since a
# workstation may lack the tool. Where every tool is installed and every
# sibling is present, as in CI, each one is a check silently skipped.
SKIPPED='is not installed|older than the [0-9.]* the hosts hold|absent[:.,] |not pulled into this user.s storage, or Podman is not here|nft -c needs root|needs root and passwordless sudo is unavailable|neither PyYAML nor yq|nft did not list it from a scratch namespace|nft could not load it in a scratch namespace|parity NOT checked'
# CI also installs keepalived's health script where keepalived -t looks for it.
[[ "${GITHUB_ACTIONS:-}" == true ]] && SKIPPED+='|keepalived.conf NOT checked'

work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT
(cd "${ROOT}" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf -) |
  tar -xf - -C "${work}"
for d in "${DIRS[@]}"; do
  install -m 600 "${ROOT}/tests/fixtures/${d}.env" "${work}/${d}/.env"
done
for patch in "${patches[@]}"; do
  (cd "${work}" && git apply --whitespace=nowarn "${patch}") ||
    { echo "${patch} does not apply to the tree as it is." >&2; exit 2; }
  echo "== planted: ${patch}"
done

# Each KEY= line of a file set over an .env's, in place of the line it had.
overlay_env() {
  local line key
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^([A-Za-z_][A-Za-z0-9_]*)= ]] || continue
    key="${BASH_REMATCH[1]}"
    sed -i "/^${key}=/d" "$1"
    printf '%s\n' "${line}" >>"$1"
  done <"$2"
}

failover_env() {
  local cert="${work}/standby-adguard.crt"
  openssl req -x509 -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 -days 400 \
    -subj "/CN=standby AdGuard 192.168.0.3" -keyout "${work}/standby-adguard.key" -out "${cert}" \
    -addext "subjectAltName=IP:192.168.0.3" -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=serverAuth" 2>/dev/null
  chmod 644 "${cert}"
  install -m 600 "${ROOT}/tests/fixtures/gateway.env" "${work}/gateway/.env"
  overlay_env "${work}/gateway/.env" "${ROOT}/tests/fixtures/gateway-failover.env"
  sed -i '/^STANDBY_ADGUARD_CERT=/d' "${work}/gateway/.env"
  printf 'STANDBY_ADGUARD_CERT=%s\n' "${cert}" >>"${work}/gateway/.env"
}

# The gateway checks its socket proxy's template against the image's own copy,
# CrowdSec's start.sh against the image's entrypoint and the off-box log's
# redaction in Vector itself, where each image is at hand, and notes it
# otherwise, a note --strict fails. tests/sandbox.sh check pulls the same three.
if [[ ${pull} -eq 1 ]] && grep -q '^gateway' < <(printf '%s\n' "${runs[@]}"); then
  python3 -I "${work}/tools/quadlet.py" config "${work}/gateway" --profile '*' --images |
    grep -E '/(docker-socket-proxy|crowdsec|vector):' | sort -u | while IFS= read -r image; do
      podman pull -q "${image}" >/dev/null
    done
fi

status=0
for run in "${runs[@]}"; do
  d="${run%-failover}"
  d="${d%-pi}"
  if [[ "${run}" == gateway-failover ]]; then
    failover_env
  elif [[ "${run}" == gateway || "${run}" == gateway-pi ]]; then
    install -m 600 "${ROOT}/tests/fixtures/gateway.env" "${work}/gateway/.env"
    if [[ "${run}" == gateway-pi ]]; then
      sed -i -E 's/^(PROXMOX_HOST|VM_[A-Z0-9_]+_HOST|DMZ_(WEB|API)_HOST)=.*/\1=/' "${work}/gateway/.env"
    fi
    if [[ -d "${work}/standby" ]]; then
      mv "${work}/standby" "${work}/.standby-aside"
    fi
  fi
  for f in "${envs[@]}"; do overlay_env "${work}/${d}/.env" "${f}"; done
  echo "== ${run}"
  ((${#envs[@]})) && echo "== planted: ${envs[*]} over ${d}/.env"
  out="${work}/${run}.out"
  rc=0
  (cd "${work}/${d}" && env -u MEDIA_REPO -u APPS_REPO -u PERSONAL_REPO -u STANDBY_REPO -u RENOVATE_REPO \
    ./scripts/validate.sh) >"${out}" 2>&1 || rc=$?
  if [[ -d "${work}/.standby-aside" ]]; then
    mv "${work}/.standby-aside" "${work}/standby"
  fi
  cat "${out}"
  if [[ ${rc} -ne 0 ]]; then
    echo "== ${run}: validate.sh exited ${rc}"
    status=1
  elif [[ ${strict} -eq 1 ]] && grep -E "^note" "${out}" | grep -E "${SKIPPED}"; then
    echo "== ${run}: the notes above are checks that did not run"
    status=1
  else
    echo "== ${run}: passed, $(grep -c '^OK' "${out}") OK, $(grep -ci '^note' "${out}") notes"
  fi
done
exit "${status}"
