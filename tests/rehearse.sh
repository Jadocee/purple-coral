#!/usr/bin/env bash
# The apps or the personal VM's whole install, rehearsed in a sandbox box as
# gateway/scripts/vm-install.sh drives it from the Pi, with the images pulled,
# built and run. It needs root, the box's image (tests/sandbox.sh build), about
# 12 GB of disk and the internet. docs/sandbox.md, "Rehearsing a VM's install".
#
#   tests/rehearse.sh apps|personal           the whole of it, from a VM just
#                                             made to its optional apps
#   tests/rehearse.sh apps|personal PART...   parts of it, in this order
#
# The parts, each of which leaves the box for the next:
#
#   new            a copy of the tree, the box and the world outside it (removes the
#                  box the VM has)
#   moved          the tree's copy made again, for the VM's checkout to move to
#   disk           a blank data disk for the box, as proxmox-vm.sh gives it
#   install        the checkout, make env-import, the operator's values and
#                  make setup, then Proxmox's firewall and make smoke
#   env            the first three of those alone
#   setup          setup alone, as the tree's vm-install.sh runs it
#   validate, drill
#                  make validate, and make drill
#   again          make setup a second time, and what it changed
#   stopped REV    the checkout at REV and make setup there, which is to stop at
#                  validate, as an earlier install did. REV is this
#                  repository's
#   smoke          Proxmox's firewall and make smoke alone
#   reboot         every unit started at once with the data disk's caches
#                  empty, as after a boot of the VM, and how long each took
#   profiles LIST  the optional apps LIST names, set on the Pi as an operator
#                  sets them, then make setup and make smoke
#   put KEY=VALUE...
#                  the operator's own lines in the VM's .env
#   household      personal: the ledger set up on empty budgets, its mirror,
#                  rent and bills on, then make reload
#   up             personal: Up's feed with Up refused, then off again
#   toggle NAME    personal: circle, nutrition or places off, then on
#   inbox          personal: make inbox with a Google project that does not
#                  exist, Google's own hosts refused from here on
#   broken         apps: BentoPDF's image gone and npm refused, setup, then
#                  npm back and setup
#   sign-in WHO APPS
#                  WHO signs in to each of APPS, of actual ghostfolio wallos
#                  linkding opengym nametag dawarich, comma-separated
#   run NAME CMD...
#                  CMD in the VM's directory, driven as the install drives it
#   refuse HOST    a host that drops every connection from here on, or none
#   gateway MODE   up, no-authentik or absent: what of the Pi answers the VM
#   state          a line for each thing a second run must leave alone
#   inside ARGS... tests/rehearse/inside.sh in the box, as root
#   rm             the box, its volumes and its data disk
#
# What each part printed is in logs/ under the rehearsal's folder, with one line
# for each in summary.tsv. The tree itself is read once and never written.
#
#   REHEARSAL_DIR      its folder (/var/tmp/estate-rehearsal)
#   REHEARSAL_CA       a bundle holding the authority of a proxy on this
#                      machine's way out, which the box is to trust as well
#   REHEARSAL_SLOW=1   the data disk at a hard disk's pace, as the VM's is
#   REHEARSAL_SQUEEZE=1  the data disk on a compressed file system, which takes
#                      half the room
#   REHEARSAL_DISK, REHEARSAL_MEMORY, REHEARSAL_CORES  the disk's size, the
#                      box's MiB and its processors, the VM's own by default
#   REHEARSAL_FREE     what a step leaves free of this machine's disk, in MB,
#                      or it is stopped (3000)
#   REHEARSAL_PATCHES  patches to the copy, by path: a fix not in the tree yet,
#                      or a fault planted
#   REHEARSAL_STOPPED  a revision whose install goes first and stops half way
set -uo pipefail
TREE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HERE="${TREE}/tests/rehearse"
W="${REHEARSAL_DIR:-/var/tmp/estate-rehearsal}"
usage() { sed -n '2,/^[^#]/p' "$0" | sed '$d' | sed 's/^# \?//'; exit 2; }
[[ $# -ge 1 ]] || usage
VM="$1"
shift
case "${VM}" in apps | personal) ;; *) usage ;; esac
[[ ${EUID} -eq 0 ]] || { echo "A box is root's Podman's: sudo $0 ${VM}" >&2; exit 1; }
[[ $# -gt 0 ]] || set -- everything
T="${W}/${VM}"
LOGS="${T}/logs"
R=/var/lib/containers/rehearsal
# A set of boxes of its own, so that it meets no other of the same VM.
export ESTATE_SB="${ESTATE_SB:-estate-rehearsal}"
BOX="${ESTATE_SB}-${VM}"
ACCOUNT=estate
CHECKOUT=/opt/selfhost
CA="${REHEARSAL_CA:-/etc/ssl/certs/ca-certificates.crt}"
# What a step leaves free of the machine's disk, in megabytes, or it is
# stopped (watch.py).
export REHEARSAL_FREE="${REHEARSAL_FREE:-3000}"
mkdir -p "${T}" "${LOGS}"

say() { printf '\n== %s\n' "$*"; }
die() { echo "$*" >&2; exit 1; }
sandbox() { "${T}/tree/tests/sandbox.sh" "$@"; }
inside() { podman exec -i "${BOX}" "${R}/inside.sh" "$@"; }
# As the Pi, whose terminal it has.
pi() { podman exec -i "${BOX}" "${R}/inside.sh" pi "$@"; }
# As vm-install.sh's own, whose first argument names the VM.
vm_ssh() {
  local quiet=()
  shift
  [[ "${1:-}" != -n ]] || { quiet=(-n); shift; }
  pi ssh "${quiet[@]}" -o ConnectTimeout=10 -o BatchMode=yes "${ACCOUNT}@${ADDRESS}" "$@"
}

number() { find "${LOGS}" -maxdepth 1 -name '[0-9][0-9]-*.log' | wc -l; }
# One step, on a terminal, its log and its time.
#   step NAME SECONDS CMD...
step() {
  local name="$1" limit="$2" log rc began=${SECONDS}
  shift 2
  log="${LOGS}/$(printf '%02d' "$(($(number) + 1))")-${name}.log"
  python3 -I "${HERE}/watch.py" "${log}" "${limit}" "${ANSWERS[@]}" -- "$@"
  rc=$?
  printf '%s\t%s\texit %s\t%s s\t%s\n' "$(date +%H:%M:%S)" "$(basename "${log}" .log)" "${rc}" "$((SECONDS - began))" "$(memory)" | tee -a "${LOGS}/summary.tsv"
  if (( rc == 125 )) && grep -q '\[watch\] stopped: .* of disk left' "${log}.timed"; then
    # Whatever the box still pulls or builds ends with its way out.
    relay_stop
    die "The machine has too little disk left, so the rehearsal stops here: ${log}"
  fi
  return "${rc}"
}
ANSWERS=()
drive() {
  local name="$1" limit="$2"
  shift 2
  step "${name}" "${limit}" podman exec -it "${BOX}" "${R}/inside.sh" pi \
    python3 -I "${R}/pi/vm-drive.py" "${ACCOUNT}@${ADDRESS}" "${CHECKOUT}/${VM}" env FROM_PI=1 "$@"
}

# --- the tree, and what an install from the Pi leaves in each .env ----------

# files FROM TO: every file git tracks in FROM and every new one, into TO.
files() {
  (cd "$1" && git ls-files -co --exclude-standard -z |
    while IFS= read -r -d '' f; do [[ ! -e "${f}" && ! -L "${f}" ]] || printf '%s\0' "${f}"; done |
    xargs -0 cp -a --parents -t "$2")
}
# TREE's files in T/tree, committed over whatever that held, so that a VM's
# checkout can move from the one to the other as it does behind a git pull.
tree() {
  local p
  say "a copy of ${TREE}"
  mkdir -p "${T}/tree"
  find "${T}/tree" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
  files "${TREE}" "${T}/tree" || die "could not copy ${TREE}"
  git -C "${TREE}" log -1 --format='%H %s' >"${T}/tree.rev" 2>/dev/null || true
  # A fix tried before the tree has it: each patch named, by git's paths.
  for p in ${REHEARSAL_PATCHES:-}; do
    (cd "${T}/tree" && git apply --unsafe-paths --directory= "${p}") || die "${p} does not apply to ${TREE}"
    echo "with ${p##*/}"
  done
  # A machine whose kernel has no IPv6 stops the apps VM's host step at its
  # check for it. The rehearsal goes on, and the three nginx images that
  # listen there are given a configuration without it (no_ipv6).
  if [[ ! -d /proc/sys/net/ipv6 && "${VM}" == apps ]]; then
    grep -qF 'if [[ ! -d /proc/sys/net/ipv6 ]]; then' "${T}/tree/apps/scripts/host-prep.sh" || die "apps/scripts/host-prep.sh checks for IPv6 some other way now"
    sed -i 's#^if \[\[ ! -d /proc/sys/net/ipv6 \]\]; then#if false; then \# the rehearsal: this kernel has no IPv6#' "${T}/tree/apps/scripts/host-prep.sh"
  fi
  # A box with no PID controller (cgroup v1) has the limit taken off each unit
  # by tests/sandbox, and a container run once would still stop at its own.
  if ! grep -qsw pids /sys/fs/cgroup/cgroup.controllers; then
    grep -qF 'args += ["--pids-limit"' "${T}/tree/tools/quadlet.py" || die "tools/quadlet.py gives a run its PID limit some other way now"
    sed -i 's/args += \["--pids-limit", .*/pass  # the rehearsal: this machine has no PID controller/' "${T}/tree/tools/quadlet.py"
  fi
  [[ -e "${T}/tree/.git" ]] || git init -q -b main "${T}/tree"
  (cd "${T}/tree" && git add -A &&
    git -c user.name=rehearsal -c user.email=rehearsal@estate.test commit -q --allow-empty -m "the tree rehearsed") || die "could not commit the copy"
}
# The Pi's .env with every secret it holds, and the VM's, as an install leaves
# them. Made once for a box, since a Pi keeps its own: its scripts move alone.
installs() {
  if [[ -e "${T}/installs/gateway-vms/gateway/.env" ]]; then
    local d="${T}/installs/gateway-vms"
    cp -a "${d}/gateway/.env" "${T}/pi.env"
    find "${d}" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    files "${T}/tree" "${d}"
    cp -a "${T}/pi.env" "${d}/gateway/.env"
    return 0
  fi
  "${T}/tree/tests/install-env.sh" "${T}/installs" >"${LOGS}/install-env.log" 2>&1 || die "tests/install-env.sh failed: ${LOGS}/install-env.log"
}
moved() {
  tree
  installs
  into_box
}

value() { sed -n "s/^$1=//p" "${T}/installs/$2/.env" | tail -n 1; }

# --- the machine's side of the way out ---------------------------------------

socket_dir() { podman volume inspect -f '{{.Mountpoint}}' "${BOX}-containers"; }
relay() {
  local at
  at="$(socket_dir)/rehearsal"
  if [[ -e "${T}/relay.pid" ]] && kill -0 "$(<"${T}/relay.pid")" 2>/dev/null; then
    [[ -S "${at}/way-out.sock" ]] && return 0
    kill "$(<"${T}/relay.pid")"
  fi
  # A unix socket's path is held to 108 bytes, so it is opened from its
  # directory.
  (cd "${at}" && exec setsid python3 -I "${HERE}/relay.py" way-out.sock "${LOGS}/way-out.log" "${REHEARSAL_CONNECTIONS:-8}" >"${T}/relay.out" 2>&1 </dev/null) &
  echo $! >"${T}/relay.pid"
  for _ in $(seq 50); do [[ -S "${at}/way-out.sock" ]] && return 0; sleep 0.1; done
  die "the relay did not start: ${T}/relay.out"
}
relay_stop() {
  [[ -e "${T}/relay.pid" ]] || return 0
  kill "$(<"${T}/relay.pid")" 2>/dev/null
  rm -f "${T}/relay.pid"
}

# --- the box -----------------------------------------------------------------

certificates() {
  local d="${T}/ca"
  [[ -e "${d}/world.crt" ]] && return 0
  mkdir -p "${d}"
  (umask 077
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 -keyout "${d}/ca.key" -out "${d}/ca.crt" \
      -subj "/CN=The rehearsal's authority" -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign
    openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "${d}/world.key" -out "${d}/world.csr" -subj "/CN=${DOMAIN}"
    openssl x509 -req -in "${d}/world.csr" -CA "${d}/ca.crt" -CAkey "${d}/ca.key" -days 30 -out "${d}/world.crt" \
      -extfile <(printf 'subjectAltName=DNS:%s,DNS:*.%s,IP:1.1.1.1\nextendedKeyUsage=serverAuth\n' "${DOMAIN}" "${DOMAIN}")
    openssl genrsa -out "${d}/sign-in.key" 2048
  ) >"${T}/ca.log" 2>&1 || die "openssl made no certificate: ${T}/ca.log"
}
# The harness's own files in the box, and the clients the Pi's Authentik
# would have.
into_box() {
  local d
  d="$(socket_dir)/rehearsal"
  cp "${HERE}/inside.sh" "${HERE}/reboot.sh" "${HERE}/lan.py" "${T}/tree/gateway/scripts/proxmox-vm.sh" "${d}/"
  chmod 0755 "${d}/inside.sh"
  cp "${HERE}/sign-in.py" "${T}/tree/gateway/scripts/vm-drive.py" "${d}/pi/"
  cp "${T}/ca/world.crt" "${T}/ca/world.key" "${T}/ca/sign-in.key" "${d}/"
  (umask 077; python3 -I "${HERE}/clients.py" "${T}/tree/gateway/config/static/authentik/blueprints/access.yaml" \
    "${T}/installs/gateway-vms/gateway/.env" "${DOMAIN}" >"${d}/clients.json") || die "the gateway's clients were not read"
}

new() {
  local d
  remove >/dev/null 2>&1
  rm -rf "${T:?}/tree" "${T:?}/installs" "${T:?}/nginx" "${T:?}/nginx.list"
  tree
  installs
  about
  say "the ${VM} VM's box"
  certificates
  printf 'LAN_IF=%s\n' "$(value LAN_IF "${VM}/${VM}")" >"${T}/nic.env"
  sandbox up "${VM}" --isolated --env "${T}/nic.env" || die "the box did not come up"
  size
  d="$(socket_dir)/rehearsal"
  mkdir -p "${d}/pi"
  chmod 0755 "$(dirname "${d}")" "${d}"
  chmod 0700 "${d}/pi"
  into_box
  cat "${CA}" "${T}/ca/ca.crt" >"${d}/extra-roots.pem"
  cat >"${d}/world.env" <<WORLD
DOMAIN=${DOMAIN}
PI=${PI}
VM=${ADDRESS}
PREFIX=$(value LAN_SUBNET gateway-vms/gateway)
NIC=$(value LAN_IF "${VM}/${VM}")
VMNAME=${VM}
ACCOUNT=${ACCOUNT}
WORLD
  relay
  inside prepare || die "the box could not be prepared"
  podman exec "${BOX}" find "${CHECKOUT}" -mindepth 1 -delete
  no_ipv6
}

# The box held to what proxmox-vm.sh gives the VM, less what a kernel of its
# own would take, so that a stack too big for it fails here as well.
size() {
  local cores memory
  read -r cores memory < <(sed -nE "s/^  ${VM}\) cores=([0-9]+) memory=([0-9]+) .*/\1 \2/p" "${T}/tree/gateway/scripts/proxmox-vm.sh")
  [[ -n "${memory:-}" ]] || { echo "note  proxmox-vm.sh gives the VM's size some other way now, so the box has the machine's"; return 0; }
  memory=$(( ${REHEARSAL_MEMORY:-${memory}} - 150 ))
  # The cores by name as well, as a program that counts them starts as many
  # threads: Podman's copy of an image, for one.
  if podman update --memory "${memory}m" --cpus "${cores}" --cpuset-cpus "${REHEARSAL_CORES:-$(( $(nproc) - cores ))-$(( $(nproc) - 1 ))}" "${BOX}" >/dev/null 2>&1; then
    echo "The box has ${cores} cores and ${memory} MiB, the VM's but for its kernel's."
  else
    echo "note  this machine cannot hold the box to the VM's ${cores} cores and ${memory} MiB"
  fi
}
# What the box's programs take now, and the most it had with its files' cache.
memory() {
  local at
  at="/sys/fs/cgroup/memory$(podman inspect "${BOX}" --format '{{.State.CgroupPath}}')"
  [[ -r "${at}/memory.stat" ]] || return 0
  echo "memory: $(( $(sed -n 's/^total_rss //p' "${at}/memory.stat") >> 20 )) MiB in programs now, $(( $(<"${at}/memory.max_usage_in_bytes") >> 20 )) MiB at most with files' cache, of $(( $(<"${at}/memory.limit_in_bytes") >> 20 )), $(sed -n 's/^oom_kill //p' "${at}/memory.oom_control") killed for want of it"
}

# The harness's own files again, in a box made before they changed.
world() {
  into_box
  podman exec "${BOX}" systemctl restart rehearsal-lan.service
  relay
}

# BentoPDF's, IT-Tools' and PrivateBin's nginx listen on IPv6 as well, and
# stop at start on a kernel without it. Each unit is given its image's own
# configuration less that line, by a drop-in of the box's alone, so the image
# is the one the VM runs.
no_ipv6() {
  local d name path file
  [[ ! -d /proc/sys/net/ipv6 && "${VM}" == apps ]] || return 0
  d="$(socket_dir)/rehearsal"
  if [[ ! -e "${T}/nginx.list" ]]; then
    mkdir -p "${T}/nginx"
    python3 -I "${HERE}/no-ipv6.py" "${T}/tree" "${CA}" "${T}/nginx" >"${T}/nginx.part" && mv "${T}/nginx.part" "${T}/nginx.list" ||
      { echo "note  the nginx images' configuration was not read, so BentoPDF, IT-Tools and PrivateBin will not start here"; return 0; }
  fi
  while read -r name path file; do
    install -m 0644 "${T}/nginx/${file}" "${d}/${file}"
    podman exec -i "${BOX}" sh -c "mkdir -p /etc/containers/systemd/users/apps-${name}.container.d &&
      printf '[Container]\nVolume=%s:%s:ro\n' ${R}/${file} ${path} >/etc/containers/systemd/users/apps-${name}.container.d/95-${file}" </dev/null
  done <"${T}/nginx.list"
  echo "BentoPDF, IT-Tools and PrivateBin run without their IPv6 listens, by a drop-in of the box's: this kernel has none."
}

remove() {
  relay_stop
  [[ -x "${T}/tree/tests/sandbox.sh" ]] && sandbox rm "${VM}"
  if [[ -e "${T}/disk.loop" ]]; then losetup -d "$(<"${T}/disk.loop")" 2>/dev/null; rm -f "${T}/disk.loop"; fi
  # The loop device lets go of its file a moment after it is told to.
  for _ in {1..20}; do mountpoint -q "${T}/hdd" && ! umount "${T}/hdd" 2>/dev/null && sleep 0.5 || break; done
  for _ in {1..20}; do mountpoint -q "${T}/small" && ! umount "${T}/small" 2>/dev/null && sleep 0.5 || break; done
  rm -f "${T}/disk.img" "${T}/small.img"
}
# Debian's own packages in the box, by the box's way out.
box_apt() {
  relay
  podman exec "${BOX}" sh -c 'unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$@"' sh "$@" >>"${T}/apt.log" 2>&1
}

disk() {
  local dev file
  say "a blank data disk of ${REHEARSAL_DISK:-64G}, sparse${REHEARSAL_SLOW:+, as slow as the HDD the VM has it on}"
  file="${T}/disk.img"
  # The images and their copies take 12 GB, which a compressed file system
  # holds in less than half. The box makes it, as this machine may not have
  # the tool.
  if [[ -n "${REHEARSAL_SQUEEZE:-}" ]]; then
    dev="$(socket_dir)/rehearsal/small.img"
    truncate -s 60G "${dev}"
    { box_apt btrfs-progs && podman exec "${BOX}" mkfs.btrfs -q -m single "${R}/small.img"; } || die "the box made no compressed file system: ${T}/apt.log"
    mv "${dev}" "${T}/small.img"
    mkdir -p "${T}/small"
    mount -o loop,noatime,compress-force=zstd:1 "${T}/small.img" "${T}/small" || die "the compressed file system does not mount here"
    file="${T}/small/disk.img"
  fi
  truncate -s "${REHEARSAL_DISK:-64G}" "${file}"
  if [[ -n "${REHEARSAL_SLOW:-}" ]]; then
    mkdir -p "${T}/hdd"
    gcc -O2 -o "${T}/hdd.bin" "${HERE}/hdd.c" -lm || die "gcc did not build the slow disk"
    setsid "${T}/hdd.bin" "${file}" "${T}/hdd" >"${T}/hdd.log" 2>&1 </dev/null &
    for _ in {1..50}; do [[ -e "${T}/hdd/disk" ]] && break; sleep 0.1; done
    file="${T}/hdd/disk"
  fi
  dev="$(losetup -f)"
  losetup -P "${dev}" "${file}" || die "losetup could not attach the disk"
  echo "${dev}" >"${T}/disk.loop"
  # Debian's cloud image has sfdisk, which the sandbox's does not.
  podman exec "${BOX}" sh -c 'command -v sfdisk >/dev/null' || box_apt fdisk || die "the box has no sfdisk, and apt gave it none: ${T}/apt.log"
  inside disk "${dev}"
}

# --- what vm-install.sh does to a VM -----------------------------------------

origin() {
  local rev="$1" d
  d="$(socket_dir)/rehearsal"
  if [[ ! -d "${d}/origin.git" ]]; then
    git init -q --bare -b main "${d}/origin.git"
    git -C "${d}/origin.git" config uploadpack.allowFilter true
    git -C "${d}/origin.git" config uploadpack.allowAnySHA1InWant true
  fi
  # git refuses a repository of another account's.
  chown -R root: "${d}/origin.git"
  git -C "${T}/tree" -c push.negotiate=false push -q "${d}/origin.git" "${rev}:refs/heads/main" || die "could not push to the box's origin"
  podman exec "${BOX}" chown -R "${ACCOUNT}:" "${R}/origin.git"
}
origin_url() { echo "file://${R}/origin.git"; }

# /opt/selfhost, made the operator's as vm-install.sh makes it on a new VM.
make_checkout() {
  pi sh -c "cat ${R}/pi/password | ssh -o BatchMode=yes ${ACCOUNT}@${ADDRESS} \"sudo -S -p '' install -d -o ${ACCOUNT} -g ${ACCOUNT} ${CHECKOUT}\""
}
checkout() {
  local rev="$1" now moved
  vm_ssh "${VM}" -n test -d "${CHECKOUT}/.git" ||
    vm_ssh "${VM}" -n "[ -w ${CHECKOUT} ] || { echo no; exit 1; }" >/dev/null 2>&1 || make_checkout || return 1
  vm_ssh "${VM}" -n test -d "${CHECKOUT}/.git" ||
    vm_ssh "${VM}" -n "git clone -q --filter=blob:none --sparse --branch main $(origin_url) ${CHECKOUT}" || return 1
  vm_ssh "${VM}" -n "git -C ${CHECKOUT} sparse-checkout set ${VM} tools" || return 1
  now="$(vm_ssh "${VM}" -n git -C "${CHECKOUT}" rev-parse HEAD)" || return 1
  if [[ "${now}" != "${rev}" ]]; then
    moved="$(vm_ssh "${VM}" -n "git -C ${CHECKOUT} fetch -q origin && git -C ${CHECKOUT} -c advice.diverging=false merge -q --ff-only ${rev} && git -C ${CHECKOUT} rev-parse HEAD")" || return 1
    echo "Its checkout moved from ${now:0:12} to the Pi's ${moved:0:12}."
  fi
}

# The Pi's values, then the operator's, by the tree's own vm_put.
values() {
  local gateway="${T}/installs/gateway-vms/gateway"
  (cd "${gateway}" && python3 -I ../tools/vm-env.py export "${VM}") |
    vm_ssh "${VM}" "cd ${CHECKOUT}/${VM} && make -s env-import" || return 1
  [[ "${VM}" == apps ]] || return 0
  # shellcheck disable=SC1090
  source <(sed -n '/^vm_put() {/,/^}/p' "${T}/tree/gateway/scripts/vm-install.sh")
  SEARXNG_CONTACT_URL="$(value SEARXNG_CONTACT_URL apps/apps)" OMADA_DEVICES="${OMADA_DEVICES:-}" vm_put apps SEARXNG_CONTACT_URL OMADA_DEVICES
}

both() { "$@" 2>&1 | tee "${LOGS}/$(printf '%02d' "$(($(number) + 1))")-$1.log"; return "${PIPESTATUS[0]}"; }

env_step() {
  local head
  head="$(git -C "${T}/tree" rev-parse HEAD)"
  say "its checkout, then the Pi's values and the operator's in its .env"
  relay
  origin "${head}"
  both checkout "${head}" || die "the checkout failed"
  both values || die "make env-import failed"
}
# Setup as the tree's vm-install.sh runs it. One whose vm-install.sh reads
# setup's exit runs it past make, which would make every failure a 2, and
# there 3 is a run that went on past a step, with a line for each left behind.
vm_setup() {
  local name="$1" rc=0
  LEFT=""
  relay
  if ! grep -q '^vm_setup() {' "${T}/tree/gateway/scripts/vm-install.sh"; then
    drive "${name}" 7200 make setup
    return
  fi
  drive "${name}" 7200 ./scripts/setup.sh || rc=$?
  (( rc == 3 )) || return "${rc}"
  LEFT="$(vm_ssh "${VM}" -n head -c 4000 "${CHECKOUT}/${VM}/.setup-left" 2>/dev/null)"
  [[ -n "${LEFT}" ]] || { echo "It exited 3 and left no line in .setup-left, which vm-install.sh takes as a stop."; return 3; }
  printf 'It went on without these, which vm-install.sh names at its end:\n%s\n' "${LEFT}"
}
setup() {
  say "setup"
  vm_setup setup
}
smoke() {
  say "Proxmox's firewall around the VM, then make smoke"
  relay
  inside pve on
  drive smoke 1800 make smoke
}
install_vm() {
  env_step
  setup || return 1
  smoke
}

again() {
  say "setup, a second time"
  inside state >"${T}/state.before"
  vm_setup setup-again
  local rc=$?
  inside state >"${T}/state.after"
  if diff "${T}/state.before" "${T}/state.after" >"${LOGS}/$(printf '%02d' "$(number)")-changed.diff"; then
    echo "It changed nothing."
  else
    echo "It changed: ${LOGS}/$(printf '%02d' "$(number)")-changed.diff"
  fi
  return "${rc}"
}

# The state an install left that stopped at validate, on the tree before.
stopped() {
  local old="$1" head
  head="$(git -C "${T}/tree" rev-parse HEAD)"
  say "an install of ${old} that stopped at validate"
  relay
  rm -rf "${T:?}/old"
  mkdir -p "${T}/old"
  git -C "${TREE}" archive "${old}" | tar -x -C "${T}/old" || die "no ${old} in ${TREE}"
  # The old tree, then the new one after it, so the checkout can move.
  git -C "${T}/tree" branch -q -f was-new "${head}"
  (cd "${T}/tree" && old_tree="$(GIT_WORK_TREE="${T}/old" GIT_INDEX_FILE="${T}/old.index" git add -A && GIT_INDEX_FILE="${T}/old.index" git write-tree)" &&
    first="$(git -c user.name=rehearsal -c user.email=rehearsal@estate.test commit-tree -m "the tree before" "${old_tree}")" &&
    second="$(git -c user.name=rehearsal -c user.email=rehearsal@estate.test commit-tree -p "${first}" -m "the tree rehearsed" "${head}^{tree}")" &&
    echo "${first}" >"${T}/old.rev" && git reset -q --soft "${second}") || die "could not put the old tree before the new"
  rm -rf "$(socket_dir)/rehearsal/origin.git"
  podman exec "${BOX}" find "${CHECKOUT}" -mindepth 1 -delete
  origin "$(<"${T}/old.rev")"
  both checkout "$(<"${T}/old.rev")" || die "the old checkout failed"
  (cd "${T}/installs/gateway-vms/gateway" && sed 's/^BACKUP_AGE_RECIPIENT=.*/BACKUP_AGE_RECIPIENT=/' .env >"${T}/pi-before.env")
  both values_before || die "the old make env-import failed"
  if grep -q '^vm_setup() {' "${T}/old/gateway/scripts/vm-install.sh"; then drive setup-before 1800 ./scripts/setup.sh
  else drive setup-before 1800 make setup; fi
}
values_before() {
  local gateway="${T}/old-pi"
  rm -rf "${gateway:?}"
  mkdir -p "${gateway}"
  cp -a "${T}/old/." "${gateway}/"
  (umask 077; cat "${T}/pi-before.env" >"${gateway}/gateway/.env")
  (cd "${gateway}/gateway" && python3 -I ../tools/vm-env.py export "${VM}") |
    vm_ssh "${VM}" "cd ${CHECKOUT}/${VM} && make -s env-import"
}

# The optional apps an operator chooses. The list is the VM's own once it has
# one, and the Pi's a copy, so it is set in both as the pages say.
profiles() {
  local key=APPS_PROFILES env="${T}/installs/gateway-vms/gateway/.env"
  [[ "${VM}" == apps ]] || key=PERSONAL_PROFILES
  say "${key}=$1 on the Pi and COMPOSE_PROFILES on the VM, then the install again"
  sed -i "s/^${key}=.*/${key}=$1/" "${env}"
  relay
  vm_ssh "${VM}" -n "sed -i 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=$1/' ${CHECKOUT}/${VM}/.env" || die "could not set COMPOSE_PROFILES"
  [[ ",$1," != *,omada,* ]] || export OMADA_DEVICES="${OMADA_DEVICES:-192.168.0.4,192.168.0.5}"
  both values || die "make env-import failed"
  vm_setup "setup-${1//,/-}" || return 1
  drive "smoke-${1//,/-}" 1800 make smoke
}

# Lines of the VM's .env as the operator's editor would change them.
put() {
  local line
  for line in "$@"; do
    printf 's|^%s=.*|%s|\n' "${line%%=*}" "$(sed 's/[\\&|]/\\&/g' <<<"${line}")"
  done | vm_ssh "${VM}" "sed -i -f /dev/stdin ${CHECKOUT}/${VM}/.env" || die "the VM's .env was not changed"
  for line in "$@"; do
    vm_ssh "${VM}" -n "grep -qxF -- '${line//\'/}' ${CHECKOUT}/${VM}/.env" || die "the VM's .env has no line ${line%%=*}"
  done
  echo "Set in the VM's .env: ${*%%=*}"
}

# Inbox Zero, with a Google project that does not exist and Google itself out
# of reach, so its own part starts and nothing is asked of anyone.
inbox() {
  local host key
  for host in oauth2.googleapis.com pubsub.googleapis.com gmail.googleapis.com accounts.google.com www.googleapis.com openidconnect.googleapis.com; do
    refuse "${host}"
  done
  key="$(openssl genrsa 2048 2>/dev/null | python3 -Ic 'import base64, json, sys
print(base64.b64encode(json.dumps({"type": "service_account", "project_id": "rehearsal-project", "private_key_id": "rehearsal", "private_key": sys.stdin.read(),
    "client_email": "inbox-zero-relay@rehearsal-project.iam.gserviceaccount.com", "client_id": "1", "token_uri": "https://oauth2.googleapis.com/token"}).encode()).decode())')"
  cat <<VALUES | vm_ssh "${VM}" "umask 077; cat >${CHECKOUT}/personal/inbox-zero-pubsub.env" || die "the VM did not take the file"
INBOX_ZERO_ALLOWED_EMAILS=alice@${DOMAIN},bob@${DOMAIN}
INBOX_ZERO_GOOGLE_CLIENT_ID=rehearsal.apps.googleusercontent.com
INBOX_ZERO_GOOGLE_CLIENT_SECRET=rehearsal
INBOX_ZERO_PUBSUB_TOPIC=projects/rehearsal-project/topics/inbox-zero-gmail
INBOX_ZERO_PUBSUB_SUBSCRIPTION=projects/rehearsal-project/subscriptions/inbox-zero-relay
INBOX_ZERO_PUBSUB_KEY=${key}
INBOX_ZERO_LLM_PROVIDER=ollama
VALUES
  relay
  drive inbox 7200 make inbox FROM=inbox-zero-pubsub.env
}

# The household ledger as docs/06-household.md sets it up, on budgets that
# hold nothing, with its mirror, rent book and bills. Both partners have
# signed in to Actual before.
household() {
  put HOUSEHOLD_SINCE=2026-12-01 HOUSEHOLD_SPLIT=60 HOUSEHOLD_A_NAME=Alice HOUSEHOLD_A_USER=alice "HOUSEHOLD_A_BUDGET=Alice personal" \
    "HOUSEHOLD_A_ACCOUNTS=Everyday,Credit card" "HOUSEHOLD_A_SETTLE_MATCH=IOU SETTLE" HOUSEHOLD_B_NAME=Bob HOUSEHOLD_B_USER=bob \
    "HOUSEHOLD_B_BUDGET=Bob personal" HOUSEHOLD_B_ACCOUNTS=Everyday "HOUSEHOLD_B_SETTLE_MATCH=IOU SETTLE"
  relay
  drive household 1800 make household &&
    drive household-check 600 make household-check &&
    drive mirror-dry 600 make mirror DRY_RUN=1 &&
    drive mirror 600 make mirror &&
    drive settle 600 make settle || return 1
  put HOUSEHOLD_MIRROR=true HOUSEHOLD_BILLS=true HOUSEHOLD_RENT=true HOUSEHOLD_RENT_BUDGET=A HOUSEHOLD_RENT_REFERENCE=RENT4711 \
    "HOUSEHOLD_RENT_STATEMENT=$(date -d 'last monday' +%F)" HOUSEHOLD_RENT_OWING=455.00 HOUSEHOLD_RENT_WEEKLY=455.00 \
    "COMPOSE_PROFILES=$(vm_ssh "${VM}" -n "sed -n 's/^COMPOSE_PROFILES=//p' ${CHECKOUT}/${VM}/.env"),bills"
  drive reload 3600 make reload &&
    drive bills 600 make bills &&
    drive rent 600 make rent &&
    drive bills-calendar 600 make bills-calendar
}
# Up's feed as far as it goes with no bank: Up refused first, so that no
# token ever leaves the box, then the feed's failure and the mirror past it.
up() {
  refuse api.up.com.au
  put HOUSEHOLD_UP=true HOUSEHOLD_A_UP_TOKEN=up:yeah:rehearsal HOUSEHOLD_A_UP_ACCOUNTS=Spending=Everyday "HOUSEHOLD_A_UP_SINCE=$(date -d '-7 days' +%F)"
  relay
  drive up-household 1800 make household
  drive up-feeds 600 make feeds DRY_RUN=1
  drive up-mirror 600 make mirror
  put HOUSEHOLD_UP=false HOUSEHOLD_A_UP_TOKEN= HOUSEHOLD_A_UP_ACCOUNTS= HOUSEHOLD_A_UP_SINCE=
  refuse none
}
# Every unit started at once from a disk whose files nothing holds in memory.
reboot() {
  into_box
  step reboot 1800 podman exec -i "${BOX}" bash "${R}/reboot.sh" "${VM}"
}
# An optional app off and on again by its own target.
toggle() {
  relay
  drive "$1-off" 3600 make "$1" OFF=1 && drive "$1-on" 3600 make "$1"
}
# An image that cannot be made, as on a first install while npm is down. Setup
# is to go on past it and exit 3 with the rest in place, and once npm answers
# to end well.
broken() {
  local rc=0
  say "BentoPDF never made and npm out of reach, then setup"
  inside forget bentopdf || return 1
  refuse registry.npmjs.org
  vm_setup setup-broken && [[ -n "${LEFT:-}" ]] || rc=1
  drive smoke-broken 1800 make smoke
  refuse none
  say "npm back, then setup"
  vm_setup setup-mended || rc=1
  drive smoke-mended 1800 make smoke || rc=1
  return "${rc}"
}

# The whole of a VM, on past a part that fails, so that one run finds what
# each has wrong. With REHEARSAL_STOPPED its first setup is the one of that
# revision, which is to stop at validate.
everything() {
  local rc=0 shipped
  new
  disk
  [[ -z "${REHEARSAL_STOPPED:-}" ]] || stopped "${REHEARSAL_STOPPED}" || true
  install_vm || rc=1
  drive validate 1800 make validate || rc=1
  again || rc=1
  reboot || rc=1
  drive drill 1800 make drill || rc=1
  if [[ "${VM}" == personal ]]; then
    sign_in alice actual,ghostfolio,wallos,linkding,opengym,nametag,dawarich || rc=1
    sign_in bob actual,ghostfolio,wallos,linkding,opengym,nametag,dawarich || rc=1
    household || rc=1
    up
    toggle circle || rc=1
    toggle nutrition || rc=1
    toggle places || rc=1
    inbox || rc=1
    smoke || rc=1
  else
    shipped="$(value APPS_PROFILES gateway-vms/gateway)"
    profiles "${shipped:+${shipped},}convert" || rc=1
    profiles "${shipped:+${shipped},}omada" || rc=1
    broken || rc=1
  fi
  drive validate-last 1800 make validate || rc=1
  return "${rc}"
}

refuse() {
  local d
  d="$(socket_dir)/rehearsal"
  if [[ "$1" == none ]]; then rm -f "${d}/refused"; else printf '%s\n' "$1" >>"${d}/refused"; fi
}
gateway() { inside gateway "$1"; }
sign_in() {
  relay
  into_box
  # shellcheck disable=SC2086  # each app a word of its own
  step "sign-in-$1" 600 podman exec -i "${BOX}" "${R}/inside.sh" pi python3 -I "${R}/pi/sign-in.py" "${DOMAIN}" "${PI}" "${ADDRESS}" "$1" ${2//,/ }
}

about() {
  [[ -e "${T}/installs/gateway-vms/gateway/.env" ]] || die "no box yet: ask for new first"
  DOMAIN="$(value DOMAIN gateway-vms/gateway)"
  PI="$(value PI_LAN_IP gateway-vms/gateway)"
  case "${VM}" in
    apps) ADDRESS="$(value VM_APPS_HOST gateway-vms/gateway)" ;;
    personal) ADDRESS="$(value VM_PERSONAL_HOST gateway-vms/gateway)" ;;
  esac
}

# Read whole before it runs, so that an edit to this file meets no run.
main() {
  local rc=0 part name pairs
  while [[ $# -gt 0 ]]; do
    part="$1"
    shift
    case "${part}" in new | everything | rm) ;; *) about ;; esac
    case "${part}" in
      new | everything) "${part}" || rc=1 ;;
      moved | disk | no_ipv6 | world | relay | size | memory) "${part}" ;;
      again | setup | smoke) "${part}" || rc=1 ;;
      install) install_vm || rc=1 ;;
      env) env_step ;;
      profiles) profiles "${1?the profiles, comma-separated}" || rc=1; shift ;;
      stopped) stopped "${1:?a revision}" || true; shift ;;
      validate | drill) drive "${part}" 1800 make "${part}" || rc=1 ;;
      refuse | gateway) "${part}" "${1:?a host or a mode}"; shift ;;
      sign-in) sign_in "${1:?who}" "${2:?the apps, comma-separated}" || rc=1; shift 2 ;;
      put) pairs=(); while [[ "${1:-}" == [A-Z]*=* ]]; do pairs+=("$1"); shift; done; put "${pairs[@]}" ;;
      inbox | household | up | broken) "${part}" || rc=1 ;;
      toggle) toggle "${1:?circle, nutrition or places}" || rc=1; shift ;;
      state) inside state ;;
      reboot) reboot || rc=1 ;;
      inside) inside "$@" || rc=$?; break ;;
      run) relay; name="${1:?a name}"; shift; drive "${name}" 7200 "$@" || rc=$?; break ;;
      rm) remove ;;
      *) usage ;;
    esac
  done
  exit "${rc}"
}
main "$@"
exit
