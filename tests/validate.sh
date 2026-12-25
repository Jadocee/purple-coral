#!/usr/bin/env bash
# Runs each directory's scripts/validate.sh against tests/fixtures/<dir>.env,
# on a scratch copy of the tree, so a real .env is never read or touched.
#
#   tests/validate.sh                    all six, the gateway with failover
#                                        on, the gateway with no Proxmox host
#                                        and each host as its install leaves
#                                        it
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
# gateway-features is the gateway with every optional feature on that
# tests/fixtures/gateway-features.env can hold, the sign-ins by Google, Apple
# and GitHub aside, whose keys a public repository's scan would report.
# personal-household is the personal VM with the ledger and all it can do.
#
# The rest are each host as its install reaches the validate step, in the
# checkout that host has, on the .env tests/install-env.sh has the host's own
# programs write, checked as setup.sh checks it. A fixture sets nearly every
# value, so only these show a rule that stops an install over one nothing
# sets. gateway-install is the Pi before it has a Proxmox host, and gateway-vms
# the Pi make proxmox-vm reloads. media-profiles is a media VM with every
# profile on, whose later steps make the keys some of them read.
set -euo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
DIRS=(gateway standby media apps personal renovate)
INSTALLS=(gateway-install gateway-vms standby-install media-install media-profiles apps-install personal-install renovate-install)
ALL=(standby media apps personal personal-household renovate gateway gateway-failover gateway-features gateway-pi "${INSTALLS[@]}")

strict=0
pull=0
list=0
since=""
runs=()
envs=()
patches=()
usage() {
  echo "usage: $0 [--strict] [--pull] [--list] [--env FILE]... [--patch FILE]... [--since REV | RUN...]" >&2
  echo "each RUN one of: ${ALL[*]}" >&2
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
    *)
      grep -qxF -- "$1" < <(printf '%s\n' "${ALL[@]}") || usage
      runs+=("$1") ;;
  esac
  shift
done

# The runs a change reaches, from the paths it touches. A host's directory
# reaches its own run and the gateway's three, since the gateway compares
# itself with each sibling, but standby/ reaches gateway-failover alone of
# them, as the other two run with it set aside. It reaches its host's install
# as well, and the gateway's reaches every install, since each VM's .env
# begins with the Pi's values. What every run reads, the tools, the fixtures,
# this harness and CI's workflow, reaches them all, and Renovate's schedule and
# its workflow reach Renovate's run. A page outside the hosts' directories
# reaches none, since tools/estate.py check reads it.
reached_since() {
  local path
  { git -C "${ROOT}" diff -z --name-only --no-renames "$1" -- &&
      git -C "${ROOT}" ls-files -z --others --exclude-standard; } |
    while IFS= read -r -d '' path; do
      case "${path}" in
        tools/* | tests/lib.sh | tests/validate.sh | tests/fixtures/* | .github/workflows/ci.yml) printf '%s\n' "${ALL[@]}" ;;
        tests/install-env.sh) printf '%s\n' "${INSTALLS[@]}" ;;
        standby/*) printf '%s\n' standby standby-install gateway-failover ;;
        gateway/*) printf '%s\n' gateway gateway-failover gateway-features gateway-pi "${INSTALLS[@]}" ;;
        media/* | apps/* | personal/* | renovate/*)
          [[ "${path}" != media/* ]] || echo media-profiles
          [[ "${path}" != personal/* ]] || echo personal-household
          printf '%s\n' "${path%%/*}" "${path%%/*}-install" gateway gateway-failover gateway-features gateway-pi ;;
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

scratch="$(mktemp -d)"
trap 'rm -rf "${scratch:?}"' EXIT
work="${scratch}/tree"
mkdir "${work}"
(cd "${ROOT}" && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf -) |
  tar -xf - -C "${work}"
for patch in "${patches[@]}"; do
  (cd "${work}" && git apply --whitespace=nowarn "${patch}") ||
    { echo "${patch} does not apply to the tree as it is." >&2; exit 2; }
  echo "== planted: ${patch}"
done
for d in "${DIRS[@]}"; do
  install -m 600 "${work}/tests/fixtures/${d}.env" "${work}/${d}/.env"
done

failover_env() {
  local cert="${work}/standby-adguard.crt"
  openssl req -x509 -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 -days 400 \
    -subj "/CN=standby AdGuard 192.168.0.3" -keyout "${work}/standby-adguard.key" -out "${cert}" \
    -addext "subjectAltName=IP:192.168.0.3" -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=serverAuth" 2>/dev/null
  chmod 644 "${cert}"
  install -m 600 "${work}/tests/fixtures/gateway.env" "${work}/gateway/.env"
  overlay_env "${work}/gateway/.env" "${work}/tests/fixtures/gateway-failover.env"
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

is_install() { [[ " ${INSTALLS[*]} " == *" $1 "* ]]; }
for run in "${runs[@]}"; do
  if is_install "${run}"; then
    "${work}/tests/install-env.sh" "${scratch}/installs" "${work}" >"${scratch}/installs.out" 2>&1 ||
      { cat "${scratch}/installs.out"; echo "== an install stopped before its validate step, as above, so nothing ran"; exit 1; }
    break
  fi
done

status=0
for run in "${runs[@]}"; do
  d="${run%%-*}"
  tree="${work}"
  check=(./scripts/validate.sh)
  skipped="${SKIPPED}"
  if is_install "${run}"; then
    # As setup.sh's validate step runs it, the media VM's before the steps that
    # make Janitorr's keys. A VM's checkout holds no sibling to compare with.
    tree="${scratch}/installs/${run%-install}"
    check=(env FIRSTRUN_AHEAD=1 ./scripts/validate.sh --install)
    skipped="${SKIPPED/'absent[:.,] |'/}"
  elif [[ "${run}" == gateway-failover ]]; then
    failover_env
  elif [[ "${run}" == personal || "${run}" == personal-household ]]; then
    install -m 600 "${work}/tests/fixtures/personal.env" "${work}/personal/.env"
    [[ "${run}" == personal ]] || overlay_env "${work}/personal/.env" "${work}/tests/fixtures/personal-household.env"
  elif [[ "${run}" == gateway || "${run}" == gateway-pi || "${run}" == gateway-features ]]; then
    install -m 600 "${work}/tests/fixtures/gateway.env" "${work}/gateway/.env"
    if [[ "${run}" == gateway-features ]]; then
      overlay_env "${work}/gateway/.env" "${work}/tests/fixtures/gateway-features.env"
    elif [[ "${run}" == gateway-pi ]]; then
      sed -i -E 's/^(PROXMOX_HOST|VM_[A-Z0-9_]+_HOST|DMZ_(WEB|API)_HOST)=.*/\1=/' "${work}/gateway/.env"
    fi
    if [[ -d "${work}/standby" ]]; then
      mv "${work}/standby" "${work}/.standby-aside"
    fi
  fi
  for f in "${envs[@]}"; do overlay_env "${tree}/${d}/.env" "${f}"; done
  echo "== ${run}"
  ((${#envs[@]})) && echo "== planted: ${envs[*]} over ${d}/.env"
  out="${work}/${run}.out"
  rc=0
  (cd "${tree}/${d}" && env -u MEDIA_REPO -u APPS_REPO -u PERSONAL_REPO -u STANDBY_REPO -u RENOVATE_REPO \
    "${check[@]}") >"${out}" 2>&1 || rc=$?
  if [[ -d "${work}/.standby-aside" ]]; then
    mv "${work}/.standby-aside" "${work}/standby"
  fi
  cat "${out}"
  if [[ ${rc} -ne 0 ]]; then
    echo "== ${run}: validate.sh exited ${rc}"
    status=1
  elif [[ ${strict} -eq 1 ]] && grep -E "^note" "${out}" | grep -E "${skipped}"; then
    echo "== ${run}: the notes above are checks that did not run"
    status=1
  elif is_install "${run}"; then
    echo "== ${run}: passed, $(grep -ci '^note' "${out}") notes"
  else
    echo "== ${run}: passed, $(grep -c '^OK' "${out}") OK, $(grep -ci '^note' "${out}") notes"
  fi
done
exit "${status}"
