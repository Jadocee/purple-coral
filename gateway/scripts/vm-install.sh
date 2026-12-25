#!/usr/bin/env bash
# Makes and installs the LAN VMs on the Proxmox host from the Pi, every step
# their docs/02-install.md takes, so none is taken by hand
# (docs/08-proxmox.md §10):
#
#   make proxmox-vm [VM='media apps personal renovate']
#   scripts/vm-install.sh [<vm>...]
#   scripts/vm-install.sh --not-installed
#
# The last asks nothing and changes nothing. It prints each VM .env has an
# address for whose own setup has not finished, for setup.sh's monitors step.
#
# With no VM named, it offers each that is not installed, and each whose last
# run from here left something or was cut short: a VM taken has a mark here,
# .vm-left-<vm>, until all of it is in place. It surveys the host first,
# proxmox-vm.sh --survey, and stops there if the host can start no VM or has no
# vmbr0, or if another run is under way on this Pi. A VM taken that is off is
# started, and one whose guest agent then never answers is left out. Then it
# asks at once all it needs, so the long work runs unattended:
# the recipient the backups are encrypted to, where the personal VM needs one
# and .env holds none (scripts/age-key.sh, after the packages step where this
# Pi has no age-keygen yet), the account, each VM's address, the media VM's
# card and library disk, storage hdd's disk where the host has none, the values
# only the operator has, the account's password on each VM made before, and on
# the media VM where its dashboard is to link one taken, and this Pi's own sudo
# password where sudo asks for one. Those values are Mullvad's account number
# for the media VM, SearXNG's contact for the apps VM and the token for the
# Renovate VM. Each disk offered shows what it holds, and one that holds what
# its use refuses is taken only once the operator types wipe. A VM whose build
# did not finish is offered afresh, removed first. Then:
#
#  1. a VM whose build did not finish is removed, each disk chosen for wiping
#     wiped, vmbr0 made VLAN-aware where it is not, storage hdd made on the
#     disk chosen, and a card the media VM takes handed to vfio-pci, the host
#     restarted for it, each as make proxmox-host does
#  2. proxmox-vm.sh makes each VM the host has none of by its name, and the
#     build's own output gives its ID, host key and passwords
#  3. this account's ssh is held to each VM's post-quantum host key, from the
#     build or, for a VM made before, the guest agent (scripts/ssh-hold.sh)
#  4. VM_<VM>_HOST goes in .env, with the Renovate VM's RENOVATE_HOST_KEY and
#     each VM with logs on in DOZZLE_REMOTE_AGENTS, and ollama out of
#     MEDIA_PROFILES for a media VM made without an NVIDIA card. Then make
#     reload, so the Pi routes and answers the VMs before they install
#  5. in each VM, the guest agent makes /opt/selfhost the operator's, and the
#     repository is cloned there, the VM's directory and tools alone. The
#     checkout is then fast-forwarded to the Pi's revision where it is behind
#  6. make vm-env here piped into its make env-import, and the operator's
#     values written into its .env through ssh's input
#  7. its make setup, under scripts/vm-drive.py, which answers sudo, the
#     firewall's keep, the question after a fresh login and Mullvad's
#  8. Proxmox's firewall around it, printed here by its directory's own
#     proxmox-firewall.sh from the values this Pi sends it, never by the VM,
#     written to /etc/pve/firewall/<vmid>.fw and kept once a fresh login
#     passes through it. With that, the VM is installed
#  9. for the media VM, make transcode where it has a card, then Start at boot
# 10. its make smoke
#
# Then this Pi's make smoke, once every VM taken is installed, and what
# Uptime Kuma finds on the VMs. However the run went, it ends with one line
# for each VM and the passwords each build showed. A VM's line gives its
# address and MAC for the router's reservation, the one step of its install
# left by hand, and where its first run is described, or where it stopped and
# how to go on. Under it is whatever failed without stopping the VM, with what
# tries it again: a step its setup went on without, Start at boot or its smoke
# test.
#
# It exits 1 where a VM taken is not installed, and 3 where each one is and
# something is left all the same: for a VM, for this Pi's own smoke test, which
# fails until what only the operator can settle is, or a VM left out, as the
# personal VM is for want of a recipient.
#
# Ctrl-C ends the whole run, wherever the command it reaches is running, and so
# does a session that drops. The same last lines then say how far each VM got.
# A firewall no fresh login has passed through yet is put back as it was first,
# and a build cut off before it had shown its VM's passwords is one that did
# not finish.
#
# A step that fails stops its VM alone, but for three. vmbr0 that is still not
# VLAN-aware stops every build, and storage hdd chosen but not made stops the
# apps and personal VMs, which would lack their data disks. A first boot that
# finds the LAN out of reach stops each build after it, as each would meet the
# same fault. Run again, it takes each step again, every one of them safe to
# repeat, and asks for the operator's password on a VM made before. A secret
# travels on ssh's input or a terminal, never on a command line, and none is
# written to disk here.
set -euo pipefail
umask 077

[[ "${HOME:-}" == /* ]] || { echo "HOME names no directory, so this account's ssh files cannot be found." >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/ssh-hold.sh
source "${ROOT}/scripts/ssh-hold.sh"
# shellcheck source=../tools/progress.sh
source "${ROOT}/../tools/progress.sh"

VMS=(media apps personal renovate)
# The last part of each VM's address in docs/08-proxmox.md §1's plan.
declare -A PLAN=([apps]=21 [media]=22 [personal]=23 [renovate]=24)
declare -A WHAT=([media]="the media VM" [apps]="the apps VM" [personal]="the personal VM" [renovate]="the Renovate VM")
CHECKOUT=/opt/selfhost
REPOSITORY=https://github.com/Jadocee/purple-coral.git
WRITER="scripts/vm-install.sh, make proxmox-vm"
# pve-firewall applies a changed file within 10 seconds.
FIREWALL_WAIT=20
# How long a VM that starts is given until its guest agent answers.
AGENT_WAIT=300
# What keeps the Proxmox host up through its quiet hours (scripts/proxmox-host.sh).
HOST_HOLD=/run/selfhost-quiet.hold
host_held=0

die() { printf '%s\n' "$*" >&2; exit 1; }
# step WHO WHAT [AGAIN]: a step's heading, kept for the last words of a run
# that ends in it, with what takes it again where no VM's own line says so.
at="" doing="" again=""
step() {
  at="$1" doing="$2" again="${3:-}"
  printf '\n== %s: %s\n' "${WHAT[$1]:-$1}" "$2"
}
host_ssh() { ssh -n "${SSH_ALIVE[@]}" -o ConnectTimeout=10 -o BatchMode=yes root@"${host}" "$@"; }
host_run() { ssh "${SSH_ALIVE[@]}" -o ConnectTimeout=10 -o BatchMode=yes root@"${host}" "$@"; }
# A command run in a VM by its guest agent, from root on the host, passing or
# failing as the command's own exit code does, and 2 where there is none: the
# agent does not answer, as a stopped VM's cannot, or the command does not end
# in its 60 seconds, as on a disk that hangs.
agent_run() {
  local id="$1"
  shift
  host_ssh "qm guest exec ${id} --timeout 60 -- $(printf '%q ' "$@")" 2>/dev/null |
    python3 -I -c 'import json, sys
try:
    code = json.load(sys.stdin).get("exitcode")
except (ValueError, AttributeError):
    code = None
sys.exit(2 if code is None else 0 if code == 0 else 1)' 2>/dev/null
}
# Whether a VM's own setup has finished: its schedule step enables its daily
# smoke test, after every step that makes it serve. As agent_run, 2 when its
# guest agent gives no answer.
set_up() { agent_run "${on_host[$1]}" test -L "/etc/systemd/system/timers.target.wants/$1-smoke.timer"; }
# Whether a VM made before was installed: set up, and its firewall then
# written on the host by the Pi. As set_up, 2 when its agent gives no answer.
installed() {
  host_ssh test -f "/etc/pve/firewall/${on_host[$1]}.fw" || return 1
  set_up "$1"
}
# vm_ssh VM [-OPTION]... COMMAND: ssh joins COMMAND's words into one line for
# the VM's shell, so a caller quotes what that shell must not split.
vm_ssh() {
  local vm="$1" opts=()
  shift
  while [[ "$1" == -* ]]; do opts+=("$1"); shift; done
  ssh "${SSH_ALIVE[@]}" "${opts[@]}" -o ConnectTimeout=10 -o BatchMode=yes "${account}@${addr[${vm}]}" "$@"
}
in_list() { [[ ",$2," == *",$1,"* ]]; }

[[ "${1:-}" == --not-installed || ( -t 0 && -t 1 ) ]] || die "make proxmox-vm asks for what only the operator knows, so it runs on a terminal."
[[ -f .env ]] || die "Missing ${ROOT}/.env: make setup makes it."
host="$(env_value PROXMOX_HOST)"
[[ -n "${host}" ]] || die "PROXMOX_HOST is empty in .env: set it to the host's address (docs/08-proxmox.md §1), then make proxmox-host."
[[ "${host}" =~ ^[A-Za-z0-9][A-Za-z0-9.:-]*$ ]] || die "PROXMOX_HOST in .env is no address ssh can take: ${host}"
pq_client || die "This account's ssh takes no post-quantum host key, which each VM is held to: make reload brings OpenSSH from trixie-backports."
pi_ip="$(env_value PI_LAN_IP)"
lan="$(env_value LAN_SUBNET)"
resolver="$(env_value DNS_VIP)"
resolver="${resolver:-${pi_ip}}"
python3 -I -c 'import ipaddress, sys; n = ipaddress.IPv4Network(sys.argv[1]); ipaddress.IPv4Address(sys.argv[2])
sys.exit(0 if 8 <= n.prefixlen <= 30 else 1)' "${lan}" "${pi_ip}" 2>/dev/null ||
  die "LAN_SUBNET and PI_LAN_IP in .env are no LAN and address of it: make validate says why."
contact="$(env_value SECURITY_CONTACT)"
[[ "${contact}" != mailto:security@example.com ]] || contact=""

# An address of LAN_SUBNET's, neither its network's nor its broadcast's.
lan_host() {
  python3 -I -c 'import ipaddress, sys
try:
    a, n = ipaddress.IPv4Address(sys.argv[1]), ipaddress.IPv4Network(sys.argv[2])
except ValueError:
    sys.exit(1)
sys.exit(0 if a in n and a not in (n.network_address, n.broadcast_address) else 1)' "$1" "${lan}"
}
# Whether an address is in ADMIN_SUBNET, whose hosts administer the estate. A
# VM there would pass for one of them, which make validate refuses.
admin="$(env_value ADMIN_SUBNET)"
is_admin() {
  python3 -I -c 'import ipaddress, sys
sys.exit(0 if ipaddress.IPv4Address(sys.argv[1]) in ipaddress.IPv4Network(sys.argv[2]) else 1)' "$1" "${admin}" 2>/dev/null
}
plan_address() { python3 -I -c 'import ipaddress, sys; print(ipaddress.IPv4Network(sys.argv[1]).network_address + int(sys.argv[2]))' "${lan}" "$1"; }

if ! said="$(host_ssh true 2>&1)"; then
  printf '%s\n' "${said}" >&2
  die "root@${host} did not take this account's key, as ssh says above. make proxmox-host puts it there and holds this account to the host's post-quantum key (docs/08-proxmox.md §6)."
fi
[[ -f "${HOME}/.ssh/config.d/selfhost-proxmox.conf" ]] ||
  echo "This account's ssh still takes the host's Ed25519 key: make proxmox-host holds it to the post-quantum one." >&2

work="$(mktemp -d)"
declare -A addr=() vmid=() mac=() pass=() rootpw=() hostkey=() result=() todo=()
chosen=() built=() after=() inside=()
begun=0 cut=0 ended=0
# What the last words need of a run that ends part-way: the VM whose build is
# under way with what that has printed, what is still to come for a VM whose
# setup and firewall are in place, and a firewall on trial, as its file on the
# host and what that held before.
building="" out="" rest="" trial="" trial_old=""
on_it() { echo "ssh ${account}@${addr[$1]}, then cd ${CHECKOUT}/$1"; }
# leave VM WHAT HOW: what failed without stopping the VM, and what tries it
# again, on a line as the VM's own setup writes its own.
leave() { todo["$1"]+="$(printf '  %-10s  %s' "$2" "$3")"$'\n'; }
# A mark here for each VM taken, until a run ends with all of it in place. It
# holds a line for each thing left, so that a run with no VM named offers the
# VM again, though it is installed.
VM_LEFT=.vm-left
# This run's process, while it is under way.
RUNNING=.vm-install.run
keep_left() {
  local lines="${todo[$1]:-}"
  [[ "$1" != "${at}" || -z "${rest}" ]] || lines+="$(printf '  %-10s  %s' "to come" "${rest}")"$'\n'
  if [[ "${result[$1]:-}" == ok && -z "${lines}" ]]; then rm -f "${VM_LEFT}-$1"; else printf '%s' "${lines}" >"${VM_LEFT}-$1"; fi
}
print_todo() {
  echo "  Not all of it is in place. Each of these says above why it failed, and what is beside it tries it again:"
  printf '%s' "${todo[$1]}"
  echo "  On the VM: $(on_it "$1"). Or make proxmox-vm VM=$1 on this Pi, which takes every step again."
}
# What a build has printed, read for its VM's ID, host key and passwords.
read_build() {
  local vm="${building}"
  building=""
  vmid["${vm}"]="$(sed -n "/^Creating VM \([0-9][0-9]*\), ${vm}: .*/{s//\1/p;q;}" <<<"${out}")"
  hostkey["${vm}"]="$(awk -v a="${addr[${vm}]}" -v k="${PQ_ALG}" '$1 == a && $2 == k { print $2, $3; exit }' <<<"${out}")"
  pass["${vm}"]="$(sed -n "/^  ${account}'s password, for sudo: */{s///p;q;}" <<<"${out}")"
  rootpw["${vm}"]="$(sed -n "/^  root's password, for the console alone: */{s///p;q;}" <<<"${out}")"
  [[ -z "${pass[${vm}]}" ]] || built+=("${vm}")
}
# The firewall on trial put back as it was, within 30 seconds, as no signal
# ends that once a run is ending.
firewall_back() {
  local file="${trial}" put="rm -f ${trial}"
  [[ -z "${trial_old}" ]] || put="cat >${trial}"
  trial=""
  timeout -s KILL 30 ssh -o ConnectTimeout=10 -o BatchMode=yes root@"${host}" "${put}" <<<"${trial_old}" && return 0
  echo "The host did not take ${file} back as it was, so it may still hold the new one. If this Pi cannot reach the VM, remove it: ssh root@${host} rm ${file}" >&2
  return 1
}
# The run's last words, however it ends: a line for each VM taken, with what
# is next for it, whatever else is left, and each build's passwords.
finish() {
  local vm first
  (( ! ended )) || return 0
  ended=1
  trap '' HUP INT QUIT TERM
  rm -rf "${work:?}"
  [[ "$(cat "${RUNNING}" 2>/dev/null)" != "$$" ]] || rm -f "${RUNNING}"
  # Both before a word is said, as the terminal may be gone.
  (( ! begun )) || for vm in "${chosen[@]}"; do keep_left "${vm}" || true; done
  if [[ -n "${trial}" ]]; then
    first="${trial}"
    ! firewall_back || echo "${first} is as it was, as the run ended before a fresh login had passed through the new one." >&2
  fi
  [[ -z "${building}" ]] || read_build
  (( ! host_held )) || timeout -s KILL 30 ssh -n -o ConnectTimeout=10 -o BatchMode=yes root@"${host}" "rm -f ${HOST_HOLD}" >/dev/null 2>&1 || true
  if (( begun )); then
    printf '\n== the VMs, and what is next for each\n'
    for vm in "${chosen[@]}"; do
      case "${result[${vm}]:-}" in
        ok)
          first="section 4"
          [[ "${vm}" != personal ]] || first="sections 2 and 4. The first account to sign in to Actual, Ghostfolio or openNutrition administers it"
          echo "${WHAT[${vm}]^}, VM ${vmid[${vm}]}, is installed at ${addr[${vm}]}. Reserve that address for ${mac[${vm}]:-its MAC} on the router (docs/05-router.md §1). Then its first run: ../${vm}/docs/02-install.md, ${first}."
          [[ -z "${todo[${vm}]:-}" ]] || print_todo "${vm}"
          [[ "${vm}" != "${at}" || -z "${rest}" ]] ||
            echo "  Still to come as the run ended: ${rest}. make proxmox-vm VM=${vm} on this Pi takes every step again." ;;
        "")
          first="before it"
          [[ "${vm}" != "${at}" ]] || first="in this step of it: ${doing}"
          echo "${WHAT[${vm}]^} was not finished, as the run ended ${first}. make proxmox-vm VM=${vm} on this Pi takes its steps again." ;;
        *) echo "${WHAT[${vm}]^} stopped at ${result[${vm}]}. Once that is put right, make proxmox-vm VM=${vm} on this Pi takes its steps again."
          # A command its own scripts named above is one of the VM's.
          if [[ -n "${todo[${vm}]:-}" ]]; then print_todo "${vm}"
          elif [[ " ${inside[*]} " == *" ${vm} "* ]]; then echo "  To run a command it names there: $(on_it "${vm}")."; fi ;;
      esac
    done
    if (( cut )) && [[ -n "${again}" ]]; then
      echo "The run ended in this step for ${WHAT[${at}]:-${at}}: ${doing}. ${again}"
    fi
    (( ! ${#after[@]} )) || printf '%s\n' "${after[@]}"
  elif (( cut )); then
    printf '\nNo VM was changed, as the run ended before the go-ahead.\n'
  fi
  (( ${#built[@]} )) || return 0
  echo
  echo "Each VM's passwords, as its build showed them. Keep them in the password manager:"
  for vm in "${built[@]}"; do
    echo "  ${WHAT[${vm}]}, VM ${vmid[${vm}]}: ${account}'s, for sudo: ${pass[${vm}]}"
    echo "    root's, for its Console alone: ${rootpw[${vm}]}"
  done
}
trap finish EXIT

# The VMs on the host by name, those of them that are off, and the builds that
# did not finish, with each one's state. Then each whole disk by its by-id
# name, with its kernel's name, size and model, use, and what it holds, as a
# class and in words.
declare -A on_host=() off=() left=() left_state=() disk_kernel=() disk_about=() disk_use=() disk_class=() disk_holds=()
cards=() disks=() volumes=() hdd=no kvm=yes kvm_why="" bridge=yes bridge_why=""
survey() {
  local kind a b c d e f facts
  facts="$(host_run bash -s -- --survey <scripts/proxmox-vm.sh)" || die "proxmox-vm.sh --survey failed on root@${host}, as it says above."
  on_host=() off=() left=() left_state=() cards=() disks=() volumes=() disk_kernel=() disk_about=() disk_use=() disk_class=() disk_holds=()
  hdd=no kvm=yes kvm_why="" bridge=yes bridge_why=""
  while IFS=$'\t' read -r kind a b c d e f; do
    case "${kind}" in
      kvm) kvm="${a}" kvm_why="${b}" ;;
      bridge) bridge="${a}" bridge_why="${b}" ;;
      vm)
        on_host["${b}"]="${a}"
        [[ "${c}" != stopped ]] || off["${b}"]=1
        [[ "${e}" != unfinished ]] || { left["${b}"]="${a}"; left_state["${b}"]="${c}"; } ;;
      card) [[ "${b}" == other ]] || cards+=("${a%.0}|${b}|${c}|${d}") ;;
      disk)
        disks+=("${a}")
        disk_kernel["${a}"]="${b}" disk_about["${a}"]="${c}" disk_use["${a}"]="${d}"
        disk_class["${a}"]="${e:-other}" disk_holds["${a}"]="${f:-what the survey did not say}" ;;
      hdd) hdd="${a}" ;;
      volume) volumes+=("${a}|${b}|${c}") ;;
    esac
  done <<<"${facts}"
}
# Each VM .env has an address for that is not set up: not on the host, a build
# that did not finish, or one whose setup did not. One whose guest agent does
# not answer is left out, as it may be.
not_installed() {
  local vm rc
  survey
  for vm in "${VMS[@]}"; do
    [[ -n "$(env_value "VM_${vm^^}_HOST")" ]] || continue
    rc=1
    if [[ -n "${on_host[${vm}]:-}" && -z "${left[${vm}]:-}" ]]; then
      rc=0
      set_up "${vm}" || rc=$?
    fi
    (( rc != 1 )) || echo "${vm}"
  done
}
if [[ "${1:-}" == --not-installed ]]; then
  not_installed
  exit 0
fi

# Ctrl-C ends the run and not one step of it, as a lost session does. Without
# these bash goes on from a child that takes the signal and exits of itself, as
# ssh does. A lost session's signal comes more than once, and may come as the
# run ends of itself.
stop() {
  (( ! ended )) || return 0
  cut=1
  finish
  exit "$1"
}
trap 'stop 129' HUP
trap 'stop 130' INT
trap 'stop 131' QUIT
trap 'stop 143' TERM
# A command that Ctrl-C or Ctrl-\ reaches without this script: one on a VM, or
# on the terminal of its own that sudo gives it. Its status says so.
stoppable() {
  local rc=0
  "$@" || rc=$?
  (( rc != 130 && rc != 131 )) || stop "${rc}"
  return "${rc}"
}

# One run at a time on this Pi. A second would drive the same VMs beside the
# first, offer to remove the build that one is at, and take a firewall on trial
# for one in place.
if other="$(cat "${RUNNING}" 2>/dev/null)" && [[ "${other}" =~ ^[1-9][0-9]*$ ]] &&
  [[ "$(tr '\0' ' ' 2>/dev/null <"/proc/${other}/cmdline")" == *scripts/vm-install.sh* ]]; then
  die "Another make proxmox-vm, or another setup at its vms step, is under way on this Pi as process ${other}, so nothing was asked or done. One whose SSH session was lost ends by itself within a few minutes."
fi
echo "$$" >"${RUNNING}"

survey
[[ "${kvm}" == yes ]] ||
  die "The host can start no VM, so nothing is asked or made: ${kvm_why}. make proxmox-host CHECK=1 passes once it can."
[[ "${bridge}" != missing ]] || die "Nothing is asked or made: ${bridge_why}."

# A free disk as an offer shows it, with what it holds.
disk_line() {
  local about="${disk_about[$1]}" holds
  [[ "${about}" != - ]] || about=""
  case "${disk_class[$1]}" in
    blank) holds="blank" ;;
    table) holds="blank but for an empty partition table" ;;
    *) holds="holds ${disk_holds[$1]}" ;;
  esac
  echo "$2) $1 (${disk_kernel[$1]}${about:+, ${about}}): ${holds}"
}
# A free disk chosen from an offer, from those in $2 onwards, by the number
# the operator types, with $1 the classes its use takes as they are. For one
# of any other class, the operator types wipe to have it wiped first, or Enter
# to choose again. Sets picked, and wiped to 1 for a disk to wipe.
picked="" wiped=0
choose_disk() {
  local fit="$1" none="$2" n=0 d a default=0
  shift 2
  for d in "$@"; do
    n=$((n + 1))
    disk_line "${d}" "  ${n}"
  done
  echo "  0) ${none}"
  (( $# != 1 )) || default=1
  picked="" wiped=0
  while :; do
    read -r -p "Which? [${default}] " a || exit 1
    a="${a:-${default}}"
    if ! [[ "${a}" =~ ^(0|[1-9][0-9]{0,2})$ ]] || (( a > $# )); then
      echo "  A number from 0 to $#."
      continue
    fi
    (( a )) || return 0
    d="${!a}"
    [[ " ${fit} " != *" ${disk_class[${d}]} "* ]] || { picked="${d}"; return 0; }
    read -r -p "  ${d} holds ${disk_holds[${d}]}. Type wipe to erase it, every byte beyond saving, or Enter to choose again: " a ||
      exit 1
    if [[ "${a}" == wipe ]]; then picked="${d}" wiped=1; return 0; fi
  done
}

# A build that did not finish holds nothing yet, as its first boot never
# passed, so it is removed before its VM is made afresh, or left as it is and
# the VM with it.
remove=()
afresh() {
  local a
  read -r -p "${WHAT[$1]^} is on the host as VM ${left[$1]}, a build that did not finish. Remove it and make ${WHAT[$1]} afresh? [Y/n] " a ||
    a=n
  if [[ "${a,,}" == n* ]]; then
    echo "  VM ${left[$1]} is left as it is, and ${WHAT[$1]} with it."
    return 1
  fi
  remove+=("$1")
  unset "on_host[$1]"
}

# --- which VMs ----------------------------------------------------------------
if (( $# )); then
  for arg in "$@"; do
    read -ra words <<<"${arg}"
    for vm in "${words[@]}"; do
      [[ -n "${WHAT[${vm}]:-}" ]] || die "No VM is called '${vm}': media, apps, personal or renovate."
      [[ " ${chosen[*]} " == *" ${vm} "* ]] || chosen+=("${vm}")
    done
  done
fi
if (( ${#chosen[@]} )); then
  named=("${chosen[@]}")
  chosen=()
  for vm in "${named[@]}"; do
    [[ -z "${left[${vm}]:-}" ]] || afresh "${vm}" || continue
    chosen+=("${vm}")
  done
  (( ${#chosen[@]} )) || { echo "No VM is left to make, so nothing was done."; exit 0; }
fi
if (( ! ${#chosen[@]} )); then
  for vm in "${VMS[@]}"; do
    if [[ -n "${left[${vm}]:-}" ]]; then
      ! afresh "${vm}" || chosen+=("${vm}")
      continue
    fi
    if [[ -n "${on_host[${vm}]:-}" && -n "$(env_value "VM_${vm^^}_HOST")" ]]; then
      rc=0
      installed "${vm}" || rc=$?
      about="${WHAT[${vm}]^} is on the host, as VM ${on_host[${vm}]}"
      case "${rc}" in
        0) about+=", and installed" but=", but" ;;
        2)
          if [[ -n "${off[${vm}]:-}" ]]; then about+=", and off"; else about+=", and its guest agent did not answer"; fi
          but=", and" ;;
        *)
          read -r -p "${about}, and its install did not finish. Take its steps again? [Y/n] " answer || answer=n
          [[ "${answer,,}" == n* ]] || chosen+=("${vm}")
          continue ;;
      esac
      if [[ ! -e "${VM_LEFT}-${vm}" ]]; then
        (( rc == 0 )) || about+=", so whether it was installed is not known"
        echo "${about}: make proxmox-vm VM=${vm} takes its steps again."
        continue
      fi
      if [[ -s "${VM_LEFT}-${vm}" ]]; then
        echo "${about}${but} its last run from here left this:"
        awk '!seen[$0]++' "${VM_LEFT}-${vm}"
      else
        echo "${about}${but} its last run from here did not get to its end."
      fi
      read -r -p "Take its steps again? [Y/n] " answer || answer=n
      [[ "${answer,,}" == n* ]] || chosen+=("${vm}")
      continue
    fi
    read -r -p "Make and install ${WHAT[${vm}]}? [Y/n] " answer || answer=n
    [[ "${answer,,}" == n* ]] || chosen+=("${vm}")
  done
fi
(( ${#chosen[@]} )) || { echo "No VM chosen, so nothing was done."; exit 0; }

# leave_out VM LINE: a VM this run cannot take, with why and what takes it, said
# now and again at the end. The others go on.
leave_out() {
  after+=("$2")
  echo "$2"
  mapfile -t chosen < <(printf '%s\n' "${chosen[@]}" | grep -vx -- "$1")
  mapfile -t remove < <(printf '%s\n' "${remove[@]}" | grep -vxE -- "$1|")
  (( ${#chosen[@]} )) || { echo "No VM is left to make, so nothing was done."; exit 3; }
}
# Waits for the guest agent of a VM that has just started, by this run or with
# its host.
await_agent() {
  local start=${SECONDS} said=0 rc
  while :; do
    rc=0
    agent_run "${on_host[$1]}" true || rc=$?
    (( rc == 2 )) || return 0
    (( SECONDS - start < AGENT_WAIT )) || return 1
    (( said )) || echo "Waiting for the guest agent of ${WHAT[$1]}, for up to $(( AGENT_WAIT / 60 )) minutes."
    said=1
    sleep 5
  done
}

# --- the VMs made before, each up -------------------------------------------------
# What is asked below, and all that follows, reads a VM made before through its
# guest agent. The media VM is off after each restart of its host until its card
# has been proved, which turns its Start at boot on.
for vm in "${chosen[@]}"; do
  [[ -n "${on_host[${vm}]:-}" ]] || continue
  if [[ -n "${off[${vm}]:-}" ]]; then
    echo "${WHAT[${vm}]^}, VM ${on_host[${vm}]}, is off, so it is started first."
    rc=0
    said="$(host_ssh qm start "${on_host[${vm}]}" 2>&1)" || rc=$?
    [[ -z "${said}" ]] || printf '%s\n' "${said}" | sed 's/^/  /' >&2
    if (( rc )); then
      leave_out "${vm}" "${WHAT[${vm}]^} is left out, as VM ${on_host[${vm}]} did not start: ssh root@${host} qm start ${on_host[${vm}]} says why. Once it runs, make proxmox-vm VM=${vm} takes its steps again."
      continue
    fi
    ! grep -q "failed to reset PCI device" <<<"${said}" ||
      echo "  That warning is harmless: the kernel has no reset for that function of the card alone." >&2
    unset "off[${vm}]"
  fi
  await_agent "${vm}" ||
    leave_out "${vm}" "${WHAT[${vm}]^} is left out, as the guest agent of VM ${on_host[${vm}]} does not answer. Its Console in the web UI shows how far it came. Once it is up, make proxmox-vm VM=${vm} takes its steps again."
done

# --- what the backups are encrypted to --------------------------------------------
# Each VM takes this Pi's BACKUP_AGE_RECIPIENT, and its validate step refuses
# one of another kind. The personal VM's refuses to go on without one, so none
# is made without it. One made before may hold its own.
personal_lacks() {
  [[ " ${chosen[*]} " == *" personal "* ]] || return 1
  [[ -z "${on_host[personal]:-}" ]] ||
    ! agent_run "${on_host[personal]}" grep -q '^BACKUP_AGE_RECIPIENT=age1pq1' "${CHECKOUT}/personal/.env"
}
if ! ./scripts/age-key.sh --check >/dev/null &&
  { [[ -n "$(env_value BACKUP_AGE_RECIPIENT)" ]] || personal_lacks; }; then
  # A pair is made with age-keygen, which the packages step builds. A Pi set up
  # before that step built it has none, and nothing else here takes the step.
  keygen=/usr/local/bin/age-keygen
  if [[ ! -x "${keygen}" ]]; then
    step "the Pi" "its packages step, which builds age-keygen for the question after it, in a few minutes"
    stoppable ./scripts/setup.sh --only packages || true
  fi
  # It takes Ctrl-C itself and exits, which bash alone would go on from.
  ./scripts/age-key.sh || { rc=$?; (( rc < 128 )) || exit "${rc}"; }
  if ! ./scripts/age-key.sh --check >/dev/null; then
    [[ -z "$(env_value BACKUP_AGE_RECIPIENT)" ]] ||
      die "make validate refuses that BACKUP_AGE_RECIPIENT here and on each VM, so nothing was done."
    first=""
    [[ -x "${keygen}" ]] || first="make packages, "
    leave_out personal "The personal VM is left out, as its validate step requires BACKUP_AGE_RECIPIENT: ${first}make age-key, then make proxmox-vm VM=personal."
  fi
fi

# --- the questions, all of them before anything changes --------------------------
me="$(id -un)"
read -r -p "The operator's account on the VMs [${me}]: " account || exit 1
account="${account:-${me}}"
[[ "${account}" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "${account}" != root && "${account}" != debian ]] ||
  die "'${account}' is no name for the operator: lower case letters, digits, _ and -, starting with a letter, and not root."

for vm in "${chosen[@]}"; do
  default="$(env_value "VM_${vm^^}_HOST")"
  [[ -n "${default}" ]] || default="$(plan_address "${PLAN[${vm}]}")"
  while :; do
    read -r -p "${WHAT[${vm}]^}'s address [${default}]: " a || exit 1
    a="${a:-${default}}"
    if ! lan_host "${a}"; then echo "  ${a} is no address in LAN_SUBNET, ${lan}."; continue; fi
    if is_admin "${a}"; then echo "  ${a} is in ADMIN_SUBNET, ${admin}, the addresses that administer the estate."; continue; fi
    taken=""
    for k in PI_LAN_IP PROXMOX_HOST DNS_VIP STANDBY_LAN_IP; do [[ "$(env_value "${k}")" != "${a}" ]] || taken="${k}"; done
    if [[ -n "${taken}" ]]; then echo "  ${a} is .env's ${taken}."; continue; fi
    for other in "${VMS[@]}"; do
      [[ "${other}" == "${vm}" || "${addr[${other}]:-$(env_value "VM_${other^^}_HOST")}" != "${a}" ]] || taken="${other}"
    done
    if [[ -n "${taken}" ]]; then echo "  ${a} is ${WHAT[${taken}]}'s already."; continue; fi
    # A build that did not finish and still runs may answer at the address
    # itself, and it goes before the VM is made.
    if [[ -z "${on_host[${vm}]:-}" && "${left_state[${vm}]:-}" != running ]] && ping -c 2 -W 1 "${a}" >/dev/null 2>&1; then
      echo "  ${a} answers ping: another host holds it."
      continue
    fi
    break
  done
  addr["${vm}"]="${a}"
done

card="" card_maker="" handover=0 library="" library_wipe=0 mullvad="" mullvad_asked=0 mullvad_new=0 searxng="" omada="" token="" keep=""
apps_profiles="$(env_value APPS_PROFILES)"
# Whether MEDIA_PROFILES names ollama, which serves on an NVIDIA card alone,
# with no such card for the media VM this run makes.
ollama_idle() { [[ "${card:+${card_maker}}" != NVIDIA ]] && in_list ollama "$(env_value MEDIA_PROFILES)"; }
if [[ " ${chosen[*]} " == *" media "* && -z "${on_host[media]:-}" ]]; then
  held=() all=() spare=()
  for c in "${cards[@]}"; do
    IFS='|' read -r slot maker driver boot <<<"${c}"
    all+=("${c}")
    [[ "${driver}" != vfio-pci ]] || held+=("${c}")
    [[ "${boot}" == 1 ]] || spare+=("${c}")
  done
  pick=""
  if (( ${#held[@]} == 1 )); then
    IFS='|' read -r card card_maker _ _ <<<"${held[0]}"
    echo "The media VM takes the ${card_maker} card at ${card}, which vfio-pci holds."
  elif (( ${#held[@]} > 1 )); then
    echo "vfio-pci holds ${#held[@]} cards, so the media VM takes none: make proxmox-vm cannot tell which is its."
  elif (( ${#all[@]} == 1 )); then
    pick="${all[0]}"
  elif (( ${#spare[@]} == 1 )); then
    pick="${spare[0]}"
  fi
  if [[ -n "${pick}" ]]; then
    IFS='|' read -r slot maker driver _ <<<"${pick}"
    read -r -p "Hand the ${maker} card at ${slot}, on ${driver} now, to the media VM? The host restarts for it, with its guests. [Y/n] " a || a=n
    if [[ "${a,,}" != n* ]]; then card="${slot}" card_maker="${maker}" handover=1; fi
  fi
  [[ -n "${card}" ]] || echo "The media VM has no card, so Jellyfin transcodes on the CPU (media/docs/01-proxmox.md §3)."
  ! ollama_idle || echo "Ollama needs an NVIDIA card, so ollama is taken out of MEDIA_PROFILES, for this Pi and the VM."

  free=()
  for d in "${disks[@]}"; do [[ "${disk_use[${d}]}" != free ]] || free+=("${d}"); done
  if (( ${#free[@]} )); then
    echo "The media VM's library disk, whole. Its setup formats a blank one, keeps one with a filesystem labelled media and refuses any other:"
    choose_disk "blank media" "none, the library on the VM's own disk" "${free[@]}"
    library="${picked}" library_wipe="${wiped}"
  else
    echo "The host has no whole disk free for the media VM's library, so it stays on the VM's own disk."
  fi
fi

# Storage hdd, where the host has none and a VM to be made keeps data on it,
# on a whole disk the media VM's library does not take. make proxmox-host
# refuses a disk that holds anything, so one that does is wiped first once
# the operator types wipe.
pool="" pool_wipe=0 pool_for=()
for vm in apps personal; do
  [[ " ${chosen[*]} " != *" ${vm} "* || -n "${on_host[${vm}]:-}" ]] || pool_for+=("${vm}")
done
pool_who="the apps and personal VMs" pool_whose="the apps and personal VMs'"
if (( ${#pool_for[@]} == 1 )); then pool_who="${WHAT[${pool_for[0]}]}" pool_whose="${WHAT[${pool_for[0]}]}'s"; fi
if (( ${#pool_for[@]} )) && [[ "${hdd}" != yes ]]; then
  others=()
  for d in "${disks[@]}"; do
    [[ "${disk_use[${d}]}" != free || "${d}" == "${library}" ]] || others+=("${d}")
  done
  if (( ${#others[@]} )); then
    echo "The host has no storage hdd, the pool for ${pool_whose} data. make proxmox-host takes a blank disk whole for it and refuses any other:"
    choose_disk "blank table" "none, so no data disk" "${others[@]}"
    pool="${picked}" pool_wipe="${wiped}"
  fi
fi
# A data disk whose VM is gone, as a lost SSD leaves each, archives and all. One
# that says whose it was is offered to that VM alone.
declare -A disk_kept=()
for vm in "${pool_for[@]}"; do
  for c in "${volumes[@]}"; do
    IFS='|' read -r a b size <<<"${c}"
    [[ "${b}" == - || "${b}" == "${vm}" ]] && [[ " ${disk_kept[*]} " != *" ${a} "* ]] || continue
    whose="which does not say whose it was"
    [[ "${b}" == - ]] || whose="${WHAT[${vm}]}'s"
    read -r -p "Storage hdd keeps the ${size} data disk of a VM ${a} now gone, ${whose}. Give it to ${WHAT[${vm}]}, with the archives on it? [y/N] " picked || picked=n
    [[ "${picked,,}" == y* ]] || continue
    disk_kept["${vm}"]="${a}"
    break
  done
done
# A media VM made before keeps the WireGuard key Mullvad registered for it,
# so the account's number is asked for again only once the operator says the
# account has changed. Its mullvad.sh --replace then registers a new key on
# that account in place of the old.
if [[ " ${chosen[*]} " == *" media "* ]] && grep -qx 'VPN_SERVICE_PROVIDER=mullvad' ../media/.env.example 2>/dev/null; then
  question="Mullvad's account number, 16 digits, kept nowhere, or Enter to type it when the VM asks: "
  if [[ -n "${on_host[media]:-}" ]] &&
    agent_run "${on_host[media]}" grep -Eq '^WIREGUARD_PRIVATE_KEY=[A-Za-z0-9+/]{43}=$' "${CHECKOUT}/media/.env"; then
    read -r -p "The media VM holds the WireGuard key Mullvad registered for it. Has the Mullvad account changed? [y/N] " a || a=n
    if [[ "${a,,}" == y* ]]; then
      mullvad_new=1
      question="The new account's number, 16 digits, kept nowhere, or Enter to keep the key it has: "
    fi
  else
    mullvad_asked=1
  fi
  while (( mullvad_asked || mullvad_new )); do
    read -r -s -p "${question}" mullvad || mullvad=""
    echo
    mullvad="${mullvad//[[:space:]]/}"
    [[ -z "${mullvad}" || "${mullvad}" =~ ^[0-9]{16}$ ]] && break
    echo "  That is not 16 digits."
  done
  [[ -n "${mullvad}" ]] || mullvad_new=0
fi
if [[ " ${chosen[*]} " == *" apps "* ]]; then
  while :; do
    read -r -p "SearXNG's contact for Wikimedia, mailto:<address> or an https:// address${contact:+ [${contact}]}: " searxng || exit 1
    searxng="${searxng:-${contact}}"
    [[ -z "${searxng}" && -n "${on_host[apps]:-}" ]] && break
    [[ "${searxng}" =~ ^(mailto:[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+|https://[^[:space:]]+)$ &&
      "${searxng}" != *example.com* ]] && break
    echo "  mailto:<address> or https://<address>, one of yours, as apps/.env.example says."
  done
  if in_list omada "${apps_profiles}"; then
    # The devices the host's firewall admits already, as the default.
    kept=""
    if [[ -n "${on_host[apps]:-}" ]]; then
      kept="$(host_ssh cat "/etc/pve/firewall/${on_host[apps]}.fw" 2>/dev/null |
        sed -n 's/^IN ACCEPT -source \([0-9.,]*\) -p tcp .*# the Omada devices$/\1/p')" || kept=""
      kept="${kept%%$'\n'*}"
    fi
    while :; do
      read -r -p "The Omada devices' addresses, comma-separated${kept:+ [${kept//,/, }]}: " omada || exit 1
      omada="${omada:-${kept}}"
      omada="${omada// /}"
      ok=1
      IFS=',' read -ra list <<<"${omada}"
      (( ${#list[@]} )) || ok=0
      for d in "${list[@]}"; do
        lan_host "${d}" && [[ "${d}" != "${pi_ip}" && "${d}" != "${addr[apps]}" ]] || ok=0
      done
      (( ok )) && break
      echo "  Addresses in LAN_SUBNET, ${lan}, comma-separated, and neither this Pi's nor the apps VM's."
    done
    omada="${omada//,/, }"
  fi
fi
if [[ " ${chosen[*]} " == *" renovate "* ]]; then
  # A Renovate VM made before keeps its own token, where its .env holds one in
  # the form renovate/scripts/lib.sh accepts, unless the operator says it has
  # changed. An install that stopped before its .env step left none to keep.
  token_form='(github_pat_|ghp_)[A-Za-z0-9_-]{8,}'
  keep="" token_new=1
  if [[ -n "${on_host[renovate]:-}" ]] &&
    agent_run "${on_host[renovate]}" grep -Eq "^RENOVATE_TOKEN=${token_form}\$" "${CHECKOUT}/renovate/.env"; then
    read -r -p "The Renovate VM holds a GitHub token from an earlier run. Has it changed? [y/N] " a || a=n
    [[ "${a,,}" == y* ]] || token_new=0
    keep=", or Enter to keep the VM's own"
  fi
  while (( token_new )); do
    read -r -s -p "The Renovate VM's GitHub token, github_pat_ and the rest${keep}: " token || token=""
    echo
    [[ -z "${token}" && -n "${keep}" ]] && break
    [[ "${token}" =~ ^${token_form}$ ]] && break
    echo "  That is no GitHub token: github_pat_..., as renovate/docs/02-install.md §2 makes it, or ghp_... for a classic one."
  done
fi
for vm in "${chosen[@]}"; do
  [[ -n "${on_host[${vm}]:-}" ]] || continue
  vmid["${vm}"]="${on_host[${vm}]}"
  read -r -s -p "${account}'s password on ${WHAT[${vm}]}, which its build showed, or Enter to type it at each sudo: " p || p=""
  echo
  pass["${vm}"]="${p}"
done
# A media VM installed before, and not taken, is reloaded once the apps or
# personal VM is in, so that its dashboard links it. One whose own install did
# not finish is left to that, which gives it the same values, and so is one that
# is off.
links=0
if [[ " ${chosen[*]} " != *" media "* && " ${chosen[*]} " =~ " "(apps|personal)" " ]] &&
  [[ -n "$(env_value VM_MEDIA_HOST)" && -n "${on_host[media]:-}" && -z "${left[media]:-}" ]]; then
  rc=0
  set_up media || rc=$?
  if [[ -n "${off[media]:-}" ]]; then
    after+=("The media VM is off, so its dashboard does not link the new VMs yet: make proxmox-vm VM=media starts it and takes its steps again.")
    echo "The media VM is off, so its dashboard is not given the VMs it links in this run."
  elif (( rc != 1 )); then
    links=1
    read -r -s -p "${account}'s password on the media VM, reloaded at the end for its dashboard's links, or Enter to type it at each sudo: " p || p=""
    echo
    pass[media]="${p}"
  fi
fi
# This Pi's sudo, which its reload and the run's last steps need long after the
# go-ahead: asked for with the rest where it wants a password, then kept fresh.
if (( EUID )) && ! sudo -n true 2>/dev/null; then
  echo "This Pi's own sudo, for its make reload and the checks at the end:"
  sudo -v || die "sudo on this Pi took no password, so nothing was changed."
fi

echo
(( ! library_wipe )) || echo "${library} wiped first, erasing ${disk_holds[${library}]}, for the media VM's library."
(( ! pool_wipe )) || echo "${pool} wiped first, erasing ${disk_holds[${pool}]}, for storage hdd."
[[ "${bridge}" == yes ]] || echo "vmbr0 made VLAN-aware first, as make proxmox-host does, so that each VM's VLAN tag 1 keeps it on the LAN."
[[ -z "${pool}" ]] || echo "Storage hdd made first, on ${pool}, for ${pool_whose} data."
for vm in "${chosen[@]}"; do
  line="${WHAT[${vm}]^} at ${addr[${vm}]}"
  if [[ -n "${on_host[${vm}]:-}" ]]; then
    line+=", VM ${on_host[${vm}]} on the host already: its steps taken again"
    [[ "${vm}" != media ]] || (( ! mullvad_new )) || line+=", with a new key on the Mullvad account given"
    [[ "${vm}" != renovate || -z "${token}" || -z "${keep}" ]] || line+=", with its new GitHub token"
  else
    [[ " ${remove[*]} " != *" ${vm} "* ]] || line+=", in place of VM ${left[${vm}]}"
    case "${vm}" in
      media)
        line+="${card:+, with the ${card_maker} card at ${card}}"
        if (( handover )); then line+=" after the host's restart"; fi
        line+=", ${library:-no library disk}" ;;
      apps | personal)
        if [[ "${hdd}" == yes || -n "${pool}" ]]; then line+=", with a 64 GiB data disk on storage hdd"
        else line+=", with no data disk, as the host has no storage hdd (docs/08-proxmox.md §6)"; fi ;;
    esac
  fi
  echo "${line}."
done
(( ! links )) || echo "The media VM reloaded at the end, for its dashboard's links."
later="nothing more is asked"
(( ! mullvad_asked )) || [[ -n "${mullvad}" ]] || later="the VMs ask for what was left to type"
(( ! links )) || [[ -n "${pass[media]}" ]] || later="the VMs ask for what was left to type"
for vm in "${chosen[@]}"; do
  [[ -z "${on_host[${vm}]:-}" || -n "${pass[${vm}]}" ]] || later="the VMs ask for what was left to type"
done
# The Pi's own firewall names each VM's address, so new ones have it ask once
# the builds are done.
new_addr=0
for vm in "${chosen[@]}"; do [[ "$(env_value "VM_${vm^^}_HOST")" == "${addr[${vm}]}" ]] || new_addr=1; done
if (( new_addr )); then
  echo "The Pi's firewall takes in the new addresses once the VMs are made, and asks here for y, then for keep within two minutes. Nothing is installed until it has them."
  [[ "${later}" != "nothing more is asked" ]] || later="only that is asked"
fi
session_read
if [[ -n "${SESSION_ADDR}" && -z "${MULTIPLEXER}" ]]; then
  echo "This run ends if this SSH session does, as when a laptop sleeps. To keep it, answer n, then: sudo apt install -y tmux, tmux new -s vms, and make proxmox-vm there. tmux attach -t vms comes back to it."
fi
read -r -p "Go ahead? Each VM takes 20 minutes to an hour, and ${later}. [Y/n] " a || a=n
[[ "${a,,}" != n* ]] || { echo "Nothing was done."; exit 0; }

# --- the work ---------------------------------------------------------------------
begun=1
for vm in "${chosen[@]}"; do : >"${VM_LEFT}-${vm}"; done
progress_keep_sudo
fail() { result["$1"]="$2"; printf '%s\n' "${WHAT[$1]^} stopped at ${2}." >&2; }
pending() { [[ -z "${result[$1]:-}" ]]; }

for vm in "${remove[@]}"; do
  step "${vm}" "VM ${left[${vm}]}, a build that did not finish, removed from the host"
  host_run bash -s -- --remove "${left[${vm}]}" <scripts/proxmox-vm.sh ||
    fail "${vm}" "the removal of VM ${left[${vm}]}, which proxmox-vm.sh explains above"
done

HOST_AGAIN="The next make proxmox-vm finds how far that came."
# A disk is wiped by proxmox-vm.sh, which refuses one the host or a VM holds.
host_wipe() {
  step "the host" "$1 wiped, for $2" "${HOST_AGAIN}"
  host_run bash -s -- --wipe "$1" <scripts/proxmox-vm.sh
}
if (( library_wipe )) && pending media; then
  host_wipe "${library}" "the media VM's library" || fail media "the wipe of ${library}, which proxmox-vm.sh explains above"
fi
if (( pool_wipe )) && ! host_wipe "${pool}" "storage hdd"; then
  echo "${pool} was not wiped, as proxmox-vm.sh says above, so storage hdd is not made on it." >&2
  pool=""
  pool_wipe=2
fi

# vmbr0 made VLAN-aware and storage hdd made in one run of the host's script.
if [[ "${bridge}" != yes || -n "${pool}" ]]; then
  what=() opts=()
  [[ "${bridge}" == yes ]] || what+=("vmbr0 made VLAN-aware")
  [[ -z "${pool}" ]] || { what+=("storage hdd made on ${pool}, for ${pool_whose} data"); opts+=(--hdd "${pool}"); }
  step "the host" "${what[0]}${what[1]:+ and ${what[1]}}" "${HOST_AGAIN}"
  PROXMOX_RESTART=no ./scripts/proxmox-ssh.sh "${opts[@]}" || true
  survey
  if [[ "${bridge}" != yes ]]; then
    echo "vmbr0 is still not VLAN-aware, as make proxmox-host says above, so no VM is made: each would reach nothing." >&2
    for vm in "${chosen[@]}"; do
      [[ -n "${on_host[${vm}]:-}" ]] || ! pending "${vm}" || fail "${vm}" "vmbr0, which make proxmox-host did not make VLAN-aware"
    done
  fi
fi
# The apps and personal VMs wait for storage hdd that was chosen and not made,
# rather than being made without their data disks.
if (( pool_wipe == 2 )) || [[ -n "${pool}" && "${hdd}" != yes ]]; then
  echo "The host has no storage hdd, so no VM that keeps its data there is made without its data disk." >&2
  echo "make proxmox-host ARGS='--hdd <disk>' makes it on a blank disk, and make proxmox-vm then makes ${pool_who}." >&2
  for vm in "${pool_for[@]}"; do
    ! pending "${vm}" || fail "${vm}" "storage hdd, which was not made for its data disk"
  done
fi

# The host restarts for the card, so not for a media VM that is not made.
if (( handover )) && pending media; then
  step media "the card at ${card} handed to vfio-pci, then the host restarted and checked"
  PROXMOX_RESTART=yes ./scripts/proxmox-ssh.sh --gpu "${card}" || true
  survey
  driver=""
  for c in "${cards[@]}"; do [[ "${c%%|*}" != "${card}" ]] || { IFS='|' read -r _ _ driver _ <<<"${c}"; }; done
  if [[ "${driver}" != vfio-pci ]]; then
    echo "The card at ${card} is on ${driver:-no driver}, not vfio-pci, after the restart, so the media VM is made without it." >&2
    after+=("The card at ${card} is not the media VM's yet. make proxmox-host CHECK=1 says why, and once it passes media/docs/01-proxmox.md §3 attaches it.")
    card=""
    ! ollama_idle || after+=("ollama is out of MEDIA_PROFILES until then. The same section puts it back.")
  fi
fi

for vm in "${chosen[@]}"; do
  [[ -z "${on_host[${vm}]:-}" ]] || continue
  pending "${vm}" || continue
  opts=("${vm}" "${addr[${vm}]}/${lan#*/}" "${account}" --dns "${resolver}")
  case "${vm}" in
    media)
      [[ -z "${card}" ]] || opts+=(--gpu "${card}")
      [[ -z "${library}" ]] || opts+=(--data-disk "${library}") ;;
    apps)
      ! in_list convert "${apps_profiles}" || opts+=(--convert)
      ! in_list omada "${apps_profiles}" || opts+=(--omada) ;;
  esac
  [[ -z "${disk_kept[${vm}]:-}" ]] || opts+=(--vmid "${disk_kept[${vm}]}" --hdd keep)
  step "${vm}" "made on the host by proxmox-vm.sh"
  rc=0 out="" building="${vm}"
  # The build's output shown as it comes, through a copy of this shell's own
  # descriptor: a terminal another account owns cannot be opened again by name.
  out="$({ echo FROM_PI=1; cat scripts/proxmox-vm.sh; } | host_run "bash -s -- $(printf '%q ' "${opts[@]}")" 2>&1 |
    tee >(cat >&2))" || rc=$?
  read_build
  if (( rc )) || [[ -z "${vmid[${vm}]}" || -z "${hostkey[${vm}]}" || -z "${pass[${vm}]}" ]]; then
    fail "${vm}" "its build, which proxmox-vm.sh explains above"
  fi
  # proxmox-vm.sh's 3: its first boot found the LAN out of reach, which each
  # VM after it would meet as well. One made before it goes on.
  if (( rc == 3 )); then
    later=0
    for other in "${chosen[@]}"; do
      if (( later )) && [[ -z "${on_host[${other}]:-}" ]] && pending "${other}"; then
        fail "${other}" "the LAN, which ${WHAT[${vm}]} could not reach on its first boot, so its build was not tried"
      fi
      [[ "${other}" != "${vm}" ]] || later=1
    done
    break
  fi
done

# The installs run over SSH to each VM, which the host does not see, so its
# quiet hours are held off until the run ends.
if [[ "$(host_ssh "if [ -e ${HOST_HOLD} ]; then echo kept; else touch ${HOST_HOLD} && echo ours; fi" 2>/dev/null || true)" == ours ]]; then
  host_held=1
fi

# The VM's post-quantum host key through the guest agent, from root on the
# host, whose own key this account's ssh holds.
agent_key() {
  host_ssh "qm guest exec $1 --timeout 30 -- cat /etc/ssh/ssh_host_mldsa44_ed25519_key.pub" 2>/dev/null |
    python3 -I -c 'import json, sys
try:
    d = json.load(sys.stdin)
except ValueError:
    sys.exit(1)
words = d.get("out-data", "").split()
if d.get("exitcode") != 0 or len(words) < 2 or words[0] != sys.argv[1]:
    sys.exit(1)
print(words[0], words[1])' "${PQ_ALG}" 2>/dev/null
}

for vm in "${chosen[@]}"; do
  pending "${vm}" || continue
  step "${vm}" "this account's ssh held to its post-quantum host key"
  # The host may have restarted since, for a card, and its guests with it.
  if [[ -z "${hostkey[${vm}]:-}" ]] && { ! await_agent "${vm}" || ! hostkey["${vm}"]="$(agent_key "${vmid[${vm}]}")"; }; then
    echo "The guest agent of VM ${vmid[${vm}]} gave no post-quantum host key: is the VM running?" >&2
    fail "${vm}" "its host key"
    continue
  fi
  hold_pq "${vm}" "${addr[${vm}]}" "${account}" "${hostkey[${vm}]}" "${WHAT[${vm}]}" \
    "Its Console in the web UI reaches it as root, with the password its build showed." "${WRITER}" ||
    fail "${vm}" "this account's ssh held to its host key"
done

# There while .env names a VM the Pi has not been reloaded for, so that the
# next run repeats a reload that failed. setup.sh removes it as one passes.
RELOAD_DUE=.reload-due
put_pi() {
  [[ "$(env_value "$1")" != "$2" ]] || return 0
  : >"${RELOAD_DUE}"
  env_put .env "$1" "$2"
  echo "set $1 in .env"
}
for vm in "${chosen[@]}"; do
  pending "${vm}" || continue
  put_pi "VM_${vm^^}_HOST" "${addr[${vm}]}"
  # A VM made before keeps its own, whose ollama step says what is missing.
  if [[ "${vm}" == media && -z "${on_host[media]:-}" ]] && ollama_idle; then
    profiles=",$(env_value MEDIA_PROFILES),"
    profiles="${profiles/,ollama,/,}" profiles="${profiles#,}"
    put_pi MEDIA_PROFILES "${profiles%,}"
  fi
  if [[ "${vm}" == renovate ]]; then
    ./scripts/renovate-key.sh >/dev/null || { fail renovate "the Pi's key for it, which renovate-key.sh explains above"; continue; }
    put_pi RENOVATE_HOST_KEY "${hostkey[renovate]}"
  fi
  if in_list logs "$(env_value "${vm^^}_PROFILES")"; then
    agents="$(env_value DOZZLE_REMOTE_AGENTS)"
    in_list "${addr[${vm}]}:7007|${vm}" "${agents}" || put_pi DOZZLE_REMOTE_AGENTS "${agents:+${agents},}${addr[${vm}]}:7007|${vm}"
  fi
done
if [[ -e "${RELOAD_DUE}" ]]; then
  step "the Pi" "make reload, so it routes and answers the VMs before they install" \
    "The next make proxmox-vm takes it again, as make reload does here."
  if ! stoppable env VM_INSTALL=1 ./scripts/setup.sh --reload; then
    for vm in "${chosen[@]}"; do pending "${vm}" && result["${vm}"]="the Pi's make reload, which says above what failed and how to finish it"; done
  fi
fi

url="$(git -C "${ROOT}" remote get-url origin 2>/dev/null)" || url=""
# A credential in the Pi's address for it stays on the Pi.
case "${url}" in
  "") url="${REPOSITORY}" ;;
  git@github.com:*) url="https://github.com/${url#git@github.com:}" ;;
  https://*@*) url="https://${url#https://*@}" ;;
esac
branch="$(git -C "${ROOT}" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)" || branch=""
branch="${branch#*/}"
rev="$(git -C "${ROOT}" rev-parse HEAD 2>/dev/null)" || rev=""

# Values only the operator has, written into the VM's .env by a program that
# reaches python on ssh's input, the values inside it, through tools/envfile.py
# there. A key its .env.example lacks is refused, and an empty value skipped.
vm_put() {
  local vm="$1"
  shift
  python3 -I - "$@" <<'GEN' | vm_ssh "${vm}" "cd ${CHECKOUT}/${vm} && python3 -I -"
import json, os, sys
values = {k: os.environ[k] for k in sys.argv[1:] if os.environ.get(k)}
print("VALUES = %r" % json.dumps(values))
print('''import json, os, sys
sys.path.insert(0, os.path.realpath("../tools"))
from envfile import load, save
values = json.loads(VALUES)
example = load(".env.example")[1]
refused = sorted(k for k in values if k not in example)
if refused:
    sys.exit(".env.example names no %s, so nothing was written." % ", ".join(refused))
if any("\\n" in v or "\\r" in v for v in values.values()):
    sys.exit("A value holds a line break, which .env cannot hold, so nothing was written.")
text, env = load(".env")
changes = [(k, v) for k, v in values.items() if env.get(k) != v]
if changes:
    save(".env", text, changes)
names = [k for k, _ in changes]
if names:
    print("The operator's %s changed here as well." % (" and ".join(names) if len(names) < 3 else ", ".join(names[:-1]) + " and " + names[-1]))''')
GEN
}

drive() {
  local vm="$1" rc=0
  shift
  VM_NAME="${WHAT[${vm}]}" VM_SUDO_PASSWORD="${pass[${vm}]:-}" \
    VM_MULLVAD_ACCOUNT="$([[ "${vm}" != media ]] || printf '%s' "${mullvad}")" \
    stoppable python3 -I scripts/vm-drive.py "${account}@${addr[${vm}]}" "${CHECKOUT}/${vm}" env FROM_PI=1 "$@" || rc=$?
  (( ! rc )) || inside+=("${vm}")
  return "${rc}"
}

# Proxmox's firewall around the VM, printed by the VM directory's own
# proxmox-firewall.sh in a copy of this checkout's, from the values this Pi
# sends the VM and the operator's. Never by the VM itself: the host enforces
# the file where the VM's root cannot reach, and a VM asked for it could
# answer with wider limits.
render_firewall() {
  local vm="$1" t="${work}/fw"
  rm -rf "${t:?}"
  mkdir -p "${t}" && cp -a "../${vm}" ../tools "${t}/" && rm -f "${t}/${vm}/.env" || return 1
  python3 -I ../tools/vm-env.py export "${vm}" 2>"${work}/fw.err" |
    (cd "${t}/${vm}" && python3 -I ../tools/vm-env.py import >/dev/null) || { cat "${work}/fw.err" >&2; return 1; }
  # The stacks require the VM's own secrets, which never leave it, so each
  # value they require and the Pi does not send is a placeholder here. The
  # ports a printer reads come from the stacks and the profiles alone.
  (cd "${t}/${vm}" && python3 -I - "${omada}" <<'FILL') || return 1
import glob, re, sys
sys.path.insert(0, "../tools")
from envfile import load, save
text, env = load(".env")
required = set()
for name in ["compose.yaml"] + sorted(glob.glob("stacks/*.yaml")):
    with open(name, encoding="utf-8") as f:
        required |= set(re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*):?\?", f.read()))
changes = [(k, "held-by-the-vm") for k in sorted(required) if not env.get(k)]
if sys.argv[1]:
    changes.append(("OMADA_DEVICES", sys.argv[1]))
if changes:
    save(".env", text, changes)
FILL
  "${t}/${vm}/scripts/proxmox-firewall.sh" 2>"${work}/fw.err" || { cat "${work}/fw.err" >&2; return 1; }
}

# The firewall written on the host, kept once a fresh login passes through
# it, and put back as it was otherwise.
firewall() {
  local vm="$1" fw old said file="/etc/pve/firewall/${vmid[$1]}.fw"
  fw="$(render_firewall "${vm}")" || return 1
  if [[ "${fw}" != "[OPTIONS]"$'\n'* || "${fw}" != *$'\n'"enable: 1"$'\n'* || "${fw}" != *$'\n'"policy_in: DROP"$'\n'* ||
    "${fw}" != *$'\n'"[IPSET ipfilter-net0]"$'\n'"${addr[${vm}]}"$'\n'* ]]; then
    echo "${vm}/scripts/proxmox-firewall.sh printed no firewall of the estate's for ${addr[${vm}]}, so the host's was left as it was." >&2
    return 1
  fi
  grep -q 'Status: enabled' < <(host_ssh pve-firewall status 2>/dev/null) ||
    echo "The host's firewall is off, so this file takes effect once it is on (docs/08-proxmox.md §8)."
  grep -q '^net0: .*firewall=1' < <(host_ssh qm config "${vmid[${vm}]}" 2>/dev/null) ||
    echo "VM ${vmid[${vm}]}'s network device has Firewall unticked, so this file takes effect once it is ticked: Hardware, Network Device (net0)."
  # An empty file is no firewall, as none is.
  if ! old="$(host_ssh "[ ! -e ${file} ] || cat ${file}")"; then
    echo "${file} could not be read on the host, as ssh says above, so it is as it was." >&2
    return 1
  fi
  if [[ "${old}" == "${fw}" ]]; then
    echo "${file} holds it already."
    return 0
  fi
  trial_old="${old}" trial="${file}"
  if ! printf '%s\n' "${fw}" | host_run "cat >${file}"; then
    ! firewall_back || echo "${file} could not be written on the host, as ssh says above, so it is as it was." >&2
    return 1
  fi
  echo "Wrote ${file}. A fresh login checks it in ${FIREWALL_WAIT} seconds."
  sleep "${FIREWALL_WAIT}"
  if said="$(fresh_login "${account}@${addr[${vm}]}" 2>&1)"; then
    trial=""
    echo "A fresh login passed through it, so it stays."
    return 0
  fi
  printf '%s\n' "${said}" | sed 's/^/  /' >&2
  ! firewall_back ||
    echo "A fresh login failed through ${file}, as ssh says above, so it is as it was. Its rules are in ${vm}/docs/01-proxmox.md, Proxmox's firewall around the VM." >&2
  return 1
}

# vm_setup VM [--reload]: what the VM's make setup and make reload run, for
# its own exit status, which make turns into 2. On 3 it went on past a step the
# VM serves without, and .setup-left has a line for each, with what tries it
# again. Those lines are the VM's words, so nothing but text is taken from
# them. A 3 with no such line is the status of a step that stopped it.
vm_setup() {
  local vm="$1" rc=0 lines
  shift
  drive "${vm}" ./scripts/setup.sh "$@" || rc=$?
  (( rc == 3 )) || return "${rc}"
  lines="$(vm_ssh "${vm}" -n head -c 4000 "${CHECKOUT}/${vm}/.setup-left" 2>/dev/null | LC_ALL=C tr -cd '\n -~')" || lines=""
  [[ -n "${lines}" ]] || return 3
  todo["${vm}"]="${lines}"$'\n'
}

# The media VM is made with Start at boot off, since one that hangs the host
# as it takes its card would hang it at each boot. make transcode proves the
# card first. It runs even where setup went on without it: it may pass by now,
# and Start at boot stays off until it does. With no card there is nothing to
# prove.
start_at_boot() {
  local conf lines boot="ssh root@${host} qm set ${vmid[media]} --onboot 1, on this Pi"
  rest="make transcode, Start at boot and make smoke"
  if ! conf="$(host_ssh qm config "${vmid[media]}")"; then
    leave media "at boot" "${boot}, once make transcode passes"
    return 0
  fi
  if grep -q '^hostpci0:' <<<"${conf}"; then
    step media "make transcode, then Start at boot"
    if ! drive media make transcode; then
      grep -q '^  transcode ' <<<"${todo[media]:-}" || leave media transcode "make transcode"
      grep -qx 'onboot: 1' <<<"${conf}" ||
        leave media "at boot" "${boot}, once make transcode passes. It is off until then"
      return 0
    fi
    lines="$(sed '/^  transcode /d' <<<"${todo[media]:-}")"
    todo[media]=${lines:+${lines}$'\n'}
  else
    step media "Start at boot"
  fi
  rest="Start at boot and make smoke"
  if host_ssh qm set "${vmid[media]}" --onboot 1 >/dev/null; then
    echo "VM ${vmid[media]} starts at boot from now on."
  else
    leave media "at boot" "${boot}"
  fi
}

# The clone, and the checkout that fetches its files, run on a terminal in the
# VM, whose end git takes as a signal, so one cut off here removes what it has
# made. Without one it would go on there, under the next run. ssh reads
# /dev/null, as it would make this terminal raw otherwise, Ctrl-C included. A
# clone its VM stopped in is a repository with no commit, which is made again.
install() {
  local vm="$1" dir="${CHECKOUT}/$1" now moved b="" none="git -C ${CHECKOUT} rev-parse -q --verify HEAD >/dev/null 2>&1; [ \$? = 1 ]"
  step "${vm}" "its checkout of the repository, ${CHECKOUT}"
  if ! vm_ssh "${vm}" -n "[ -d ${CHECKOUT}/.git ] && ! { ${none}; }"; then
    agent_run "${vmid[${vm}]}" sh -c 'install -d -m 0755 "$1" && chown "$2": "$1"' sh "${CHECKOUT}" "${account}" ||
      { echo "The guest agent of VM ${vmid[${vm}]} could not make ${CHECKOUT} ${account}'s." >&2; fail "${vm}" "its checkout"; return 1; }
    [[ -z "${branch}" ]] || b="--branch $(printf '%q' "${branch}")"
    vm_ssh "${vm}" -tt -oLogLevel=ERROR "{ ${none}; } && rm -rf ${CHECKOUT}/.git
GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND='ssh -oBatchMode=yes' git clone -q --filter=blob:none --no-checkout ${b} $(printf '%q' "${url}") ${CHECKOUT}" </dev/null ||
      { fail "${vm}" "its checkout, which git explains above"; return 1; }
  fi
  vm_ssh "${vm}" -tt -oLogLevel=ERROR "cd ${CHECKOUT} && git sparse-checkout set ${vm} tools && { [ -e .git/index ] || git checkout -q; }" </dev/null ||
    { fail "${vm}" "its checkout's directories"; return 1; }
  now="$(vm_ssh "${vm}" -n git -C "${CHECKOUT}" rev-parse HEAD 2>/dev/null)" || now=""
  # Its checkout follows the Pi's to its revision, where git can fast-forward
  # it there, so that a fix pulled on the Pi reaches the VM. git's hint to
  # merge or rebase there would keep the two apart, so it is left out.
  if [[ -n "${rev}" && -n "${now}" && "${now}" != "${rev}" ]]; then
    if ! moved="$(vm_ssh "${vm}" -n "git -C ${CHECKOUT} fetch -q origin && git -C ${CHECKOUT} -c advice.diverging=false merge -q --ff-only ${rev} && git -C ${CHECKOUT} rev-parse HEAD")"; then
      echo "Its checkout stays at ${now:0:12}, as git says above why it cannot move to the Pi's ${rev:0:12}."
    elif [[ "${moved}" == "${rev}" ]]; then
      echo "Its checkout moved from ${now:0:12} to the Pi's ${rev:0:12}."
    else
      echo "Its checkout is at ${moved:0:12}, ahead of the Pi's ${rev:0:12}: git pull on the Pi, then make reload, brings the Pi to it."
    fi
  fi

  step "${vm}" "the Pi's values and the operator's in its .env"
  python3 -I ../tools/vm-env.py export "${vm}" | vm_ssh "${vm}" "cd ${dir} && make -s env-import" ||
    { fail "${vm}" "make env-import"; return 1; }
  case "${vm}" in
    apps) SEARXNG_CONTACT_URL="${searxng}" OMADA_DEVICES="${omada}" vm_put apps SEARXNG_CONTACT_URL OMADA_DEVICES ;;
    renovate) RENOVATE_TOKEN="${token}" vm_put renovate RENOVATE_TOKEN ;;
  esac || { fail "${vm}" "the operator's values in its .env"; return 1; }

  if [[ "${vm}" == media ]] && (( mullvad_new )); then
    step media "a new WireGuard key on the Mullvad account given, in place of its own"
    drive media ./scripts/mullvad.sh --replace || { fail media "its new Mullvad key, which mullvad.sh explains above"; return 1; }
  fi

  step "${vm}" "make setup, its questions answered from here"
  vm_setup "${vm}" || { fail "${vm}" "make setup, which says above what failed"; return 1; }

  step "${vm}" "Proxmox's firewall around it, /etc/pve/firewall/${vmid[${vm}]}.fw"
  firewall "${vm}" || { fail "${vm}" "Proxmox's firewall around it"; return 1; }

  # Installed, though the run may end before the rest of its steps.
  result["${vm}"]=ok
  rest="make smoke"
  mac["${vm}"]="$(host_ssh qm config "${vmid[${vm}]}" 2>/dev/null | sed -n 's/^net0: [a-z0-9]*=\([0-9A-Fa-f:]*\),.*/\1/p')" || true
  [[ "${vm}" != media ]] || start_at_boot
  rest="make smoke"
  step "${vm}" "make smoke"
  drive "${vm}" make smoke || leave "${vm}" smoke "make smoke, once what it names is put right"
  rest=""
}

for vm in "${chosen[@]}"; do
  pending "${vm}" || continue
  install "${vm}" || true
done

# The media VM's dashboard, which has the apps or personal VM to link. It is
# marked as a VM taken is, and keeps what its own last run left.
if (( links )) && [[ "${result[apps]:-}" == ok || "${result[personal]:-}" == ok ]]; then
  addr[media]="$(env_value VM_MEDIA_HOST)"
  step media "its dashboard given the VMs it links" "make proxmox-vm VM=media on this Pi takes its steps again."
  if [[ -e "${VM_LEFT}-media" ]]; then marked=1; else marked=0; : >"${VM_LEFT}-media"; fi
  if ! python3 -I ../tools/vm-env.py export media | vm_ssh media "cd ${CHECKOUT}/media && make -s env-import" ||
    ! vm_setup media --reload; then
    after+=("The media VM's dashboard does not link the new VMs yet, for the reason given above. Once that is put right, make proxmox-vm VM=media on this Pi takes its steps again.")
  elif [[ -n "${todo[media]:-}" ]]; then
    printf '%s' "${todo[media]}" >>"${VM_LEFT}-media"
    after+=("The media VM's dashboard links the new VMs now." "$(print_todo media)")
  elif (( ! marked )); then
    rm -f "${VM_LEFT}-media"
  fi
fi

status=0 stopped=0
for vm in "${chosen[@]}"; do
  [[ "${result[${vm}]:-}" == ok ]] || stopped=1
  [[ -z "${todo[${vm}]:-}" ]] || status=3
done
if (( stopped )); then
  after+=("This Pi's make smoke was left out. It runs once every VM taken is installed.")
else
  # The dashboard's Renovate tiles show what the summary of the pins last read
  # there, and it last ran at the reload above, before the VM held this Pi's
  # key. Its timer runs it every six hours. Once now, so the smoke reads what
  # the dashboard will show: restarted, since a start joins a run already
  # under way, which may have asked the VM too soon.
  if [[ "${result[renovate]:-}" == ok ]]; then
    step "the Pi" "the dashboard's summary of the pins, which now reads the Renovate VM, in a few minutes" \
      "sudo make smoke here was still to come."
    stoppable sudo systemctl restart gateway-updates-summary.service ||
      echo "gateway-updates-summary.service failed: journalctl -u gateway-updates-summary.service says why." >&2
  fi
  step "the Pi" "make smoke, which now checks the VMs as well" "sudo make smoke here takes it again."
  if ! stoppable sudo ./scripts/smoke.sh; then
    after+=("This Pi's make smoke failed, as it says above. What only you can settle, the router's DNS and WG_HOST's record among it, fails it until it is done (docs/01-install.md, Post-install). Then sudo make smoke here, which make proxmox-vm runs again only after a VM it takes.")
  fi
fi
(( ! ${#after[@]} )) || status=3
(( ! stopped )) || status=1

# What the VMs' monitors find was last said before the VMs were up.
step "the Pi" "what Uptime Kuma finds on the VMs now, within a minute"
waiting="$(not_installed)" || waiting=""
sudo ./scripts/uptime-kuma.sh --look --not-installed "${waiting//$'\n'/ }" || true
exit "${status}"
