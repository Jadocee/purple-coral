#!/usr/bin/env bash
# The sandbox: each host of the estate as a box, a Debian 13 container of
# root's Podman with systemd as PID 1 and Podman's own stack inside, made from
# tests/sandbox/, to install into, break and put back as often as a change
# needs. docs/sandbox.md is its page.
#
#   tests/sandbox.sh build [--ca FILE]      the box image, from tests/sandbox/,
#                                           the one it replaces removed where
#                                           nothing runs it
#     --ca FILE                             trust FILE's certificate in the
#                                           build, where a proxy on the way to
#                                           Go's module proxy signs its own
#   tests/sandbox.sh up HOST [OPTION...]    make HOST's box and start it, or
#                                           start it again
#     --isolated                            no network: the LAN interface
#                                           alone, with the host's address
#     --images                              read images from this machine's
#                                           store too (gateway, standby, media)
#     --env FILE                            set FILE's values over the box's
#                                           .env, again and again if given so
#   tests/sandbox.sh sync HOST              the working tree into the box again
#   tests/sandbox.sh run HOST [--root] CMD  CMD in the box's checkout of HOST
#   tests/sandbox.sh shell HOST [--root]    a shell there
#   tests/sandbox.sh pull HOST              the images HOST's box runs, pulled
#                                           into this machine's store
#   tests/sandbox.sh snapshot HOST NAME     keep the box as it stands
#   tests/sandbox.sh restore HOST NAME      put it back as it stood then
#   tests/sandbox.sh forget HOST NAME       drop that snapshot
#   tests/sandbox.sh ls                     the image, the boxes and snapshots
#   tests/sandbox.sh down HOST              stop the box, keeping everything
#   tests/sandbox.sh rm HOST                remove the box, its snapshots kept
#   tests/sandbox.sh check [OPTION...] [RUN...]
#                                           what CI runs, in a new box with CI's
#                                           tools: tests/shellcheck.sh, then
#                                           tools/estate.py check, then
#                                           tests/validate.sh --strict. RUN is
#                                           a run of tests/validate.sh, or
#                                           'shellcheck' or 'estate', and names
#                                           only those
#     --env FILE, --patch FILE              passed on to tests/validate.sh
#   tests/sandbox.sh fresh HOST... [OPTION...]
#                                           each HOST installed from nothing in
#                                           a new box, a line for each step:
#                                           purge, the steps, the host's checks,
#                                           purge, the host step and the checks
#                                           again. The box goes unless a step
#                                           failed
#     --steps LIST                          these setup steps, comma separated,
#                                           in place of packages, preflight,
#                                           validate, host and firewall
#     --install                             each box's .env as its install
#                                           leaves it before validate, from
#                                           tests/install-env.sh, over the
#                                           fixture's
#     --lan, --images, --env FILE           a box made as up makes it, isolated
#                                           without --lan
#     --keep                                keep every box
#     --logs DIR                            each step's output in DIR
#   tests/sandbox.sh link HOST HOST         a cable between two boxes, so
#                                           isolated ones reach each other,
#                                           until either stops
#   tests/sandbox.sh serve HOST URL FILE    FILE as the box's curl's answer for
#                                           URL, a download the box cannot make
#   tests/sandbox.sh serve HOST --off       the box's own curl again
#   tests/sandbox.sh offbox HOST            a remote in the box that takes
#                                           copies and refuses to delete them,
#                                           and a key pair, set in its .env as
#                                           BACKUP_OFFBOX_REMOTE and
#                                           BACKUP_AGE_RECIPIENT, until the box
#                                           stops
#   tests/sandbox.sh offbox HOST --off      the fixture's values again
#
# HOST is gateway, standby, media, apps, personal or renovate. A new box holds
# the working tree at /opt/selfhost, owned by its account estate, who has
# sudo without a password, and HOST's .env from tests/fixtures. It sits on
# estate-sb-lan, a Podman network on the fixtures' LAN with the router's
# address as its gateway, at the address the fixtures give HOST, so boxes
# reach each other as the hosts do, and the internet through this machine.
# Its LAN interface has the name the .env gives LAN_IF, as the host's has.
# A box never sees the working tree itself: sync copies it in, so a run
# tests what was synced, and it never sees a real .env unless --env gives one.
#
# Run it as root: a box is a privileged container, as Podman in a box needs.
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
SELF="${ROOT}/tests/sandbox.sh"
SANDBOX="${ROOT}/tests/sandbox"
IMAGE=localhost/estate-sandbox:trixie
SNAPSHOTS=localhost/estate-sandbox-snapshot
# ESTATE_SB names another set of boxes, so that two checkouts keep theirs apart.
PREFIX="${ESTATE_SB:-estate-sb}"
[[ "${PREFIX}" =~ ^[a-z][a-z0-9-]{0,30}$ ]] || { echo "ESTATE_SB is ${PREFIX}: small letters, digits and hyphens." >&2; exit 2; }
LAN="${PREFIX}-lan"
OPERATOR=estate
CHECKOUT=/opt/selfhost

usage() { sed -n '2,/^[^#]/p' "$0" | sed '$d' | sed 's/^# \?//'; }
die() { echo "$*" >&2; exit 1; }

# A value from a fixture, as its .env gives it.
fixture() { sed -n "s/^$2=//p" "${ROOT}/tests/fixtures/$1.env" | tail -n 1; }

# Each host's address on the fixtures' LAN, where the gateway's fixture
# expects to find it.
address() {
  case "$1" in
    gateway) fixture gateway PI_LAN_IP ;;
    standby) fixture standby STANDBY_LAN_IP ;;
    media) fixture gateway VM_MEDIA_HOST ;;
    apps) fixture gateway VM_APPS_HOST ;;
    personal) fixture gateway VM_PERSONAL_HOST ;;
    renovate) fixture gateway VM_RENOVATE_HOST ;;
    *) return 1 ;;
  esac
}

box() { echo "${PREFIX}-$1"; }

# The LAN interface's name, as the host's .env gives LAN_IF: its fixture's,
# or the last of the files given to set over it.
lan_if() {
  local host="$1" f n
  shift
  n="$(fixture "${host}" LAN_IF)"
  for f in "$@"; do
    grep -q '^LAN_IF=' "${f}" && n="$(sed -n 's/^LAN_IF=//p' "${f}" | tail -n 1)"
  done
  [[ "${n:=eth0}" =~ ^[A-Za-z][A-Za-z0-9_.-]{0,14}$ ]] || return 1
  echo "${n}"
}

# The box's volumes, as name:path. Podman's storage cannot sit on the box's
# own overlay, so root's, each login's under /home, and a rootless host's
# account's, are volumes.
volumes() {
  echo "${PREFIX}-$1-containers:/var/lib/containers"
  echo "${PREFIX}-$1-home:/home"
  case "$1" in apps | personal | renovate) echo "${PREFIX}-$1-account:/var/lib/selfhost-$1" ;; esac
}

running() { [[ "$(podman container inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == true ]]; }
label() { podman inspect -f "{{index .Config.Labels \"$2\"}}" "$1" 2>/dev/null; }
image_label() { podman image inspect -f "{{index .Labels \"$2\"}}" "$1" 2>/dev/null; }

# What the image is built from: a box image older than these files predates
# a change to them.
source_id() {
  { cat "${SANDBOX}/Containerfile" "${SANDBOX}/init.sh" "${SANDBOX}/boot.sh" \
      "${SANDBOX}/estate-sandbox.service" "${ROOT}/tools/host-packages.txt" "${ROOT}/tools/host-packages.sh" \
      "${ROOT}/tools/apt-lock.sh" "${ROOT}/tools/go/Containerfile"
    shellcheck_pin; } |
    sha256sum | cut -c1-16
}

# The ShellCheck CI installs, as its workflow pins shellcheck-py. The box is
# built with the same, so the one pin moves both.
shellcheck_pin() {
  sed -n 's/.*shellcheck-py==\([0-9][0-9.]*\).*/\1/p' "${ROOT}/.github/workflows/ci.yml" | sort -u
}

need_host() {
  address "${1:-}" >/dev/null || die "No such host: ${1:-}. One of gateway, standby, media, apps, personal or renovate."
}

need_box() {
  podman container exists "$(box "$1")" || die "No box for $1: tests/sandbox.sh up $1"
}

need_running() {
  need_box "$1"
  running "$(box "$1")" || die "$(box "$1") is stopped: tests/sandbox.sh up $1"
}

need_name() {
  [[ "${1:-}" =~ ^[a-z0-9][a-z0-9._-]{0,39}$ ]] || die "A snapshot's name is lower case letters, digits, dots, dashes and underscores."
}

lan_network() {
  podman network exists "${LAN}" && return 0
  local subnet router
  subnet="$(fixture gateway LAN_SUBNET)"
  router="$(fixture gateway ROUTER_IP)"
  podman network create --subnet "${subnet}" --gateway "${router}" --label estate.sandbox=lan "${LAN}" >/dev/null ||
    { echo "Could not make ${LAN} on ${subnet}, the fixtures' LAN. Where this machine is on that subnet itself," >&2
      echo "Podman refuses it: use --isolated." >&2; return 1; }
  echo "Made ${LAN}: ${subnet}, the router's ${router} its gateway."
}

graphroot() { podman info --format '{{.Store.GraphRoot}}'; }

# Makes a box's container, not started. Its address, network, LAN interface
# and whether it reads this machine's images are labels, which a snapshot
# keeps.
make_box() {
  local host="$1" image="$2" network="$3" share="$4" nic="$5" name args=() v
  name="$(box "${host}")"
  args=(--name "${name}" --hostname "${host}" --privileged --systemd=always
    --label "estate.sandbox.host=${host}" --label "estate.sandbox.network=${network}"
    --label "estate.sandbox.images=${share}" --label "estate.sandbox.nic=${nic}")
  while IFS= read -r v; do args+=(-v "${v}"); done < <(volumes "${host}")
  if [[ "${network}" == lan ]]; then
    lan_network || return 1
    args+=(--network "${LAN}:ip=$(address "${host}"),interface_name=${nic}")
  else
    args+=(--network none)
  fi
  [[ "${share}" == 1 ]] && args+=(-v "$(graphroot):/var/lib/estate-sandbox/images:ro")
  podman create -q "${args[@]}" "${image}" >/dev/null
}

# The admin's computer on an isolated box's stand-in LAN: the first address in
# the fixtures' ADMIN_SUBNET.
admin_host() {
  local a b c d
  IFS=. read -r a b c d <<<"$(fixture gateway ADMIN_SUBNET | cut -d/ -f1)"
  printf '%s.%s.%s.%s\n' "${a}" "${b}" "${c}" "$((d + 1))"
}

# The box's own settings, read at each boot by tests/sandbox/boot.sh.
box_env() {
  local host="$1" network="$2" share="$3" nic="$4" prefix
  prefix="$(fixture gateway LAN_SUBNET)"
  printf 'BOX_HOST=%s\nBOX_NETWORK=%s\nBOX_NIC=%s\nBOX_ADDRESS=%s/%s\nBOX_ROUTER=%s\nBOX_ADMIN=%s\nBOX_IMAGES=%s\n' \
    "${host}" "${network}" "${nic}" "$(address "${host}")" "${prefix##*/}" "$(fixture gateway ROUTER_IP)" "$(admin_host)" "${share}"
}

# Until systemd has finished starting the box: systemctl answers nothing
# until PID 1 is systemd, then waits for the boot to end.
booted() {
  local deadline=$((SECONDS + 180)) state=""
  while ((SECONDS < deadline)); do
    state="$(timeout $((deadline - SECONDS)) podman exec "$1" systemctl is-system-running --wait 2>/dev/null)"
    case "${state}" in running | degraded | maintenance | stopping) break ;; esac
    sleep 1
  done
  echo "${state}"
}

# A unit named for a container's ID is one run of its health check, which
# fails while the container is still starting, as on a host. Those are
# counted, and only other units are named.
start_box() {
  local name state failed checks pattern='^[0-9a-f]{64}-[0-9a-f]+\.service$'
  name="$(box "$1")"
  running "${name}" || podman start "${name}" >/dev/null || return 1
  state="$(booted "${name}")"
  case "${state}" in
    running) ;;
    degraded)
      failed="$(podman exec "${name}" systemctl list-units --state=failed --plain --no-legend 2>/dev/null | awk '{print $1}')"
      checks="$(grep -cE "${pattern}" <<<"${failed}")"
      failed="$(grep -vE "${pattern}" <<<"${failed}" | paste -sd ' ')"
      [[ -n "${failed}" ]] && echo "note  ${name}'s systemd is degraded, these failed: ${failed}"
      case "${checks}" in
        0) ;;
        1) echo "note  a health check of ${name}'s containers has failed so far, as one does while a stack starts: podman ps in the box shows each one's health" ;;
        *) echo "note  ${checks} health checks of ${name}'s containers have failed so far, as they do while a stack starts: podman ps in the box shows each one's health" ;;
      esac ;;
    *) echo "${name}'s systemd did not finish starting in 180 seconds: ${state:-no answer}" >&2; return 1 ;;
  esac
  podman exec "${name}" journalctl -b -u estate-sandbox.service -o cat --no-pager 2>/dev/null |
    grep -v -E '^(Starting|Finished) ' | sed 's/^/note  /'
  return 0
}

# The box's .env: the fixture's, or the box's own when it has one, with each
# file given set over it. It goes in through stdin, never an argument.
write_env() {
  local host="$1" fresh="$2" name work f
  shift 2
  name="$(box "${host}")"
  work="$(mktemp)"
  if [[ "${fresh}" == 1 ]]; then
    cat "${ROOT}/tests/fixtures/${host}.env" >"${work}"
  else
    podman exec "${name}" cat "${CHECKOUT}/${host}/.env" >"${work}" 2>/dev/null ||
      cat "${ROOT}/tests/fixtures/${host}.env" >"${work}"
  fi
  for f in "$@"; do overlay_env "${work}" "${f}"; done
  podman exec -i -u "${OPERATOR}" "${name}" sh -c "umask 077 && cat > ${CHECKOUT}/${host}/.env" <"${work}"
  local rc=$?
  rm -f -- "${work}"
  return "${rc}"
}

# A certificate given with --ca is mounted where Go and curl look for one in
# each build step, and kept out of the image.
cmd_build() {
  local packages backports gopkgs gobin iid rc=0 ca=() old new scpin
  while (($#)); do
    case "$1" in
      --ca) [[ -f "${2:-}" ]] || die "--ca needs a certificate's file."
        ca=(-v "$(realpath "$2"):/etc/pki/tls/certs/estate-build-ca.pem:ro"); shift ;;
      *) die "Unknown option for build: $1" ;;
    esac
    shift
  done
  old="$(podman image inspect -f '{{.Id}}' "${IMAGE}" 2>/dev/null)"
  packages="$(awk '$1 == "debian" { print $2 $3 }' "${ROOT}/tools/host-packages.txt" | sort -u | paste -sd ' ')"
  backports="$(awk '$1 == "backports" { print $2 $3 }' "${ROOT}/tools/host-packages.txt" | sort -u | paste -sd ' ')"
  gopkgs="$(awk '$1 == "go" { for (i = 5; i <= NF; i++) if ($i ~ /^mod=/) print substr($i, 5) "/cmd/" $2 "@" substr($3, 2) }' \
    "${ROOT}/tools/host-packages.txt" | sort -u | paste -sd ' ')"
  scpin="$(shellcheck_pin)"
  [[ "${scpin}" =~ ^[0-9][0-9.]*$ ]] ||
    die "CI's workflow should pin one shellcheck-py, and pins '${scpin//$'\n'/ }'."
  gobin="$(mktemp -d)" iid="$(mktemp)"
  if [[ -n "${gopkgs}" ]]; then
    podman build --network host --layers=false --iidfile "${iid}" --build-arg "GO_PACKAGES=${gopkgs}" "${ca[@]}" \
      -f "${ROOT}/tools/go/Containerfile" -o "type=local,dest=${gobin}" "${ROOT}/tools/go" || rc=$?
    [[ -s "${iid}" ]] && podman rmi -f "$(cat "${iid}")" >/dev/null 2>&1
  fi
  (( rc == 0 )) && podman build "${ca[@]}" --build-arg "PACKAGES=${packages}" --build-arg "BACKPORTS=${backports}" \
    --build-arg "SHELLCHECK_PY=${scpin}" --build-context "tools=${ROOT}/tools" --build-context "gobin=${gobin}" \
    --label "estate.sandbox.source=$(source_id)" -t "${IMAGE}" "${SANDBOX}" || rc=1
  rm -rf -- "${gobin:?}" "${iid:?}"
  (( rc == 0 )) || die "The box image did not build."
  echo "Built ${IMAGE}, with every Debian package tools/host-packages.txt names, backports' among them, its Go commands built at their pins, and ShellCheck at CI's, shellcheck-py ${scpin}."
  new="$(podman image inspect -f '{{.Id}}' "${IMAGE}")"
  if [[ -n "${old}" && "${old}" != "${new}" ]]; then
    if podman rmi "${old}" >/dev/null 2>&1; then
      echo "Removed the image it replaces, ${old:0:12}."
    else
      echo "note  kept the image it replaces, ${old:0:12}: a box or a snapshot still runs it."
    fi
  fi
}

cmd_up() {
  local host="${1:-}" network=lan share=0 envs=() name fresh=0 was nic
  need_host "${host}"
  shift
  while (($#)); do
    case "$1" in
      --isolated) network=isolated ;;
      --images) share=1 ;;
      --env) [[ -f "${2:-}" ]] || die "--env needs a file."; envs+=("$2"); shift ;;
      *) die "Unknown option for up: $1" ;;
    esac
    shift
  done
  name="$(box "${host}")"
  nic="$(lan_if "${host}" "${envs[@]}")" || die "LAN_IF names no interface Linux could have."
  if podman container exists "${name}"; then
    was="$(label "${name}" estate.sandbox.network) $(label "${name}" estate.sandbox.images)"
    [[ "${was}" == "${network} ${share}" ]] ||
      echo "note  ${name} was made with network ${was% *} and images ${was#* }, and keeps them: rm it and up again to change them."
    was="$(label "${name}" estate.sandbox.nic)"
    [[ "${was:-eth0}" == "${nic}" ]] ||
      echo "note  ${name}'s LAN interface is ${was:-eth0}, where LAN_IF now names ${nic}: rm it and up again to rename it."
    [[ "$(podman inspect -f '{{.Image}}' "${name}")" == "$(podman image inspect -f '{{.Id}}' "${IMAGE}" 2>/dev/null)" ]] ||
      echo "note  ${name} runs an earlier box image, or a snapshot's: rm it and up again to move it to the current one."
  else
    podman image exists "${IMAGE}" || die "No box image yet: tests/sandbox.sh build"
    [[ "$(image_label "${IMAGE}" estate.sandbox.source)" == "$(source_id)" ]] ||
      echo "note  ${IMAGE} was built from other files than tests/sandbox/ and tools/host-packages.txt hold now: tests/sandbox.sh build"
    if [[ "${share}" == 1 ]] && [[ "${host}" == apps || "${host}" == personal || "${host}" == renovate ]]; then
      die "--images is for root's Podman: ${host}'s stacks run rootless, as an account that could not use root's images, so its box pulls its own."
    fi
    make_box "${host}" "${IMAGE}" "${network}" "${share}" "${nic}" || die "Could not make ${name}."
    local cfg
    cfg="$(mktemp)"
    box_env "${host}" "${network}" "${share}" "${nic}" >"${cfg}"
    podman cp "${cfg}" "${name}:/etc/estate-sandbox/box.env" || { rm -f -- "${cfg}"; die "Could not write ${name}'s box.env."; }
    rm -f -- "${cfg}"
    fresh=1
  fi
  start_box "${host}" || die "${name} did not start: podman logs ${name}"
  if ! podman exec "${name}" test -d "${CHECKOUT}"; then
    in_box "${name}" root / bash -c "
      { id -u ${OPERATOR} >/dev/null 2>&1 || useradd --create-home --uid 1000 --user-group --groups sudo --shell /bin/bash ${OPERATOR}; } &&
      printf '%s ALL=(ALL:ALL) NOPASSWD: ALL\n' ${OPERATOR} > /etc/sudoers.d/estate-sandbox &&
      chmod 440 /etc/sudoers.d/estate-sandbox &&
      loginctl enable-linger ${OPERATOR} &&
      install -d -o ${OPERATOR} -g ${OPERATOR} -m 755 ${CHECKOUT}" </dev/null ||
      die "Could not make ${name}'s account and checkout."
  fi
  if ! podman exec "${name}" test -e /var/lib/estate-sandbox/synced; then
    cmd_sync "${host}" || exit 1
  fi
  podman exec "${name}" test -e "${CHECKOUT}/${host}/.env" || fresh=1
  if [[ "${fresh}" == 1 || ${#envs[@]} -gt 0 ]]; then
    write_env "${host}" "${fresh}" "${envs[@]}" || die "Could not write ${name}'s .env."
    echo "${CHECKOUT}/${host}/.env: $( ((fresh)) && echo "tests/fixtures/${host}.env" || echo "the box's own")$( ((${#envs[@]})) && printf ', with %s over it' "${envs[*]}")."
  fi
  was="$(label "${name}" estate.sandbox.nic)"
  echo "${name} is up: $(address "${host}") on ${was:-eth0}, $([[ "$(label "${name}" estate.sandbox.network)" == lan ]] && echo "on ${LAN}" || echo "with no network"), images $([[ "$(label "${name}" estate.sandbox.images)" == 1 ]] && echo "its own and this machine's" || echo "its own")."
  echo "Next: tests/sandbox.sh run ${host} ./scripts/setup.sh"
}

# The working tree into the box: what git tracks and each new file it does
# not ignore, as tests/validate.sh copies it, owned by the box's account. A
# file synced before and gone from the tree now is removed. Nothing else in
# the checkout is touched: the .env, and what the host's runs wrote, stay.
cmd_sync() {
  local host="${1:-}" name list old gone rc=0
  need_host "${host}"
  need_running "${host}"
  name="$(box "${host}")"
  list="$(mktemp)" old="$(mktemp)" gone="$(mktemp)"
  (cd "${ROOT}" && git ls-files -z --cached --others --exclude-standard) |
    while IFS= read -r -d '' f; do
      [[ -e "${ROOT}/${f}" || -L "${ROOT}/${f}" ]] && printf '%s\0' "${f}"
    done | sort -z >"${list}"
  podman exec "${name}" cat /var/lib/estate-sandbox/synced >"${old}" 2>/dev/null || : >"${old}"
  comm -z -23 "${old}" "${list}" >"${gone}"
  (cd "${ROOT}" && tar --null -T "${list}" -cf -) |
    podman exec -i -u "${OPERATOR}" "${name}" tar -C "${CHECKOUT}" -xf - || rc=1
  if [[ ${rc} -eq 0 && -s "${gone}" ]]; then
    podman exec -i -u "${OPERATOR}" -w "${CHECKOUT}" "${name}" xargs -0 -r rm -f -- <"${gone}" || rc=1
  fi
  [[ ${rc} -eq 0 ]] && { podman exec -i "${name}" sh -c 'cat > /var/lib/estate-sandbox/synced' <"${list}" || rc=1; }
  [[ ${rc} -eq 0 ]] &&
    echo "Synced $(tr -cd '\0' <"${list}" | wc -c) files into ${name}:${CHECKOUT}, $(tr -cd '\0' <"${gone}" | wc -c) gone from the tree removed."
  rm -f -- "${list}" "${old}" "${gone}"
  [[ ${rc} -eq 0 ]] || echo "The sync into ${name} failed." >&2
  return "${rc}"
}

# CMD as USER in DIR, as a unit of the box's own systemd, not as a process
# beside it: on a machine that mounts cgroup v1, what podman exec starts
# sits outside the box's cgroups, and logind refuses it, so loginctl and
# systemctl --user fail, where a unit runs as a login's would. The account's
# session is the one its linger keeps, as a login over SSH would have one.
# systemd-run looks for CMD from where it runs, so it runs in DIR too. What
# CMD leaves running outlives it, as a login's does on a host, Debian's
# logind keeping a user's processes: conmon among them, which podman run -d
# leaves in the unit's own cgroup when it runs in one, and which the unit's
# end would otherwise kill, leaving its container without a log or a stop.
in_box() {
  local name="$1" user="$2" dir="$3" opts
  shift 3
  opts=(--quiet --wait --collect -p KillMode=process "--uid=${user}" "--working-directory=${dir}"
    -E "TERM=${TERM:-xterm}")
  # An account but root's gets the PATH OpenSSH's server gives it on Debian,
  # as a command the Pi runs over ssh has it: /usr/sbin is root's alone. A
  # unit's own PATH would hold /usr/sbin, and hide a check that needs it.
  [[ "${user}" == root ]] ||
    opts+=(-E XDG_RUNTIME_DIR=/run/user/1000 -E DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
      -E PATH=/usr/local/bin:/usr/bin:/bin:/usr/games)
  if [[ -t 0 && -t 1 ]]; then
    podman exec -it -w "${dir}" "${name}" systemd-run --pty "${opts[@]}" "$@"
  else
    podman exec -i -w "${dir}" "${name}" systemd-run --pipe "${opts[@]}" "$@"
  fi
}

cmd_run() {
  local host="${1:-}" user="${OPERATOR}"
  need_host "${host}"
  shift
  [[ "${1:-}" == --root ]] && { user=root; shift; }
  [[ "${1:-}" == -- ]] && shift
  (($#)) || die "run needs a command: tests/sandbox.sh run ${host} ./scripts/setup.sh"
  need_running "${host}"
  in_box "$(box "${host}")" "${user}" "${CHECKOUT}/${host}" "$@"
}

cmd_shell() {
  local host="${1:-}" user="${OPERATOR}"
  need_host "${host}"
  [[ "${2:-}" == --root ]] && user=root
  need_running "${host}"
  in_box "$(box "${host}")" "${user}" "${CHECKOUT}/${host}" /bin/bash -l
}

# The images HOST's box would pull, as its setup's stack step lists them from
# its .env and COMPOSE_PROFILES, and every upstream image its Dockerfiles
# build from, pulled here, where a box made with --images reads them.
cmd_pull() {
  local host="${1:-}" name images=() image pulled=0 had=0
  need_host "${host}"
  need_running "${host}"
  name="$(box "${host}")"
  mapfile -t images < <({
    in_box "${name}" "${OPERATOR}" "${CHECKOUT}/${host}" python3 -I ../tools/quadlet.py config . --images --pulled </dev/null
    (cd "${ROOT}" && git ls-files -z "${host}/*Dockerfile" | xargs -0 -r grep -h -o -E '^FROM [^ ]+@sha256:[0-9a-f]{64}' | cut -d' ' -f2)
  } | sort -u)
  ((${#images[@]})) || die "${name} lists no images: run its setup's env step first, or check its .env."
  for image in "${images[@]}"; do
    if podman image exists "${image}"; then
      had=$((had + 1))
    else
      podman pull -q "${image}" >/dev/null || die "Could not pull ${image}"
      pulled=$((pulled + 1))
    fi
  done
  echo "${#images[@]} images for ${host}: ${pulled} pulled, ${had} here already."
}

copy_volume() {
  podman volume rm -f "$2" >/dev/null 2>&1
  podman volume create --label "estate.sandbox.volume=$2" "$2" >/dev/null &&
    podman run --rm --privileged --network none --entrypoint cp -v "$1:/from:ro" -v "$2:/to" "${IMAGE}" -a /from/. /to/
}

cmd_snapshot() {
  local host="${1:-}" name="${2:-}" b snap was=0 v
  need_host "${host}"
  need_name "${name}"
  need_box "${host}"
  b="$(box "${host}")"
  snap="${SNAPSHOTS}:${host}-${name}"
  running "${b}" && { was=1; podman stop -t 120 "${b}" >/dev/null; }
  podman commit -q \
    --change "LABEL estate.sandbox.snapshot=${host}/${name}" \
    --change "LABEL estate.sandbox.network=$(label "${b}" estate.sandbox.network)" \
    --change "LABEL estate.sandbox.images=$(label "${b}" estate.sandbox.images)" \
    --change "LABEL estate.sandbox.nic=$(label "${b}" estate.sandbox.nic)" \
    "${b}" "${snap}" >/dev/null || die "Could not commit ${b}."
  # A copy that fails leaves no snapshot behind: restore would put its empty
  # or partial volume over the box's.
  while IFS= read -r v; do
    v="${v%%:*}"
    copy_volume "${v}" "${v}.${name}" && continue
    podman rmi "${snap}" >/dev/null 2>&1
    while IFS= read -r w; do podman volume rm -f "${w%%:*}.${name}" >/dev/null 2>&1; done < <(volumes "${host}")
    [[ ${was} -eq 1 ]] && start_box "${host}"
    die "Could not copy ${v}, so no snapshot ${host}/${name} was kept."
  done < <(volumes "${host}")
  echo "Snapshot ${host}/${name}: ${snap}, with the box's volumes beside it."
  [[ ${was} -eq 1 ]] && { start_box "${host}" || exit 1; }
  return 0
}

cmd_restore() {
  local host="${1:-}" name="${2:-}" b snap v nic
  need_host "${host}"
  need_name "${name}"
  b="$(box "${host}")"
  snap="${SNAPSHOTS}:${host}-${name}"
  podman image exists "${snap}" || die "No snapshot ${host}/${name}: tests/sandbox.sh ls"
  while IFS= read -r v; do
    podman volume exists "${v%%:*}.${name}" ||
      die "Snapshot ${host}/${name} holds no copy of ${v%%:*}, so the box is left as it is: tests/sandbox.sh forget ${host} ${name}"
  done < <(volumes "${host}")
  podman rm -f -t 120 "${b}" >/dev/null 2>&1
  while IFS= read -r v; do
    v="${v%%:*}"
    copy_volume "${v}.${name}" "${v}" || die "Could not put ${v} back."
  done < <(volumes "${host}")
  nic="$(image_label "${snap}" estate.sandbox.nic)"
  make_box "${host}" "${snap}" "$(image_label "${snap}" estate.sandbox.network)" \
    "$(image_label "${snap}" estate.sandbox.images)" "${nic:-eth0}" || die "Could not make ${b} from ${snap}."
  start_box "${host}" || die "${b} did not start: podman logs ${b}"
  echo "${b} is back as snapshot ${host}/${name} left it."
}

cmd_forget() {
  local host="${1:-}" name="${2:-}" v
  need_host "${host}"
  need_name "${name}"
  podman rmi "${SNAPSHOTS}:${host}-${name}" >/dev/null || die "No snapshot ${host}/${name}."
  while IFS= read -r v; do podman volume rm -f "${v%%:*}.${name}" >/dev/null; done < <(volumes "${host}")
  echo "Forgot snapshot ${host}/${name}."
}

cmd_ls() {
  local built
  if podman image exists "${IMAGE}"; then
    built="$(podman image inspect -f '{{.Created.Format "2006-01-02 15:04"}}' "${IMAGE}")"
    if [[ "$(image_label "${IMAGE}" estate.sandbox.source)" == "$(source_id)" ]]; then
      echo "Image  ${IMAGE}, built ${built} from the files as they are"
    else
      echo "Image  ${IMAGE}, built ${built} from other files: tests/sandbox.sh build"
    fi
  else
    echo "Image  none yet: tests/sandbox.sh build"
  fi
  echo "Boxes"
  podman ps -a --filter label=estate.sandbox.host --format \
    '  {{.Names}}	{{.State}}	{{index .Labels "estate.sandbox.network"}}	{{index .Labels "estate.sandbox.nic"}}	images {{index .Labels "estate.sandbox.images"}}'
  echo "Snapshots"
  podman images --filter label=estate.sandbox.snapshot --format \
    '  {{index .Labels "estate.sandbox.snapshot"}}	{{.CreatedSince}}	{{.Size}}'
}

cmd_down() {
  need_host "${1:-}"
  need_box "$1"
  podman stop -t 120 "$(box "$1")" >/dev/null && echo "$(box "$1") is stopped, its volumes and snapshots kept."
}

cmd_rm() {
  local v
  need_host "${1:-}"
  podman rm -f -t 120 "$(box "$1")" >/dev/null 2>&1
  while IFS= read -r v; do podman volume rm -f "${v%%:*}" >/dev/null 2>&1; done < <(volumes "$1")
  echo "Removed $(box "$1") and its volumes. Its snapshots are kept: tests/sandbox.sh ls"
}

# tests/validate.sh --strict in a box of its own, on the working tree
# mounted read-only, with what CI adds: keepalived's health script where
# keepalived -t looks for it, and its account. The images the gateway's
# validate.sh compares its socket proxy's template and CrowdSec's start.sh with
# are pulled into this machine's store first, which the box reads, so the box
# needs no network.
# Like CI's runner, the box has an eth0 at none of the hosts' addresses, one
# of the documentation's (RFC 5737): a host's validate.sh asks the kernel it
# runs on about that host only where it finds the host's own address. Each
# file --env or --patch gives is mounted read-only beside the tree.
# What CI runs, in a box of its own with CI's ShellCheck: tests/shellcheck.sh,
# tools/estate.py check and tests/validate.sh --strict, or those RUN names.
# The box has no network. The images the gateway's runs compare with, or run,
# are pulled here, into the store the box reads, as tests/validate.sh --pull
# pulls them on CI's runner.
cmd_check() {
  local runs=() opts=() mounts=() n=0 name="${PREFIX}-check-$$" vol="${PREFIX}-check-$$-containers" common cfg images image rc
  local sc=0 est=0 val=0 vruns=() r
  while (($#)); do
    case "$1" in
      --env | --patch)
        [[ -f "${2:-}" ]] || die "$1 needs a file."
        mounts+=(-v "$(realpath "$2"):/plant/${n}:ro")
        opts+=("$1" "/plant/${n}")
        n=$((n + 1))
        shift ;;
      *) runs+=("$1") ;;
    esac
    shift
  done
  for r in "${runs[@]}"; do
    case "${r}" in
      shellcheck) sc=1 ;;
      estate) est=1 ;;
      *) vruns+=("${r}") val=1 ;;
    esac
  done
  ((${#runs[@]})) || sc=1 est=1 val=1
  podman image exists "${IMAGE}" || die "No box image yet: tests/sandbox.sh build"
  # Named for this run, so two go side by side, and gone however it ends.
  # shellcheck disable=SC2064  # both names as they are now
  trap "podman rm -f -t 10 '${name}' >/dev/null 2>&1; podman volume rm -f '${vol}' >/dev/null 2>&1" EXIT
  trap 'exit 130' INT TERM
  # A linked worktree's git directory is elsewhere.
  common="$(cd "${ROOT}" && realpath -- "$(git rev-parse --git-common-dir)")"
  [[ "${common}" == "${ROOT}"/* ]] || mounts+=(-v "${common}:${common}:ro")
  podman create -q --name "${name}" --hostname check --privileged --systemd=always --network none \
    -v "${vol}:/var/lib/containers" -v "$(graphroot):/var/lib/estate-sandbox/images:ro" \
    -v "${ROOT}:/tree:ro" "${mounts[@]}" "${IMAGE}" >/dev/null || die "Could not make ${name}."
  cfg="$(mktemp)"
  printf 'BOX_HOST=check\nBOX_NETWORK=isolated\nBOX_NIC=eth0\nBOX_ADDRESS=198.51.100.10/24\nBOX_ROUTER=198.51.100.1\nBOX_IMAGES=1\n' >"${cfg}"
  podman cp "${cfg}" "${name}:/etc/estate-sandbox/box.env"
  rm -f -- "${cfg}"
  podman start "${name}" >/dev/null && booted "${name}" >/dev/null
  images=""
  # Only the validate runs compare with images: shellcheck and estate need none.
  ((val == 0)) || images="$(podman exec "${name}" bash -c '
    git config --global --add safe.directory /tree
    work="$(mktemp -d)"
    (cd /tree && git ls-files -z --cached --others --exclude-standard | tar --null -T - -cf -) | tar -xf - -C "${work}"
    cp /tree/tests/fixtures/gateway.env "${work}/gateway/.env"
    python3 -I "${work}/tools/quadlet.py" config "${work}/gateway" --profile "*" --images | grep -E "/(docker-socket-proxy|crowdsec|vector):" | sort -u')"
  while IFS= read -r image; do
    if [[ -n "${image}" ]] && ! podman image exists "${image}"; then
      podman pull -q "${image}" >/dev/null || echo "note  could not pull ${image}: the gateway's runs will say its check did not run"
    fi
  done <<<"${images}"
  podman exec "${name}" bash -c '
    sc="$1" est="$2" val="$3" status=0
    shift 3
    install -D -m 0755 /tree/gateway/config/static/keepalived/dns-health.sh /etc/keepalived/dns-health.sh
    id keepalived_script >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin keepalived_script
    git config --global --add safe.directory /tree
    cd /tree || exit 1
    if [[ "${sc}" == 1 ]]; then echo "== tests/shellcheck.sh"; tests/shellcheck.sh || status=1; fi
    if [[ "${est}" == 1 ]]; then echo "== tools/estate.py check"; python3 tools/estate.py check || status=1; fi
    if [[ "${val}" == 1 ]]; then echo "== tests/validate.sh --strict"; tests/validate.sh --strict "$@" || status=1; fi
    exit "${status}"' check "${sc}" "${est}" "${val}" "${opts[@]}" "${vruns[@]}"
}

# What a step asks, answered as the operator would: the standby's firewall
# asks to proceed, then every host's firewall asks for 'keep'. The gateway's
# asks to proceed, then, where its ruleset changes who may log in, whether a
# new SSH login from another host still gets in. That login is made once the
# step says its ruleset is loaded, and only one that got in is answered y and
# keep. Any other answer, or none, reverts.
answers() {
  case "$1:$2" in
    gateway:firewall) gateway_firewall_answers ;;
    standby:firewall) printf 'y\nkeep\n' ;;
    *:firewall) printf 'keep\n' ;;
  esac
}

# The FAIL lines in a report's LOG, such as host-baseline.sh --check prints
# and exits 0 after, but those a setup step this run did not take clears.
report_fails() {
  local line re="setup's ([a-z_]+) step"
  while IFS= read -r line; do
    if [[ "${line}" =~ ${re} ]] && ! grep -qx "${BASH_REMATCH[1]}" < <(printf '%s\n' "${steps[@]}"); then
      continue
    fi
    printf '%s\n' "${line}"
  done < <(grep '^FAIL  ' "$1")
}

# One step of a fresh run: a line saying how it went, and its output's last
# lines where it failed. With --report, a FAIL line report_fails keeps fails
# it too.
fresh_step() {
  local report=0 host what log start rc fails=""
  [[ "$1" == --report ]] && { report=1; shift; }
  host="$1" what="$2"
  shift 2
  log="${logs}/${host}.$(printf '%02d' "${count}").${what}.log"
  count=$((count + 1))
  start=${SECONDS}
  "$@" >"${log}" 2>&1
  rc=$?
  ((rc == 0 && report)) && fails="$(report_fails "${log}")"
  if ((rc == 0)) && [[ -z "${fails}" ]]; then
    printf 'PASS  %s: %s (%ss)\n' "${host}" "${what}" $((SECONDS - start))
    passed=$((passed + 1))
  elif ((rc == 0)); then
    printf 'FAIL  %s: %s, %s FAIL line(s) (%ss)\n' "${host}" "${what}" "$(grep -c . <<<"${fails}")" $((SECONDS - start))
    cut -c1-200 <<<"${fails}" | sed 's/^/      | /'
    failed=$((failed + 1))
    rc=1
  else
    printf 'FAIL  %s: %s, exit %s (%ss)\n' "${host}" "${what}" "${rc}" $((SECONDS - start))
    tail -n 12 "${log}" | sed 's/^/      | /'
    failed=$((failed + 1))
  fi
  return "${rc}"
}

# A login over SSH to HOST's box, as its account and by the key fresh gave
# it, as the policy the host step applied lets it: from the admin's computer
# on the stand-in LAN, through the host's firewall, or from inside a box with
# no stand-in.
fresh_login() {
  local name from=() to=127.0.0.1
  name="$(box "$1")"
  if podman exec "${name}" ip netns exec lan true 2>/dev/null; then
    from=(--root ip netns exec lan runuser -u "${OPERATOR}" --) to="$(address "$1")"
  fi
  podman cp "${keys}/id" "${name}:/tmp/estate-sandbox-key" &&
    podman exec "${name}" chown "${OPERATOR}:${OPERATOR}" /tmp/estate-sandbox-key &&
    "${SELF}" run "$1" "${from[@]}" ssh -i /tmp/estate-sandbox-key -o BatchMode=yes \
      -o ConnectTimeout=10 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR \
      "${OPERATOR}@${to}" 'echo "Logged in as $(id -un) by key, from $SSH_CLIENT"'
}

# The gateway's firewall step's answers. It reads them in turn, so each is
# written once the step has said what it asks. The step's output is LOG,
# fresh_step's.
gateway_firewall_answers() {
  local deadline=$((SECONDS + 100))
  printf 'y\n'
  until grep -q 'answers as the gateway' "${log}" 2>/dev/null; do
    ((SECONDS < deadline)) || return 0
    sleep 1
  done
  fresh_login gateway >/dev/null 2>&1 || return 0
  grep -q 'answer y here' "${log}" && printf 'y\n'
  printf 'keep\n'
}

# CMD in HOST's box, given the answers STEP asks for and nothing else, so a
# question no answer meets ends it rather than waiting.
fresh_run() {
  local host="$1" step="$2"
  shift 2
  "${SELF}" run "${host}" "$@" < <(answers "${host}" "${step}")
}

cmd_fresh() {
  local hosts=() steps=(packages preflight validate host firewall) up=(--isolated) keep=0 logs="" host s noipv6
  local passed=0 failed=0 count before keys install=0 own
  while (($#)); do
    case "$1" in
      --steps) [[ -n "${2:-}" ]] || die "--steps needs a list."; IFS=, read -r -a steps <<<"$2"; shift ;;
      --install) install=1 ;;
      --lan) up=("${up[@]/--isolated/}") ;;
      --images) up+=(--images) ;;
      --env) [[ -f "${2:-}" ]] || die "--env needs a file."; up+=(--env "$(realpath "$2")"); shift ;;
      --keep) keep=1 ;;
      --logs) [[ -n "${2:-}" ]] || die "--logs needs a directory."; logs="$2"; shift ;;
      -*) die "Unknown option for fresh: $1" ;;
      *) need_host "$1"; hosts+=("$1") ;;
    esac
    shift
  done
  ((${#hosts[@]})) || die "fresh needs a host: tests/sandbox.sh fresh media"
  mapfile -t up < <(printf '%s\n' "${up[@]}" | sed '/^$/d')
  for host in "${hosts[@]}"; do
    for s in "${steps[@]}"; do
      [[ "${s}" =~ ^[a-z][a-z0-9_]*$ ]] && grep -q "^step_${s}()" "${ROOT}/${host}/scripts/setup.sh" || die "${host}'s setup.sh has no step ${s}: ${host}/scripts/setup.sh --list"
    done
  done
  podman image exists "${IMAGE}" || die "No box image yet: tests/sandbox.sh build"
  if [[ -z "${logs}" ]]; then
    logs="$(mktemp -d "${TMPDIR:-/tmp}/estate-sb-fresh.XXXXXX")"
  else
    mkdir -p "${logs}" || die "Could not make ${logs}."
  fi
  echo "Each step's output is in ${logs}."
  # A key for the box's account, set over the ADMIN_SSH_KEYS each box starts
  # with and under any --env, so the host step applies SSH's policy, as it does
  # only once an account that can sudo holds a key.
  keys="$(mktemp -d "${TMPDIR:-/tmp}/estate-sb-key.XXXXXX")" || die "Could not make a directory for the box's key."
  # shellcheck disable=SC2064  # the path is known now, and the local is gone at exit
  trap "rm -rf -- '${keys:?}'" EXIT
  ssh-keygen -q -t ed25519 -N '' -C estate-sandbox -f "${keys}/id" || die "ssh-keygen could not make the box's key."
  printf 'ADMIN_SSH_KEYS=%s\n' "$(cat "${keys}/id.pub")" >"${keys}/admin.env"
  up=(--env "${keys}/admin.env" "${up[@]}")
  if ((install)); then
    "${ROOT}/tests/install-env.sh" "${keys}/installs" >"${logs}/install-env.log" 2>&1 ||
      die "tests/install-env.sh did not make the installs: ${logs}/install-env.log says why."
  fi
  for host in "${hosts[@]}"; do
    echo "== ${host}"
    count=0
    before=${failed}
    "${SELF}" rm "${host}" >/dev/null
    own=()
    ((install)) && own=(--env "${keys}/installs/${host}/${host}/.env")
    fresh_step "${host}" up "${SELF}" up "${host}" "${own[@]}" "${up[@]}" || continue
    fresh_step "${host}" purge fresh_run "${host}" - make purge YES=1
    noipv6=0
    if [[ "${host}" == apps && ! -d /proc/sys/net/ipv6 ]]; then
      noipv6=1
    fi
    for s in "${steps[@]}"; do
      if [[ "${s}" == host ]] && ((noipv6)); then
        echo "SKIP  apps: host, which stops at its first check on this machine's kernel, built or started without IPv6"
        continue
      fi
      fresh_step "${host}" "${s}" fresh_run "${host}" "${s}" ./scripts/setup.sh --only "${s}"
    done
    if ((noipv6)) && grep -qx host < <(printf '%s\n' "${steps[@]}"); then
      echo "SKIP  apps: login, baseline, packages-check and the steps again, which judge what the host step makes"
      fresh_step "${host}" purge-again fresh_run "${host}" - make purge YES=1
    elif grep -qx host < <(printf '%s\n' "${steps[@]}"); then
      fresh_step "${host}" login fresh_login "${host}"
      fresh_step --report "${host}" baseline fresh_run "${host}" - --root ../tools/host-baseline.sh . --check
      fresh_step --report "${host}" packages-check fresh_run "${host}" - --root ../tools/host-packages.sh . --check
      fresh_step "${host}" purge-again fresh_run "${host}" - make purge YES=1
      fresh_step "${host}" host-again fresh_run "${host}" host ./scripts/setup.sh --only host
      fresh_step --report "${host}" baseline-again fresh_run "${host}" - --root ../tools/host-baseline.sh . --check
    fi
    if ((keep)); then
      echo "Kept $(box "${host}"), as --keep asks."
    elif ((failed > before)); then
      echo "Kept $(box "${host}"), where a step failed: tests/sandbox.sh shell ${host}"
    else
      "${SELF}" rm "${host}" >/dev/null && echo "Removed $(box "${host}")."
    fi
  done
  echo "${passed} steps passed, ${failed} failed. Each one's output is in ${logs}."
  ((failed == 0))
}

# A cable between two boxes: a veth pair made with an end in each, named for
# the box at its other end, and a route over it to that box's address alone.
# An isolated box reaches no other, so a test between hosts links them. The
# cable goes when either box stops.
cmd_link() {
  local a="${1:-}" b="${2:-}" na nb pa pb
  need_host "${a}"
  need_host "${b}"
  [[ "${a}" != "${b}" ]] || die "A box links to another box."
  need_running "${a}"
  need_running "${b}"
  na="$(box "${a}")" nb="$(box "${b}")"
  if podman exec "${na}" ip link show dev "sb-${b}" >/dev/null 2>&1; then
    echo "${na} and ${nb} are linked already."
    return 0
  fi
  command -v ip >/dev/null || die "ip, from iproute2, is not installed here."
  pa="$(podman inspect -f '{{.State.Pid}}' "${na}")" pb="$(podman inspect -f '{{.State.Pid}}' "${nb}")"
  ip link add "sb-${b}" netns "${pa}" type veth peer name "sb-${a}" netns "${pb}" ||
    die "Could not make the cable between ${na} and ${nb}."
  podman exec "${na}" sh -c "ip link set sb-${b} up && ip route replace $(address "${b}")/32 dev sb-${b} src $(address "${a}")" &&
    podman exec "${nb}" sh -c "ip link set sb-${a} up && ip route replace $(address "${a}")/32 dev sb-${a} src $(address "${b}")" ||
    die "Could not route over the cable between ${na} and ${nb}."
  echo "Linked ${na} and ${nb}: $(address "${a}") reaches $(address "${b}") over sb-${b}, until either box stops."
}

# A download a box cannot make, such as a plugin's archive from GitHub to an
# isolated box, answered from a file fetched and checked outside it. The box's
# curl becomes tests/sandbox/curl.sh, which answers each URL it was given a
# file for and passes every other call to curl. --off puts curl back.
cmd_serve() {
  local host="${1:-}" url="${2:-}" file="${3:-}" name key dir=/var/lib/estate-sandbox/served
  local mark="# tests/sandbox.sh serve: a box's curl, a stand-in for some downloads"
  need_host "${host}"
  need_running "${host}"
  name="$(box "${host}")"
  if [[ "${url}" == --off ]]; then
    podman exec -e "MARK=${mark}" "${name}" sh -c \
      '[ "$(sed -n 2p /usr/local/bin/curl 2>/dev/null)" = "${MARK}" ] && rm -f /usr/local/bin/curl; rm -rf '"${dir}" ||
      die "Could not put back ${name}'s curl."
    echo "${name}'s curl is curl's own again."
    return 0
  fi
  [[ "${url}" =~ ^https?://[^[:space:]\\]+$ ]] || die "serve needs a URL: tests/sandbox.sh serve ${host} URL FILE"
  [[ -f "${file}" ]] || die "serve needs a file to answer ${url} with."
  key="$(printf '%s' "${url}" | sha256sum | cut -c1-16)"
  podman exec "${name}" sh -c "install -d -m 0755 ${dir} && touch /var/log/estate-sandbox-served.log &&
    chmod 0666 /var/log/estate-sandbox-served.log" &&
    podman cp "${file}" "${name}:${dir}/${key}" &&
    podman exec -e "URL=${url}" -e "KEY=${key}" "${name}" sh -c '
      chmod 0644 "$0/${KEY}"
      { awk -v u="${URL}" '"'"'$2 != u'"'"' "$0/index" 2>/dev/null; printf "%s %s\n" "${KEY}" "${URL}"; } >"$0/index.new"
      mv "$0/index.new" "$0/index"' "${dir}" &&
    podman cp "${SANDBOX}/curl.sh" "${name}:/usr/local/bin/curl" &&
    podman exec "${name}" chmod 0755 /usr/local/bin/curl ||
    die "Could not serve ${url} in ${name}."
  echo "${name}'s curl answers ${url} with ${file##*/}, sha256 $(sha256sum "${file}" | cut -c1-16), and logs each answer to /var/log/estate-sandbox-served.log."
}

# A remote that takes copies and refuses to delete them, for the copy off the
# box and its read-back: a directory on a tmpfs in the box, made append-only,
# so root's rclone writes and reads there as through a key scoped as
# docs/backups.md section 3 gives one, and its delete fails as that key's
# would. With it, a key pair from the box's age-keygen, the private half kept
# in the box where a host never holds one, standing in for the operator's
# machine. The copies live in the box's memory and go when it stops. The key
# pair and the remote stay until --off, which puts the fixture's values back
# and takes them away.
OFFBOX=/srv/estate-sandbox-offbox
OFFBOX_KEY=/root/estate-sandbox-offbox.key
cmd_offbox() {
  local host="${1:-}" name work recipient rc=0
  need_host "${host}"
  case "${host}" in
    gateway | media | apps | personal) ;;
    *) die "${host} keeps no backup to copy off the box." ;;
  esac
  need_running "${host}"
  name="$(box "${host}")"
  work="$(mktemp)"
  if [[ "${2:-}" == --off ]]; then
    printf 'BACKUP_OFFBOX_REMOTE=%s\nBACKUP_AGE_RECIPIENT=%s\n' \
      "$(fixture "${host}" BACKUP_OFFBOX_REMOTE)" "$(fixture "${host}" BACKUP_AGE_RECIPIENT)" >"${work}"
    write_env "${host}" 0 "${work}" || rc=1
    rm -f -- "${work}"
    podman exec "${name}" sh -c "rclone config delete offbox >/dev/null 2>&1
      rm -f ${OFFBOX_KEY}
      ! mountpoint -q ${OFFBOX} || umount ${OFFBOX}" || rc=1
    (( rc == 0 )) || die "Could not take ${name}'s stand-in remote away."
    echo "${name}'s .env has its fixture's BACKUP_OFFBOX_REMOTE and BACKUP_AGE_RECIPIENT again. The stand-in remote, its copies and the key pair are gone."
    return 0
  fi
  [[ -z "${2:-}" ]] || { rm -f -- "${work}"; die "Unknown option for offbox: $2"; }
  recipient="$(podman exec "${name}" sh -ec "
    keygen=/usr/local/bin/age-keygen
    [ -x \"\${keygen}\" ] || { echo 'The box image has no age-keygen: tests/sandbox.sh build, then make the box again.' >&2; exit 1; }
    mountpoint -q ${OFFBOX} || { mkdir -p ${OFFBOX} && mount -t tmpfs -o mode=0700,size=2g estate-sandbox-offbox ${OFFBOX}; }
    mkdir -p ${OFFBOX}/${host}
    chattr +a ${OFFBOX}/${host}
    (umask 077 && mkdir -p /root/.config/rclone && touch /root/.config/rclone/rclone.conf)
    rclone config create offbox local >/dev/null
    [ -s ${OFFBOX_KEY} ] || (umask 077 && \"\${keygen}\" -o ${OFFBOX_KEY} 2>/dev/null)
    \"\${keygen}\" -y ${OFFBOX_KEY}")" || rc=1
  if (( rc == 0 )) && [[ "${recipient}" =~ ^age1pq1[0-9a-z]+$ ]]; then
    printf 'BACKUP_OFFBOX_REMOTE=offbox:%s/%s\nBACKUP_AGE_RECIPIENT=%s\n' "${OFFBOX}" "${host}" "${recipient}" >"${work}"
    write_env "${host}" 0 "${work}" || rc=1
  else
    rc=1
  fi
  rm -f -- "${work}"
  (( rc == 0 )) || die "Could not give ${name} its stand-in remote."
  echo "${name} has a remote that takes copies and refuses to delete them, offbox:${OFFBOX}/${host}, and a key pair, the private half at ${OFFBOX_KEY} in the box. Its .env names both."
  echo "Push and read back with: tests/sandbox.sh run ${host} make backup-push, then make backup-verify."
  echo "The copies go when the box stops. The key pair and the remote stay, so offbox again after up gives the same recipient a fresh remote."
}

main() {
  local cmd="${1:-}"
  case "${cmd}" in
    "" | -h | --help | help) usage; exit 0 ;;
  esac
  shift
  command -v podman >/dev/null || die "Podman is not installed here."
  [[ "$(id -u)" -eq 0 ]] || die "Run it as root (sudo tests/sandbox.sh ${cmd} $*): a box is a privileged container of root's Podman."
  case "${cmd}" in
    build) cmd_build "$@" ;;
    up) cmd_up "$@" ;;
    sync) cmd_sync "$@" ;;
    run) cmd_run "$@" ;;
    shell) cmd_shell "$@" ;;
    pull) cmd_pull "$@" ;;
    snapshot) cmd_snapshot "$@" ;;
    restore) cmd_restore "$@" ;;
    forget) cmd_forget "$@" ;;
    ls) cmd_ls ;;
    down) cmd_down "$@" ;;
    rm) cmd_rm "$@" ;;
    check) cmd_check "$@" ;;
    fresh) cmd_fresh "$@" ;;
    link) cmd_link "$@" ;;
    serve) cmd_serve "$@" ;;
    offbox) cmd_offbox "$@" ;;
    *) echo "Unknown command: ${cmd}" >&2; usage >&2; exit 2 ;;
  esac
}

main "$@"
