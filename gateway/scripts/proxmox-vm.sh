#!/usr/bin/env bash
# A LAN VM on the Proxmox host, made and installed from nothing
# (docs/08-proxmox.md §10). Like proxmox-host.sh it travels over SSH from the
# admin machine's checkout and runs on the host as root:
#
#   ssh root@<host> bash -s -- <vm> <address> <user> < gateway/scripts/proxmox-vm.sh
#
#   <vm>        media, apps, personal or renovate: the VM's name, sized as
#               its own docs/01-proxmox.md §1 says
#   <address>   its fixed address, VM_MEDIA_HOST or the like, with or
#               without /<prefix> (vmbr0's by default)
#   <user>      the operator's account
#
#   --gateway <ip>   its default route, the host's by default
#   --dns <ip>       its resolver, DNS_SERVERS, the host's first by default
#   --key '<key>'    a public key for the operator, given again for more.
#                    Root's authorized_keys on the host by default, less the
#                    host's own keys
#   --vmid <n>       the next free one by default
#   --storage <id>   for its disks, local-lvm by default
#   --convert        the apps VM's memory for its convert profile
#   --omada          the apps VM's memory for its omada profile, with
#                    --convert or alone
#   --gpu <address>  the media VM's card, at its PCI address as lspci prints
#                    it, which proxmox-host.sh --gpu has handed to vfio-pci,
#                    or auto for the one display card vfio-pci holds.
#                    Attached once the first boot is done, with Secure Boot
#                    off (media/docs/decisions.md)
#   --data-disk <path>
#                    the media VM's library disk, whole, by its name under
#                    /dev/disk/by-id. The host must use none of it. Left out
#                    of the host's backups, as the library is too big for them
#   --hdd <GiB>      the apps or personal VM's data disk, thin on the host's
#                    HDD, storage hdd, which proxmox-host.sh --hdd makes: 64
#                    by default wherever the host has it, and 0 for none.
#                    Left out of the host's backups like the library
#   --hdd keep       the data disk an earlier VM of the same --vmid left on
#                    storage hdd, the archives on it, attached as it is,
#                    to rebuild after a lost SSD
#   --render <dir>   write the cloud-init files to <dir> and stop, with no
#                    Proxmox needed. tests/proxmox-vm.sh boots them
#
#   ssh root@<host> bash -s -- --survey < gateway/scripts/proxmox-vm.sh
#
# prints what scripts/vm-install.sh asks of the host before it asks the
# operator anything, and changes nothing: whether it can start a VM and
# whether vmbr0 carries one, its VMs and which of them are builds of this
# script's that did not finish, its display cards, whole disks with what
# each holds, and whether it has storage hdd.
#
#   ssh root@<host> bash -s -- --remove <vmid> < gateway/scripts/proxmox-vm.sh
#
# removes a build of this script's that did not finish, stopped first if it
# runs, with its snippets. Its first boot never passed, so it holds nothing
# to keep. Refused for any other VM, and for one holding a volume on storage
# hdd, which qm destroy would free with it.
#
# The disk is Debian 13's cloud image, pinned and checked by its SHA-512.
# Its first boot takes cloud-init's files from a drive Proxmox builds: the
# address, the operator in group sudo with the keys, a password for the
# operator and one for root, OpenSSH from trixie-backports as
# tools/host-packages.sh pins it, and what make setup needs to start. The host
# then checks the guest through its agent and shows its host keys and the two
# passwords, which are nowhere else. Up to there the VM is a build that did
# not finish, so one whose run was cut off is made afresh and never left with
# passwords that nobody saw. The host then turns cloud-init off for good,
# takes the drive away and starts the VM afresh, waiting until its sshd
# listens. A first boot that cannot start the agent, most often one that never
# reached Debian's mirror, powers itself off for the host to see. A VM that
# cannot start at all is removed with its snippets, as nothing is on it yet.
set -euo pipefail

IMAGE_URL="https://cloud.debian.org/images/cloud/trixie/20261217-2695/debian-13-generic-amd64-20261217-2695.qcow2"
IMAGE_SHA512="9f1a8c1fbca490070086a4c815400a9e6da6815aabe14cc855f295177feb51b4d24eb88beeafcd8979231f7b0571b03cea264aa4a1c4eb8e18fcbcf8fb953c96"
IMAGE_DIR=/var/lib/vz/import
SNIPPETS=local
LAN_IF=ens18
BRIDGE=vmbr0
BRIDGE_SYS=/sys/class/net/vmbr0/bridge
VLAN_TAG=1
SSH_FLOOR="1:10.6p2-1~bpo13+1"
PACKAGES=(qemu-guest-agent sudo git make ca-certificates)
FIRST_BOOT_MINUTES=20
SECOND_BOOT_MINUTES=5
KEY_TYPES='ssh-mldsa44-ed25519|ssh-ed25519|sk-ssh-ed25519@openssh\.com|ecdsa-sha2-nistp(256|384|521)|sk-ecdsa-sha2-nistp256@openssh\.com|ssh-rsa'
RSA_MIN=3072
SYS=/sys
PROC=/proc
KVM=/dev/kvm
QEMU_RUN=/var/run/qemu-server
CONSOLE_DIR=/var/log

usage() {
  echo "usage: proxmox-vm.sh <media|apps|personal|renovate> <address>[/<prefix>] <user> [--gateway <ip>] [--dns <ip>]" >&2
  echo "       [--key '<public key>']... [--vmid <n>] [--storage <id>] [--convert] [--omada] [--render <dir>]" >&2
  echo "       [--gpu <address> | auto] [--data-disk /dev/disk/by-id/<disk>] [--hdd <GiB> | keep]" >&2
  echo "       proxmox-vm.sh --survey" >&2
  echo "       proxmox-vm.sh --remove <vmid>" >&2
  echo "       proxmox-vm.sh --wipe /dev/disk/by-id/<disk>" >&2
  exit 2
}
die() { printf '%s\n' "$*" >&2; exit 1; }

# Why this host can start no VM, or nothing where it can. qemu-server starts
# none without /dev/kvm (kvm_version() in QemuServer.pm), which the kernel
# makes once kvm_amd or kvm_intel loads, and the kernel takes the svm or vmx
# flag away while the firmware has the feature off (amd.c and feat_ctl.c), so
# the flag tells the firmware from the module. proxmox-host.sh --check says
# the same, and tools/estate.py check holds the two copies alike.
no_kvm() {
  local vendor flag feature module setting
  [[ ! -c "${KVM}" ]] || return 0
  vendor="$(sed -n '/^vendor_id[[:space:]]*:[[:space:]]*/{s///p;q;}' "${PROC}/cpuinfo" 2>/dev/null)" || vendor=""
  case "${vendor}" in
    AuthenticAMD | HygonGenuine) flag=svm feature=SVM module=kvm_amd setting="SVM Mode" ;;
    GenuineIntel) flag=vmx feature=VT-x module=kvm_intel setting="Intel Virtualization Technology" ;;
    *)
      echo "${KVM} is missing. Turn the processor's virtualisation on in the firmware's setup (docs/08-proxmox.md §2)"
      return 0 ;;
  esac
  if grep -qE "^flags[[:space:]]*:.* ${flag}( |\$)" "${PROC}/cpuinfo" 2>/dev/null; then
    echo "${KVM} is missing, though the processor offers ${feature}. ${module} is not loaded, and modprobe ${module} says why"
  else
    echo "${KVM} is missing, as ${feature} is off in the firmware. Turn on ${setting} in its setup (docs/08-proxmox.md §2)"
  fi
}

# Whether vmbr0 carries a LAN VM, a word and then why, for any but yes: yes,
# unaware or missing. Each VM takes VLAN tag 1, which keeps it in VLAN 1,
# untagged on the wire, on a VLAN-aware bridge alone. On one that is not,
# Proxmox puts it on vmbr0v1 over nic0.1, so its traffic leaves tagged and the
# untagged replies never reach it (docs/decisions.md). proxmox-host.sh makes
# the bridge VLAN-aware.
bridge_state() {
  if [[ ! -d "${BRIDGE_SYS}" ]]; then
    printf 'missing\tthere is no bridge %s here, which every VM is on and which Proxmox'"'"'s installer makes (docs/08-proxmox.md §5)\n' "${BRIDGE}"
  elif [[ "$(cat "${BRIDGE_SYS}/vlan_filtering" 2>/dev/null)" != 1 ]]; then
    printf 'unaware\t%s is not VLAN-aware, so a VM'"'"'s VLAN tag 1 would send its traffic tagged and the VM would reach nothing. make proxmox-host makes it VLAN-aware (docs/08-proxmox.md §5)\n' "${BRIDGE}"
  else
    echo yes
  fi
}

# The paths of the estate's snippets that the VM's settings, qm config's
# output, name in cicustom, as a build of this script's names them until its
# first boot passes.
own_snippets() {
  local file
  while read -r file; do
    [[ "${file}" =~ ^estate-[a-z]+-(user|network)\.yaml$ ]] || continue
    pvesm path "${SNIPPETS}:snippets/${file}"
  done < <(sed -n 's/^cicustom: //p' <<<"$1" | tr ',' '\n' | sed -n "s#^[a-z]*=${SNIPPETS}:snippets/##p")
}
unfinished() { [[ -n "$(own_snippets "$1")" ]]; }

# A build of this script's that did not finish, stopped if it runs, then
# removed with its snippets. qm destroy frees the volumes the VM's settings
# name and it owns, never a disk given whole, and with
# --destroy-unreferenced-disks 0 no other volume of its ID, such as a data
# disk kept on storage hdd (destroy_vm in qemu-server's QemuServer.pm).
remove_vm() {
  local id="$1" conf name held snippets
  conf="$(qm config "${id}" 2>/dev/null)" || die "No VM ${id} is on this host: qm list lists them."
  name="$(sed -n 's/^name: //p' <<<"${conf}")"
  unfinished "${conf}" ||
    die "VM ${id}, ${name:-unnamed}, is no build of this script's that did not finish, so it is left as it is."
  held="$(sed -nE 's/^((scsi|sata|virtio|ide|efidisk|tpmstate|unused)[0-9]+): (hdd:[^,]+).*/\3 as \1/p' <<<"${conf}" | paste -sd ',' | sed 's/,/, /g')"
  [[ -z "${held}" ]] ||
    die "VM ${id} holds ${held} on storage hdd, which qm destroy would free with it, so it is left as it is."
  mapfile -t snippets < <(own_snippets "${conf}")
  if grep -q 'status: running' < <(qm status "${id}" 2>/dev/null); then
    qm stop "${id}" >/dev/null
  fi
  qm destroy "${id}" --purge 1 --destroy-unreferenced-disks 0 >/dev/null
  (( ${#snippets[@]} == 0 )) || rm -f -- "${snippets[@]}"
  echo "Removed VM ${id}, ${name}, a build that did not finish, with its snippets."
}

# The host's whole disks, a line each, its fields by tabs: the first name
# under /dev/disk/by-id, the kernel's name, size and model, and "host" where
# the host holds the disk itself, mounted or a member of LVM, ZFS, RAID or
# swap, or "free".
host_disks() {
  local l real seen=" " use about
  for l in /dev/disk/by-id/*; do
    [[ -b "${l}" && "${l}" != *-part[0-9]* ]] || continue
    real="$(readlink -f "${l}")" || continue
    [[ "${seen}" != *" ${real} "* && "$(lsblk -ndro TYPE "${real}" 2>/dev/null)" == disk ]] || continue
    seen+="${real} "
    use=free
    if grep -qvx '' < <(lsblk -nro MOUNTPOINT "${real}" 2>/dev/null) ||
      grep -qxE 'LVM2_member|zfs_member|linux_raid_member|swap' < <(lsblk -nro FSTYPE "${real}" 2>/dev/null); then
      use=host
    fi
    about="$(lsblk -ndo SIZE,MODEL "${real}" 2>/dev/null | sed 's/^ *//; s/ *$//; s/  */ /g')" || about=""
    printf '%s\t%s\t%s\t%s\n' "${l}" "${real}" "${about:--}" "${use}"
  done
}

# What the whole disk at $1 holds, two fields by a tab. The first is its
# class. blank holds nothing. table holds a partition table with no partition
# in it, which storage hdd takes as blank. media holds a filesystem labelled
# media, which the media VM's setup keeps. other holds anything else. The
# second says what it holds in words, a lone hyphen for nothing. wipefs reads
# the disk's own signatures off it, as proxmox-host.sh's --hdd does, and a
# disk it cannot read is taken to hold something.
disk_holds() {
  local real="$1" all sigs class=other i text="" names=() types=() labels=() words=()
  mapfile -t names < <(lsblk -nrpo NAME "${real}" 2>/dev/null)
  mapfile -t types < <(lsblk -nro FSTYPE "${real}" 2>/dev/null)
  mapfile -t labels < <(lsblk -nro LABEL "${real}" 2>/dev/null)
  if ! all="$(wipefs --noheadings --output TYPE "${real}" 2>/dev/null)"; then
    printf 'other\tsignatures wipefs could not read\n'
    return 0
  fi
  sigs="$(sort -u <<<"${all}" | { grep -vxE 'PMBR|gpt|dos|' || true; } | paste -sd ',' | sed 's/,/, /g')"
  if (( ${#names[@]} <= 1 )) && [[ -z "${sigs}" ]]; then
    if [[ -z "${all}" ]]; then printf 'blank\t-\n'; else printf 'table\tan empty partition table\n'; fi
    return 0
  fi
  [[ -z "${sigs}" ]] || words+=("${sigs}${labels[0]:+ labelled ${labels[0]}}")
  for (( i = 1; i < ${#names[@]}; i++ )); do
    words+=("${names[i]##*/} (${types[i]:-no filesystem}${labels[i]:+, labelled ${labels[i]}})")
  done
  for (( i = 0; i < ${#labels[@]}; i++ )); do [[ "${labels[i]}" != media ]] || class=media; done
  for (( i = 0; i < ${#words[@]}; i++ )); do
    if (( i == 0 )); then text="${words[i]}"
    elif (( i == ${#words[@]} - 1 )); then text+=" and ${words[i]}"
    else text+=", ${words[i]}"; fi
  done
  printf '%s\t%s\n' "${class}" "$(tr -cd '[:print:]' <<<"${text}")"
}

# The host's VMs, as qm lists them. It fails while /etc/pve is not up yet, soon
# after the host starts, and no list would read as a host with no VM: each
# would be offered to be made again, and its disks as free.
vm_list() {
  qm list || die "qm list fails on this host, so which VMs it holds, and which disks are theirs, is not known. Run this again once qm list answers."
}

# Each disk of the host's that a guest's settings name, as the guest's ID, a
# tab and the whole disk, by whichever of its names and whether the guest has
# the disk or a partition of it. A disk gone from the host resolves to nothing.
guest_disks() {
  local vms id dev real parent
  vms="$(vm_list)" || return 1
  {
    while read -r id _; do
      [[ "${id}" =~ ^[0-9]+$ ]] || continue
      qm config "${id}" 2>/dev/null | sed "s/^/${id} /" || true
    done <<<"${vms}"
    for dev in /etc/pve/lxc/*.conf; do
      [[ -e "${dev}" ]] || continue
      id="${dev##*/}"
      sed -e '/^\[/,$d' -e "s/^/${id%.conf} /" "${dev}"
    done
  } | sed -nE 's#^([0-9]+) [a-z]+[0-9]+: ([a-z]+=)?(/dev/[^,[:space:]]+).*#\1 \3#p' | while read -r id dev; do
    real="$(readlink -f "${dev}" 2>/dev/null)" && [[ -n "${real}" ]] || continue
    parent="$(lsblk -ndro PKNAME "${real}" 2>/dev/null)" || parent=""
    printf '%s\t%s\n' "${id}" "${parent:+/dev/}${parent:-${real}}"
  done
}
# The guest that has the whole disk at $1, if one does.
guest_of() {
  local all
  all="$(guest_disks)" || exit 1
  awk -F '\t' -v d="$1" '$2 == d { print $1; exit }' <<<"${all}"
}

# A whole disk neither the host nor any VM holds, wiped of every signature,
# its partitions' first and then its own, so that storage hdd or the media
# VM's setup takes it as blank. Refused, with nothing changed, for any other.
wipe_disk() {
  local name="$1" real l r about use="" id d h i held="" class holds parts=()
  [[ "${name}" == /dev/disk/by-id/* && "${name#/dev/disk/by-id/}" =~ ^[A-Za-z0-9._:-]+$ && "${name}" != *-part[0-9]* ]] ||
    die "'${name}' is not a whole disk by its name under /dev/disk/by-id."
  real="$(readlink -f "${name}")"
  while IFS=$'\t' read -r l r about use; do
    [[ "${r}" == "${real}" ]] && break
    use=""
  done < <(host_disks)
  [[ -n "${use}" ]] || die "${name} is no whole disk here."
  [[ "${use}" == free ]] || die "${name} is the host's own, mounted or in use by it, so it is not wiped."
  id="$(guest_of "${real}")" || exit 1
  [[ -z "${id}" ]] || die "${name} is VM ${id}'s, so it is not wiped."
  mapfile -t parts < <(lsblk -nrpo NAME "${real}" 2>/dev/null)
  for d in "${parts[@]}"; do
    for h in "${SYS}/class/block/${d##*/}/holders"/*; do [[ ! -e "${h}" ]] || held+=" ${h##*/}"; done
  done
  [[ -z "${held}" ]] || die "${name} is held by${held}, so it is not wiped."
  IFS=$'\t' read -r class holds < <(disk_holds "${real}")
  if [[ "${class}" == blank ]]; then echo "${name} is blank already."; return 0; fi
  for (( i = ${#parts[@]} - 1; i >= 1; i-- )); do wipefs -q -a "${parts[i]}"; done
  wipefs -q -a "${real}"
  udevadm settle 2>/dev/null || true
  echo "Wiped ${name}, which held ${holds}."
}

# What --survey prints, a fact a line, its fields by tabs, a field lacking a
# value given as -, since read joins empty fields between tabs:
#   kvm   <yes or no> <why not, for no>
#   bridge <yes, unaware or missing, whether vmbr0 carries a LAN VM> <why,
#         for any but yes>
#   vm    <vmid> <name> <status> <net0's MAC> <unfinished, for a build of
#         this script's whose first boot never passed, or ->
#   card  <PCI address> <NVIDIA, Intel, AMD or other> <driver or none> <boot_vga>
#   disk  <by-id name> <kernel's name> <size and model> <free, host or vm <vmid>>
#         <blank, table, media or other> <what it holds, in words>, the last
#         two a lone hyphen each for a disk that is not free
#   hdd   <yes or no>
#   volume <vmid> <the VM's name, or a dash for one made before that was kept>
#         <size>, for each data disk on storage hdd whose VM is gone
survey() {
  local vms id name status conf mac left d drv maker l real about use why holds taken vol size
  local -A attached=()
  vms="$(vm_list)" || exit 1
  why="$(no_kvm)"
  if [[ -z "${why}" ]]; then printf 'kvm\tyes\n'; else printf 'kvm\tno\t%s\n' "${why}"; fi
  printf 'bridge\t%s\n' "$(bridge_state)"
  while read -r id name status _; do
    [[ "${id}" =~ ^[0-9]+$ ]] || continue
    conf="$(qm config "${id}" 2>/dev/null)" || conf=""
    mac="$(sed -n 's/^net0: [a-z0-9]*=\([0-9A-Fa-f:]*\),.*/\1/p' <<<"${conf}")"
    left=-
    ! unfinished "${conf}" || left=unfinished
    printf 'vm\t%s\t%s\t%s\t%s\t%s\n' "${id}" "${name}" "${status}" "${mac:--}" "${left}"
  done <<<"${vms}"
  taken="$(guest_disks)" || exit 1
  while IFS=$'\t' read -r id real; do
    [[ -z "${real}" ]] || attached["${real}"]="${id}"
  done <<<"${taken}"
  for d in "${SYS}"/bus/pci/devices/*.0; do
    [[ "$(cat "${d}/class" 2>/dev/null)" == 0x03* ]] || continue
    case "$(cat "${d}/vendor" 2>/dev/null)" in
      0x10de) maker=NVIDIA ;;
      0x8086) maker=Intel ;;
      0x1002) maker=AMD ;;
      *) maker=other ;;
    esac
    drv="$(readlink "${d}/driver" 2>/dev/null)" || drv=none
    printf 'card\t%s\t%s\t%s\t%s\n' "${d##*/}" "${maker}" "${drv##*/}" "$(cat "${d}/boot_vga" 2>/dev/null || echo 0)"
  done
  while IFS=$'\t' read -r l real about use; do
    [[ -z "${attached[${real}]:-}" ]] || use="vm ${attached[${real}]}"
    holds="$(printf -- '-\t-')"
    [[ "${use}" != free ]] || holds="$(disk_holds "${real}")"
    printf 'disk\t%s\t%s\t%s\t%s\t%s\n' "${l}" "${real}" "${about}" "${use}" "${holds}"
  done < <(host_disks)
  if pvesm status --storage hdd >/dev/null 2>&1; then printf 'hdd\tyes\n'; else printf 'hdd\tno\n'; fi
  while read -r vol size id; do
    [[ ! -e "/etc/pve/qemu-server/${id}.conf" && ! -e "/etc/pve/lxc/${id}.conf" ]] && ! qm status "${id}" >/dev/null 2>&1 || continue
    name="$(lvs --noheadings -o lv_tags "hdd/${vol#hdd:}" 2>/dev/null | grep -oE 'estate-[a-z]+' | head -n 1 || true)"
    name="${name:--}"
    printf 'volume\t%s\t%s\t%s\n' "${id}" "${name#estate-}" "$(numfmt --to=iec "${size}")"
  done < <(pvesm list hdd 2>/dev/null | awk 'NR > 1 && $NF ~ /^[0-9]+$/ { print $1, $(NF - 1), $NF }')
}

if [[ "${1:-}" == --survey ]]; then
  (( $# == 1 )) || usage
  [[ $EUID -eq 0 ]] || die "Run as root, as ssh root@ does."
  command -v qm >/dev/null && command -v pvesm >/dev/null || die "This is no Proxmox host: qm or pvesm is missing."
  survey
  exit 0
fi
if [[ "${1:-}" == --remove ]]; then
  (( $# == 2 )) && [[ "$2" =~ ^[1-9][0-9]{2,8}$ ]] || usage
  [[ $EUID -eq 0 ]] || die "Run as root, as ssh root@ does."
  command -v qm >/dev/null && command -v pvesm >/dev/null || die "This is no Proxmox host: qm or pvesm is missing."
  remove_vm "$2"
  exit 0
fi
if [[ "${1:-}" == --wipe ]]; then
  (( $# == 2 )) || usage
  [[ $EUID -eq 0 ]] || die "Run as root, as ssh root@ does."
  command -v qm >/dev/null || die "This is no Proxmox host: qm is missing."
  wipe_disk "$2"
  exit 0
fi

gateway="" dns="" vmid="" storage=local-lvm convert=0 omada=0 render="" mac="" gpu="" data_disk="" hdd="" keys=() args=()
while (( $# )); do
  case "$1" in
    --convert) convert=1; shift; continue ;;
    --omada) omada=1; shift; continue ;;
    --gateway | --dns | --key | --vmid | --storage | --render | --mac | --gpu | --data-disk | --hdd) [[ $# -ge 2 && -n "$2" ]] || usage ;;
    -*) usage ;;
    *) args+=("$1"); shift; continue ;;
  esac
  case "$1" in
    --gateway) gateway="$2" ;;
    --dns) dns="$2" ;;
    --key) keys+=("$2") ;;
    --vmid) vmid="$2" ;;
    --storage) storage="$2" ;;
    --render) render="$2" ;;
    --mac) mac="$2" ;;
    --gpu) gpu="$2" ;;
    --data-disk) data_disk="$2" ;;
    --hdd) hdd="$2" ;;
  esac
  shift 2
done
(( ${#args[@]} == 3 )) || usage
vm="${args[0]}" address="${args[1]}" user="${args[2]}"

case "${vm}" in
  media) cores=4 memory=6144 balloon=0 disk=64 onboot=0 ;;
  apps) cores=2 memory=2048 balloon=1024 disk=32 onboot=1 ;;
  personal) cores=2 memory=3072 balloon=2048 disk=32 onboot=1 ;;
  renovate) cores=1 memory=1536 balloon=512 disk=16 onboot=1 ;;
  *) die "No VM is called '${vm}': media, apps, personal or renovate." ;;
esac
if (( convert )); then
  [[ "${vm}" == apps ]] || die "--convert is the apps VM's alone."
  memory=3072 balloon=2048
fi
if (( omada )); then
  [[ "${vm}" == apps ]] || die "--omada is the apps VM's alone."
  memory=$(( memory + 2048 )) balloon=$(( balloon + 2048 ))
fi
slot="" card=""
if [[ -n "${gpu}" ]]; then
  [[ "${vm}" == media ]] || die "--gpu is the media VM's alone."
  if [[ "${gpu}" == auto ]]; then
    held=()
    for d in "${SYS}"/bus/pci/devices/*.0; do
      [[ "$(cat "${d}/class" 2>/dev/null)" == 0x03* && "$(readlink "${d}/driver" 2>/dev/null)" == */vfio-pci ]] && held+=("${d##*/}")
    done
    (( ${#held[@]} )) ||
      die "--gpu auto found no display card on vfio-pci: proxmox-host.sh --gpu auto hands the card over, and the host's next boot gives it to vfio-pci."
    (( ${#held[@]} == 1 )) ||
      die "--gpu auto found ${#held[@]} display cards on vfio-pci (${held[*]}): give the media VM's, --gpu 01:00 or the like."
    gpu="${held[0]%.0}"
    echo "--gpu auto: the card at ${gpu}, which vfio-pci holds."
  fi
  [[ "${gpu,,}" =~ ^(([0-9a-f]{4}):)?([0-9a-f]{2}):([0-9a-f]{2})(\.[0-7])?$ ]] ||
    die "'${gpu}' is no PCI address. lspci prints the card's as 01:00.0, and --gpu takes 01:00 for all of its functions."
  slot="${BASH_REMATCH[2]:-0000}:${BASH_REMATCH[3]}:${BASH_REMATCH[4]}"
  fns=()
  for d in "${SYS}/bus/pci/devices/${slot}".[0-7]; do [[ -e "${d}" ]] && fns+=("${d##*/}"); done
  (( ${#fns[@]} )) || die "No device is at ${slot} here: lspci -nn | grep -iE 'vga|3d|display' lists the cards and their addresses."
  [[ "$(cat "${SYS}/bus/pci/devices/${fns[0]}/class")" == 0x03* ]] ||
    die "${fns[0]} is no display card: lspci -nn | grep -iE 'vga|3d|display' lists the cards and their addresses."
  case "$(cat "${SYS}/bus/pci/devices/${fns[0]}/vendor")" in
    0x10de) card=NVIDIA ;;
    0x8086) card=Intel ;;
    0x1002) card=AMD ;;
    *) die "The card at ${slot} is not NVIDIA's, Intel's or AMD's, the makers media/compose.gpu-*.yaml serve." ;;
  esac
fi
if [[ -n "${hdd}" ]]; then
  [[ "${vm}" == apps || "${vm}" == personal ]] ||
    die "--hdd is the apps and personal VMs' alone. The media VM takes a whole disk by --data-disk."
  if [[ "${hdd}" == keep ]]; then
    [[ -n "${vmid}" ]] || die "--hdd keep needs --vmid, the ID in the kept disk's name, vm-<vmid>-disk-0."
  else
    [[ "${hdd}" =~ ^(0|[1-9][0-9]{0,3})$ ]] || die "--hdd takes the data disk's size in GiB, 4096 at most, 0 for none, or keep."
    (( hdd <= 4096 )) || die "--hdd takes the data disk's size in GiB, 4096 at most, 0 for none, or keep."
  fi
fi
# The host's whole disks by their names under /dev/disk/by-id, each with its
# kernel name, size and model, and whether the host itself holds it: one name
# a disk, after the line the message gives. With a name the kernel gave a
# disk, that disk's name there alone.
disk_help() {
  local l real about use own list=""
  while IFS=$'\t' read -r l real about use; do
    if [[ "$1" != /dev/disk/by-id/* && "$(readlink -f "$1")" == "${real}" ]]; then
      echo "$1 is ${l} there: give that."
      return 0
    fi
    own=""
    [[ "${use}" != host ]] || own=", the host's own"
    [[ "${about}" != - ]] || about=""
    list+=$'\n'"  ${l} (${real}${about:+, ${about}}${own})"
  done < <(host_disks)
  if [[ -n "${list}" ]]; then echo "The host's whole disks, by those names:${list}"
  else echo "ls -l /dev/disk/by-id/ | grep -v part lists them."; fi
}
if [[ -n "${data_disk}" ]]; then
  [[ "${vm}" == media ]] || die "--data-disk is the media VM's alone."
  [[ "${data_disk}" =~ ^/dev/disk/by-id/[A-Za-z0-9._:-]+$ && "${data_disk}" != *-part[0-9]* ]] ||
    die "'${data_disk}' is not a whole disk under /dev/disk/by-id, whose names stay the same from boot to boot. $(disk_help "${data_disk}")"
fi
[[ "${user}" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "${user}" != root && "${user}" != debian ]] ||
  die "'${user}' is no name for the operator: lower case letters, digits, _ and -, starting with a letter, and not root."

ipv4_re='^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$'
ip_int() { local IFS=. a b c d; read -r a b c d <<<"$1"; echo $(( (a << 24) | (b << 16) | (c << 8) | d )); }

ip="${address%/*}"
prefix=""
[[ "${address}" == */* ]] && prefix="${address#*/}"
[[ "${ip}" =~ ${ipv4_re} ]] || die "'${ip}' is no IPv4 address."
# The LAN's prefix: that of the bridge's own address on the network that
# holds the VM's, or of the kernel's route there. A /31 or /32, such as an
# address routed to the host beside its own, holds no LAN and is passed over.
lan_prefix() {
  local net a p m
  while read -r net; do
    a="${net%/*}" p="${net#*/}"
    [[ "${net}" == */* && "${a}" =~ ${ipv4_re} && "${p}" =~ ^[0-9]+$ ]] && (( p >= 8 && p <= 30 )) || continue
    m=$(( (0xffffffff << (32 - p)) & 0xffffffff ))
    if (( ($(ip_int "${ip}") & m) == ($(ip_int "${a}") & m) )); then echo "${p}"; return 0; fi
  done < <(ip -4 -o addr show dev "${BRIDGE}" 2>/dev/null | awk '{for (i = 3; i < NF; i++) if ($i == "inet") print $(i + 1)}'
    ip -4 route show dev "${BRIDGE}" scope link 2>/dev/null | awk '{print $1}')
  return 1
}
if [[ -z "${prefix}" ]] && ! prefix="$(lan_prefix)"; then
  bridge_addrs="$(ip -4 -o addr show dev "${BRIDGE}" 2>/dev/null | awk '{for (i = 3; i < NF; i++) if ($i == "inet") {printf "%s%s", s, $(i + 1); s = ", "}}')"
  [[ -n "${bridge_addrs}" ]] || die "${BRIDGE} has no IPv4 address here to take the prefix from: give the address as ${ip}/<prefix>."
  die "${BRIDGE} holds ${bridge_addrs}, and none of it is a LAN that holds ${ip}, so the VM's prefix cannot be taken from it." \
    "Give the address as ${ip}/<prefix>, ${ip}/24 on most home networks. A host that holds its own address as /32 reaches" \
    "the LAN through the router alone: give ${BRIDGE}'s address line in /etc/network/interfaces the LAN's prefix, then" \
    "ifreload -a (docs/08-proxmox.md §5)."
fi
[[ "${prefix}" =~ ^[0-9]+$ ]] && (( prefix >= 8 && prefix <= 30 )) || die "/${prefix} is no prefix for a LAN address."
[[ -n "${gateway}" ]] ||
  gateway="$(ip -4 route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") {print $(i + 1); exit}}')"
[[ "${gateway}" =~ ${ipv4_re} ]] || die "No default route to give the VM: name it with --gateway."
[[ -n "${dns}" ]] ||
  dns="$(awk '$1 == "nameserver" && $2 ~ /^[0-9.]+$/ && $2 !~ /^127\./ {print $2; exit}' /etc/resolv.conf 2>/dev/null)"
[[ "${dns}" =~ ${ipv4_re} ]] || die "No resolver to give the VM: name DNS_SERVERS's address with --dns."
mask=$(( (0xffffffff << (32 - prefix)) & 0xffffffff ))
(( ($(ip_int "${ip}") & mask) == ($(ip_int "${gateway}") & mask) )) ||
  die "${gateway}, the default route, is outside ${ip}/${prefix}."
[[ "${ip}" != "${gateway}" ]] || die "${ip} is the default route's own address."
domain="$(hostname -d 2>/dev/null || true)"
tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
[[ -n "${tz}" ]] || tz="$(cat /etc/timezone 2>/dev/null || echo Etc/UTC)"

# One key the estate's SSH policy takes, as type, key and comment, or nothing.
take_key() {
  local line bits
  line="$(grep -oE "(${KEY_TYPES}) [A-Za-z0-9+/]+={0,3}( [^ ].*)?$" <<<"$1" | head -n 1)" || return 0
  [[ -n "${line}" ]] || return 0
  if [[ "${line}" == ssh-rsa\ * ]]; then
    bits="$(ssh-keygen -l -f <(printf '%s\n' "${line}") 2>/dev/null | awk '{print $1}')"
    [[ "${bits}" =~ ^[0-9]+$ ]] && (( bits >= RSA_MIN )) || return 0
  fi
  printf '%s\n' "${line}"
}
own_keys() { cat /root/.ssh/id_*.pub /etc/ssh/ssh_host_*_key.pub 2>/dev/null | awk '{print $2}'; return 0; }

taken=()
if (( ${#keys[@]} )); then
  for k in "${keys[@]}"; do
    line="$(take_key "${k}")"
    [[ -n "${line}" ]] || die "The policy takes no such key: ${k:0:40}... ML-DSA-44 with Ed25519, Ed25519, ECDSA or RSA of ${RSA_MIN} bits or more."
    taken+=("${line}")
  done
else
  own="$(own_keys)"
  while IFS= read -r k; do
    [[ -n "${k}" && "${k}" != \#* ]] || continue
    line="$(take_key "${k}")"
    [[ -n "${line}" ]] || continue
    body="$(awk '{print $2}' <<<"${line}")"
    grep -qxF -- "${body}" <<<"${own}" && continue
    taken+=("${line}")
  done </root/.ssh/authorized_keys 2>/dev/null || true
fi
(( ${#taken[@]} )) || die "No key for the operator: root's authorized_keys here holds none the policy takes. Give one with --key."

yaml_quote() { printf "'%s'" "${1//\'/\'\'}"; }

# A password of 24 letters and digits in groups of four, about 119 bits,
# with no 0, o, 1, l or i to misread at the console.
new_password() {
  local raw
  raw="$(openssl rand -base64 96 | tr -dc 'abcdefghjkmnpqrstuvwxyz23456789' | cut -c1-24)"
  (( ${#raw} == 24 )) || die "openssl gave too few random characters."
  sed -E 's/(.{4})/\1-/g; s/-$//' <<<"${raw}"
}
hash_password() { printf '%s\n' "$1" | openssl passwd -6 -stdin; }

command -v openssl >/dev/null || die "openssl is missing here."
operator_password="$(new_password)"
root_password="$(new_password)"
operator_hash="$(hash_password "${operator_password}")"
root_hash="$(hash_password "${root_password}")"

# What a first boot that could not install the guest agent prints to its
# console before it powers off, for the host to read: the address it holds,
# whether the gateway and an on-link resolver answer its ARP, whether the
# resolver looks Debian's mirror up, and whether a connection opens to the
# mirror, or to the proxy apt goes through where it has one.
probe_text() {
  sed -e "s/@IF@/${LAN_IF}/g" -e "s/@GW@/${gateway}/g" -e "s/@DNS@/${dns}/g" <<'EOF'
if ! dpkg-query -W -f='${Status}' qemu-guest-agent 2>/dev/null | grep -q 'ok installed'; then
  say() { echo "selfhost-probe: $*"; }
  say "address $(ip -4 -o addr show dev @IF@ 2>/dev/null | awk '{print $4; exit}')"
  for h in @GW@ @DNS@; do
    ip route get "$h" 2>/dev/null | grep -q ' via ' && continue
    bash -c "echo >/dev/udp/$h/9" 2>/dev/null
    sleep 3
    if ip neigh show "$h" | grep -q lladdr; then say "neighbour $h yes"; else say "neighbour $h no"; fi
  done
  target="$(apt-config dump 2>/dev/null | sed -n 's|^Acquire::https\{0,1\}::Proxy "[a-z]*://\([^@/"]*@\)\{0,1\}\([^/"]*\).*|\2|p' | head -n 1)"
  if [ -z "$target" ]; then
    if getent ahostsv4 deb.debian.org >/dev/null; then say "lookup yes"; else say "lookup no"; fi
    target=deb.debian.org:80
  fi
  case "$target" in *:*) ;; *) target="$target:80" ;; esac
  if timeout 10 bash -c "exec 3<>/dev/tcp/${target%:*}/${target##*:}" 2>/dev/null; then say "connect $target yes"
  else say "connect $target no"; fi
fi
EOF
}

user_data() {
  local k fqdn=""
  [[ -n "${domain}" ]] && fqdn="${vm}.${domain}"
  echo "#cloud-config"
  echo "hostname: ${vm}"
  [[ -z "${fqdn}" ]] || echo "fqdn: ${fqdn}"
  echo "manage_etc_hosts: true"
  echo "timezone: ${tz}"
  echo "users:"
  echo "  - name: ${user}"
  echo "    groups: [sudo]"
  echo "    shell: /bin/bash"
  echo "    lock_passwd: false"
  echo "    hashed_passwd: $(yaml_quote "${operator_hash}")"
  echo "chpasswd:"
  echo "  expire: false"
  echo "  users:"
  echo "    - {name: root, type: hash, password: $(yaml_quote "${root_hash}")}"
  echo "disable_root: true"
  echo "ssh_pwauth: false"
  echo "write_files:"
  echo "  - path: /etc/apt/preferences.d/selfhost-backports"
  echo "    permissions: '0644'"
  echo "    content: |"
  echo "      # Written at the VM's first boot by gateway/scripts/proxmox-vm.sh, and"
  echo "      # again by tools/host-packages.sh at setup's packages step: OpenSSH"
  echo "      # from trixie-backports, which the cloud image's sources carry."
  echo "      Package: src:openssh"
  echo "      Pin: release n=trixie-backports"
  echo "      Pin-Priority: 990"
  if [[ "${card}" == NVIDIA ]]; then
    echo "  - path: /etc/modprobe.d/selfhost-nouveau.conf"
    echo "    permissions: '0644'"
    echo "    content: |"
    echo "      # Written at the VM's first boot by gateway/scripts/proxmox-vm.sh: the"
    echo "      # card passed through is left for NVIDIA's driver, which media's gpu"
    echo "      # step installs, so it loads without a reboot first."
    echo "      blacklist nouveau"
    echo "      options nouveau modeset=0"
  fi
  # Not ssh_authorized_keys: cloud-init 25.1 drops every key of a type it
  # does not know, ML-DSA-44 among them, without a word.
  echo "  - path: /home/${user}/.ssh/authorized_keys"
  echo "    owner: '${user}:${user}'"
  echo "    permissions: '0600'"
  echo "    defer: true"
  echo "    content: |"
  for k in "${taken[@]}"; do echo "      ${k}"; done
  echo "package_update: true"
  echo "package_upgrade: true"
  echo "packages:"
  printf '  - %s\n' "${PACKAGES[@]}"
  echo "runcmd:"
  echo "  - [chown, '${user}:${user}', /home/${user}/.ssh]"
  echo "  - [chmod, '0700', /home/${user}/.ssh]"
  [[ "${card}" != NVIDIA ]] || echo "  - [update-initramfs, -u, -k, all]"
  echo "  - |"
  probe_text | sed 's/^/    /'
  echo "  - [systemctl, start, qemu-guest-agent.service]"
  echo "power_state:"
  echo "  mode: poweroff"
  echo "  message: 'The guest agent is not running, so this first boot powers off for the host to see.'"
  echo "  condition: '! systemctl is-active --quiet qemu-guest-agent.service'"
}

network_config() {
  cat <<EOF
network:
  version: 2
  ethernets:
    lan:
      match:
        macaddress: '${mac,,}'
      set-name: ${LAN_IF}
      addresses: [${ip}/${prefix}]
      routes:
        - to: default
          via: ${gateway}
      nameservers:
        addresses: [${dns}]
EOF
  [[ -z "${domain}" ]] || echo "        search: [${domain}]"
  cat <<EOF
      dhcp4: false
      dhcp6: false
      accept-ra: false
EOF
}

show_passwords() {
  local once="They are shown this once"
  # The Pi's make proxmox-vm shows each build's passwords again as it ends.
  [[ "${FROM_PI:-}" != 1 ]] || once="They are shown once more, as this run ends"
  echo
  echo "Keep these in the password manager. ${once}:"
  echo "  ${user}'s password, for sudo:          ${operator_password}"
  echo "  root's password, for the console alone: ${root_password}"
}

if [[ -n "${render}" ]]; then
  [[ -n "${mac}" ]] || mac="$(printf 'bc:24:11:%02x:%02x:%02x' $((RANDOM % 256)) $((RANDOM % 256)) $((RANDOM % 256)))"
  [[ "${mac}" =~ ^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$ ]] || die "'${mac}' is no MAC address."
  install -d -m 0700 "${render}"
  (umask 077
   user_data >"${render}/user-data"
   network_config >"${render}/network-config"
   printf 'instance-id: %s-%s\nlocal-hostname: %s\n' "${vm}" "$(date +%s)" "${vm}" >"${render}/meta-data")
  echo "Wrote user-data, network-config and meta-data in ${render}."
  show_passwords
  exit 0
fi
[[ -z "${mac}" ]] || die "--mac is for --render alone: Proxmox gives the VM its MAC address."

# --- on the Proxmox host -----------------------------------------------------
[[ $EUID -eq 0 ]] || die "Run as root, as ssh root@ does."
command -v pveversion >/dev/null && command -v qm >/dev/null || die "This is no Proxmox host: pveversion or qm is missing."
command -v curl >/dev/null || die "curl is missing here."
why="$(no_kvm)"
[[ -z "${why}" ]] || die "This host can start no VM, so none is made: ${why}."
IFS=$'\t' read -r bridge_now why < <(bridge_state)
[[ "${bridge_now}" == yes ]] || die "No VM is made: ${why}."

grep -qF "\"name\":\"${vm}\"" < <(pvesh get /cluster/resources --type vm --output-format json 2>/dev/null) &&
  die "A VM called ${vm} exists already. A VM is installed again from nothing: back it up, then see its disks with" \
    "qm config <vmid>. qm destroy <vmid> --purge deletes every one of them. Where one is on storage hdd, it holds the" \
    "VM's archives: take its line, scsi1, out of /etc/pve/qemu-server/<vmid>.conf first, then destroy the VM and make it" \
    "again with --vmid <vmid> --hdd keep (gateway/docs/08-proxmox.md, section 12)." \
    "One whose build did not finish goes by --remove <vmid>."
if [[ -z "${vmid}" ]]; then
  vmid="$(pvesh get /cluster/nextid)"
  # Past an ID whose VM is gone and left its data disk, which make proxmox-vm
  # has asked about. Run by hand, that is refused below for the operator to say.
  while [[ "${FROM_PI:-}" == 1 ]] && (( vmid < 999999999 )) &&
    { qm status "${vmid}" >/dev/null 2>&1 || [[ -e "/etc/pve/lxc/${vmid}.conf" ]] ||
      awk 'NR > 1 { f = 1 } END { exit !f }' < <(pvesm list hdd --vmid "${vmid}" 2>/dev/null); }; do
    vmid=$(( vmid + 1 ))
  done
fi
[[ "${vmid}" =~ ^[1-9][0-9]{2,8}$ ]] || die "'${vmid}' is no VM ID."
qm status "${vmid}" >/dev/null 2>&1 && die "VM ${vmid} exists already: name a free one with --vmid."
rc=0
ping -c 2 -W 1 "${ip}" >/dev/null 2>&1 || rc=$?
case "${rc}" in
  0) die "${ip} answers ping already: another host holds it." ;;
  1) ;;
  *) die "ping could not check whether ${ip} is free (exit ${rc}), so nothing was made." ;;
esac

# The VM that names the pattern in its settings already, if one does.
used_by() {
  local id
  for id in $(pvesh get /cluster/resources --type vm --output-format json 2>/dev/null | grep -oE '"vmid":[0-9]+' | cut -d: -f2); do
    if grep -qE "$1" < <(qm config "${id}" 2>/dev/null); then echo "${id}"; return 0; fi
  done
  return 1
}
if [[ -n "${slot}" ]]; then
  for f in "${fns[@]}"; do
    drv="$(readlink "${SYS}/bus/pci/devices/${f}/driver" 2>/dev/null || true)"
    drv="${drv##*/}"
    [[ "${drv}" == vfio-pci ]] ||
      die "${f} is bound to ${drv:-no driver}, not vfio-pci. On this host, run proxmox-host.sh --gpu ${gpu} and reboot, then run this again once proxmox-host.sh --check passes (docs/08-proxmox.md §6)."
  done
  if other="$(used_by "^hostpci[0-9]+: (0000:)?${slot#0000:}([.,;]|$)")"; then
    die "VM ${other} has the card at ${slot} already, and a card serves one running VM at a time."
  fi
fi
disk_opts=""
if [[ -n "${data_disk}" ]]; then
  [[ -b "${data_disk}" ]] || die "${data_disk} is no disk here. $(disk_help "${data_disk}")"
  real="$(readlink -f "${data_disk}")"
  [[ "$(lsblk -ndro TYPE "${real}")" == disk ]] || die "${data_disk} is ${real}, which is no whole disk."
  in_use="$(grep -m 1 . < <(lsblk -nro MOUNTPOINT "${real}") || true)"
  [[ -z "${in_use}" ]] || die "The host has ${real} mounted at ${in_use}, so it is not free to give the VM."
  in_use="$(grep -m 1 -xE 'LVM2_member|zfs_member|linux_raid_member|swap' < <(lsblk -nro FSTYPE "${real}") || true)"
  [[ -z "${in_use}" ]] || die "${real} holds ${in_use}, which the host takes up at boot. Clear it first, if nothing on it is wanted: wipefs -a ${real}."
  in_use="$(grep -m 1 -vxE 'disk|part' < <(lsblk -nro TYPE "${real}") || true)"
  [[ -z "${in_use}" ]] || die "The host has ${real} open as ${in_use}, so it is not free to give the VM."
  other="$(guest_of "${real}")" || exit 1
  [[ -z "${other}" ]] || die "VM ${other} has ${data_disk} already."
  disk_opts="backup=0,iothread=1"
  [[ "$(lsblk -ndro ROTA "${real}")" != 0 ]] || disk_opts+=",discard=on,ssd=1"
fi
# The apps and personal VMs' images and archives, off the SSD, on a thin
# volume of the HDD's pool wherever the host has one.
hdd_gib=0 hdd_kept=""
if [[ ("${vm}" == apps || "${vm}" == personal) && "${hdd}" != 0 ]]; then
  if pvesm status --storage hdd 2>/dev/null | awk 'NR > 1 && $3 == "active" {found = 1} END {exit !found}'; then
    # No VM has this ID yet, so a volume under it is a data disk an earlier
    # VM of the ID left, the archives on it: a lost SSD leaves the pool whole.
    mapfile -t kept < <(pvesm list hdd --vmid "${vmid}" 2>/dev/null | awk 'NR > 1 {print $1}')
    if [[ "${hdd}" == keep ]]; then
      (( ${#kept[@]} )) ||
        die "--hdd keep attaches the data disk a VM ${vmid} left on storage hdd, and there is none: pvesm list hdd names each, with its ID."
      (( ${#kept[@]} == 1 )) ||
        die "Storage hdd holds ${#kept[@]} volumes of a VM ${vmid}, ${kept[*]}, and --hdd keep attaches one: pvesm free the other."
      hdd_kept="${kept[0]}"
    elif (( ${#kept[@]} )); then
      die "Storage hdd holds ${kept[*]}, the data disk of a VM ${vmid} made before. --hdd keep attaches it, archives and all, and pvesm free ${kept[0]} removes it for good."
    else
      hdd_gib="${hdd:-64}"
    fi
  elif [[ -n "${hdd}" ]]; then
    die "--hdd ${hdd} asks for a data disk, and this host has no active storage hdd: proxmox-host.sh --hdd makes it (docs/08-proxmox.md §6)."
  fi
fi

image="${IMAGE_DIR}/${IMAGE_URL##*/}"
install -d -m 0755 "${IMAGE_DIR}"
if [[ ! -s "${image}" ]] || ! sha512sum -c --quiet <(printf '%s  %s\n' "${IMAGE_SHA512}" "${image}") 2>/dev/null; then
  echo "Downloading ${IMAGE_URL##*/}."
  tmp="$(mktemp "${IMAGE_DIR}/.download.XXXXXX")"
  trap 'rm -f "${tmp:?}"' EXIT
  curl -fL --retry 3 -sS -o "${tmp}" "${IMAGE_URL}" || die "The image could not be downloaded from ${IMAGE_URL}."
  sha512sum -c --quiet <(printf '%s  %s\n' "${IMAGE_SHA512}" "${tmp}") >/dev/null 2>&1 ||
    die "The image downloaded is not the one pinned (SHA-512 ${IMAGE_SHA512:0:16}...), so nothing was made."
  chmod 0644 "${tmp}"
  mv -f "${tmp}" "${image}"
  trap - EXIT
fi
for f in "${IMAGE_DIR}"/debian-13-generic-amd64-*.qcow2; do
  [[ -e "${f}" && "${f}" != "${image}" ]] || continue
  rm -f -- "${f:?}"
  echo "Took away ${f}, an image this script pinned before."
done

content="$(pvesh get "/storage/${SNIPPETS}" --output-format json | sed -n 's/.*"content":"\([^"]*\)".*/\1/p')"
if [[ ",${content}," != *,snippets,* ]]; then
  pvesm set "${SNIPPETS}" --content "${content:+${content},}snippets"
  echo "Storage ${SNIPPETS} holds snippets now, which carry cloud-init's files to the first boot."
fi

balloon_opt=(--balloon "${balloon}")
keys_enrolled=1
[[ -z "${slot}" ]] || keys_enrolled=0
count="${cores} cores"
(( cores != 1 )) || count="1 core"
echo "Creating VM ${vmid}, ${vm}: ${count}, ${memory} MiB, a ${disk} GiB disk on ${storage}."
# No USB tablet, which a console-only guest has no use for and which costs the
# host context switches while the guest idles (qm(1), tablet). A serial port
# for the first boot alone, which Debian's cloud image writes its console to,
# kernel and cloud-init both, so that the host reads what went wrong.
qm create "${vmid}" --name "${vm}" --ostype l26 --machine q35 --bios ovmf \
  --efidisk0 "${storage}:1,efitype=4m,pre-enrolled-keys=${keys_enrolled}" \
  --cpu host --cores "${cores}" --memory "${memory}" "${balloon_opt[@]}" --tablet 0 \
  --scsihw virtio-scsi-single \
  --scsi0 "${storage}:0,import-from=${image},discard=on,iothread=1,ssd=1" \
  --net0 "virtio,bridge=${BRIDGE},tag=${VLAN_TAG},firewall=1" \
  --agent enabled=1 --ide2 "${storage}:cloudinit" --serial0 socket --boot order=scsi0 --onboot 0 \
  --description "Debian 13 from ${IMAGE_URL##*/}, made by gateway/scripts/proxmox-vm.sh." >/dev/null
left_behind() {
  echo "VM ${vmid} is left as it is. This script's --remove ${vmid} removes it with its snippets, and make proxmox-vm" >&2
  echo "offers to remove it before it makes the ${vm} VM afresh." >&2
}
qm disk resize "${vmid}" scsi0 "${disk}G" >/dev/null
mac="$(qm config "${vmid}" | sed -n 's/^net0: virtio=\([0-9A-Fa-f:]*\),.*/\1/p')"
[[ -n "${mac}" ]] || die "qm config gives VM ${vmid} no MAC address on net0."

user_file="$(pvesm path "${SNIPPETS}:snippets/estate-${vm}-user.yaml")"
network_file="$(pvesm path "${SNIPPETS}:snippets/estate-${vm}-network.yaml")"
install -d -m 0755 "${user_file%/*}"
(umask 077; user_data >"${user_file}"; network_config >"${network_file}")
qm set "${vmid}" --cicustom "user=${SNIPPETS}:snippets/${user_file##*/},network=${SNIPPETS}:snippets/${network_file##*/}" >/dev/null
if ! qm start "${vmid}"; then
  echo "VM ${vmid} did not start, for the reason qm gives above. Nothing is on it yet, so it goes:" >&2
  remove_vm "${vmid}" >&2
  exit 1
fi
echo "VM ${vmid} is on its first boot: cloud-init upgrades Debian and installs ${PACKAGES[*]}, which takes some minutes."

# The console's lines, without carriage returns or a terminal's escapes, and
# with no other byte a terminal would act on.
console_lines() { sed -e 's/\r//g' -e 's/\x1b\[[0-9;?]*[A-Za-z]//g' "${console_log}" 2>/dev/null | tr -cd '[:print:]\n'; }
# The VM's serial console copied to its log until the VM stops, by Perl, which
# Proxmox itself is written in. QEMU drops what the port sends while nothing
# reads it. A simple command, so that $! is Perl's own ID for the trap to stop,
# and given none of this script's output, which an ssh session would otherwise
# wait on for as long as the VM runs.
console_log="${CONSOLE_DIR}/estate-${vm}-first-boot.log"
(umask 027; : >"${console_log}")
perl -MIO::Socket::UNIX -e '
  my ($path, $log) = @ARGV;
  my $s;
  for (1 .. 50) { last if $s = IO::Socket::UNIX->new(Peer => $path); select(undef, undef, undef, 0.2); }
  exit 1 unless $s;
  open(my $out, ">>", $log) or exit 1;
  $out->autoflush(1);
  my $buf;
  print $out $buf while sysread($s, $buf, 4096);' "${QEMU_RUN}/${vmid}.serial0" "${console_log}" </dev/null >/dev/null 2>&1 &
reader=$!
trap 'kill "${reader}" 2>/dev/null || true; wait "${reader}" 2>/dev/null || true' EXIT

# Why the first boot could not install the guest agent, from what the probe
# in its user data printed. Returns 3 for a fault on the network, which the
# next VM would meet too, and 1 for any other.
first_boot_why() {
  local lines probe addr gw dn lookup connect target errs reached
  lines="$(console_lines)"
  probe="$(grep -o 'selfhost-probe: .*' <<<"${lines}" | sed 's/^selfhost-probe: //' || true)"
  if [[ -z "${probe}" ]]; then
    echo "Its console says no more of why. Its last lines:"
    tail -n 15 <<<"${lines}" | sed 's/^/  /'
    return 1
  fi
  addr="$(sed -n 's/^address //p' <<<"${probe}" | head -n 1)"
  gw="$(sed -n "s/^neighbour ${gateway//./\\.} //p" <<<"${probe}" | head -n 1)"
  dn="$(sed -n "s/^neighbour ${dns//./\\.} //p" <<<"${probe}" | head -n 1)"
  lookup="$(sed -n 's/^lookup //p' <<<"${probe}" | head -n 1)"
  read -r target connect < <(sed -n 's/^connect //p' <<<"${probe}" | head -n 1) || true
  if [[ -z "${addr}" ]]; then
    echo "It never took its address, ${ip}/${prefix}, so cloud-init's network config did not apply. Its console's last lines:"
    tail -n 15 <<<"${lines}" | sed 's/^/  /'
    return 3
  fi
  if [[ "${gw}" == no && "${dn}" != yes ]]; then
    if [[ "${dn}" == no && "${dns}" != "${gateway}" ]]; then
      echo "It held ${addr}, but neither ${gateway} nor ${dns} answered its ARP, so it reached nothing on the LAN."
    else
      echo "It held ${addr}, but ${gateway} did not answer its ARP, so it reached nothing on the LAN."
    fi
    echo "${BRIDGE} is VLAN-aware, so the router's port the host is on must carry VLAN ${VLAN_TAG} untagged (docs/05-router.md §4)."
    return 3
  fi
  if [[ "${gw}" == no ]]; then
    echo "It reached ${dns}, but ${gateway} did not answer its ARP: --gateway must be the router's address on the LAN."
    return 3
  fi
  if [[ "${dn}" == no ]]; then
    echo "It reached ${gateway}, but ${dns} did not answer its ARP: the resolver --dns names must be up at that address."
    return 3
  fi
  reached="${gateway}"
  [[ "${dn}" != yes || "${dns}" == "${gateway}" ]] || reached+=" and ${dns}"
  if [[ "${lookup}" == no ]]; then
    echo "It reached ${reached}, but ${dns} did not look deb.debian.org up for it: the resolver there must answer ${ip}."
    return 3
  fi
  if [[ "${connect}" == no && -z "${lookup}" ]]; then
    echo "It reached ${reached}, but no connection opened to ${target}, the proxy apt goes through."
    return 3
  fi
  if [[ "${connect}" == no ]]; then
    echo "It reached ${reached} and looked Debian's mirror up, but no connection opened to it: the router must let ${ip} out."
    return 3
  fi
  errs="$(grep -E '(^|[[:space:]])(E|Err|W):|Temporary failure|Could not connect|Failed to fetch|Unable to' <<<"${lines}" |
    awk '!seen[$0]++' | tail -n 6 || true)"
  echo "It reached Debian's mirror, so apt failed for another reason.${errs:+ What it said:}"
  [[ -z "${errs}" ]] || printf '%s\n' "${errs}" | sed 's/^/  /'
  return 1
}

# What qm guest exec printed: its exit code, then what the command wrote.
exec_code() { sed -n 's/.*"exitcode" *: *\([0-9]*\).*/\1/p' <<<"$1" | head -n 1; }
exec_out() { sed -n 's/.*"out-data" *: *"\(.*\)".*/\1/p' <<<"$1" | head -n 1 | sed 's/\\n/\n/g; s/\\"/"/g'; }
guest() { qm guest exec "${vmid}" --timeout 120 -- "$@" 2>/dev/null; }

started=${SECONDS}
deadline=$(( started + FIRST_BOOT_MINUTES * 60 ))
note=$(( started + 300 ))
state="" out=""
while (( SECONDS < deadline )); do
  if ! grep -q 'status: running' < <(qm status "${vmid}" 2>/dev/null); then state=off; break; fi
  if qm guest cmd "${vmid}" ping >/dev/null 2>&1; then
    out="$(guest cloud-init status || true)"
    state="$(exec_out "${out}" | sed -n 's/^status: //p')"
    [[ "${state}" == "done" || "${state}" == "error" ]] && break
  fi
  if (( SECONDS >= note )); then
    echo "Still on the first boot, $(( (SECONDS - started) / 60 )) minutes in."
    note=$(( note + 300 ))
  fi
  sleep 10
done
case "${state}" in
  done)
    if [[ "$(exec_code "${out}")" != 0 ]]; then
      echo "cloud-init finished with warnings, below. The checks after them decide."
      exec_out "$(guest cloud-init status --long)" | sed -n '/^recoverable_errors:/,$p' | sed 's/^/  /'
    fi ;;
  error)
    echo "cloud-init failed on the first boot. What it says:" >&2
    exec_out "$(guest cloud-init status --long)" | sed 's/^/  /' >&2
    echo "Its whole console is in ${console_log} on the host." >&2
    left_behind; exit 1 ;;
  off)
    echo "VM ${vmid} powered itself off on its first boot, as cloud-init could not install and start its guest agent." >&2
    wait "${reader}" 2>/dev/null || true
    code=1
    first_boot_why >&2 || code=$?
    echo "Its whole console is in ${console_log} on the host." >&2
    left_behind; exit "${code}" ;;
  *)
    echo "The first boot did not finish within ${FIRST_BOOT_MINUTES} minutes: cloud-init still runs. Its console's last lines:" >&2
    console_lines | tail -n 15 | sed 's/^/  /' >&2
    echo "Its whole console is in ${console_log} on the host." >&2
    left_behind; exit 1 ;;
esac

given="the key given"
(( ${#taken[@]} == 1 )) || given="the ${#taken[@]} keys given"
check="$(cat <<EOF
fail=0
id -nG ${user} | tr ' ' '\n' | grep -qx sudo || { echo "${user} is not in group sudo"; fail=1; }
h="\$(getent passwd ${user} | cut -d: -f6)"
[ "\$(stat -c '%U %a' "\$h/.ssh" 2>/dev/null)" = "${user} 700" ] || { echo "\$h/.ssh is not ${user}'s alone"; fail=1; }
[ "\$(stat -c '%U %a' "\$h/.ssh/authorized_keys" 2>/dev/null)" = "${user} 600" ] || { echo "\$h/.ssh/authorized_keys is not ${user}'s alone"; fail=1; }
[ "\$(grep -c '^[a-z]' "\$h/.ssh/authorized_keys" 2>/dev/null)" = "${#taken[@]}" ] || { echo "\$h/.ssh/authorized_keys does not hold ${given}"; fail=1; }
for c in ${PACKAGES[*]}; do dpkg-query -W -f='\${Status}' "\$c" 2>/dev/null | grep -q 'ok installed' || { echo "\$c is not installed"; fail=1; }; done
v="\$(dpkg-query -W -f='\${Version}' openssh-server 2>/dev/null)"
dpkg --compare-versions "\$v" ge '${SSH_FLOOR}' || { echo "openssh-server is \${v:-missing}, below ${SSH_FLOOR}"; fail=1; }
ip -4 -o addr show dev ${LAN_IF} 2>/dev/null | grep -q " ${ip}/${prefix} " || { echo "${LAN_IF} does not hold ${ip}/${prefix}"; fail=1; }
ip -4 route show default | grep -q "via ${gateway} " || { echo "the default route is not via ${gateway}"; fail=1; }
cat /etc/ssh/ssh_host_mldsa44_ed25519_key.pub /etc/ssh/ssh_host_ed25519_key.pub 2>/dev/null
exit \$fail
EOF
)"
out="$(guest sh -c "${check}")"
code="$(exec_code "${out}")"
report="$(exec_out "${out}")"
if [[ "${code}" != 0 ]]; then
  echo "The first boot finished, but the VM is not as it should be:" >&2
  grep -v '^ssh-' <<<"${report}" | sed 's/^/  /' >&2
  left_behind; exit 1
fi
# A run that lost its reader ends at these words, having changed nothing since
# the first boot, even where another build has its VM ID by now.
echo "VM ${vmid}'s first boot passed, and it starts afresh next. ${user} logs in over SSH with ${given}. Its host keys, for known_hosts:"
grep '^ssh-' <<<"${report}" | awk -v a="${ip}" '{print "  " a, $1, $2}'
show_passwords
guest touch /etc/cloud/cloud-init.disabled >/dev/null
kill "${reader}" 2>/dev/null || true
wait "${reader}" 2>/dev/null || true
trap - EXIT
rm -f -- "${console_log:?}"

qm shutdown "${vmid}" --timeout 300 >/dev/null || { echo "VM ${vmid} did not shut down within 5 minutes." >&2; left_behind; exit 1; }
qm set "${vmid}" --delete ide2,cicustom,serial0 >/dev/null
qm set "${vmid}" --onboot "${onboot}" >/dev/null
rm -f -- "${user_file:?}" "${network_file:?}"
# Debian is made by now, so what cannot be attached is named, with the command
# that attaches it by hand.
attach() {
  local what="$1"
  shift
  qm set "${vmid}" "$@" >/dev/null && return 0
  echo "VM ${vmid} did not get ${what}, for the reason qm gives above. Debian is made all the same, and the VM is off." >&2
  echo "Once that is put right: qm set ${vmid} $* && qm start ${vmid}" >&2
  exit 1
}
[[ -z "${data_disk}" ]] || attach "its library disk" --scsi1 "${data_disk},${disk_opts}"
# Discard hands what the guest frees back to the HDD's pool. No SSD
# emulation: the disk under it turns.
(( hdd_gib == 0 )) || attach "its data disk" --scsi1 "hdd:${hdd_gib},backup=0,iothread=1,discard=on"
[[ -z "${hdd_kept}" ]] || attach "its data disk" --scsi1 "${hdd_kept},backup=0,iothread=1,discard=on"
# Named on the volume, so that a survey can say whose it was once its VM is gone.
if (( hdd_gib )) || [[ -n "${hdd_kept}" ]]; then
  volume="$(qm config "${vmid}" | sed -n 's/^scsi1: hdd:\([^,]*\).*/\1/p')"
  [[ -z "${volume}" ]] || lvchange --addtag "estate-${vm}" "hdd/${volume}" >/dev/null 2>&1 || true
fi
[[ -z "${slot}" ]] || attach "the card at ${slot}" --hostpci0 "${slot},pcie=1"

start_rc=0
said="$(qm start "${vmid}" 2>&1)" || start_rc=$?
[[ -z "${said}" ]] || printf '%s\n' "${said}" >&2
if (( start_rc )); then
  if [[ -z "${slot}" ]]; then
    echo "VM ${vmid} did not start again after its first boot, for the reason qm gives above. Debian is made all the" >&2
    echo "same, so once that is put right, qm start ${vmid} starts it." >&2
  else
    echo "VM ${vmid} did not start with the card at ${slot}. Debian is made all the same." >&2
    echo "The host's kernel log says why: journalctl -k -b | grep -i vfio. Without the card, it starts by" >&2
    echo "  qm set ${vmid} --delete hostpci0 && qm start ${vmid}" >&2
  fi
  exit 1
fi
# qemu-server asks the kernel to reset the card before each start, goes on
# with a warning when it cannot, then refuses a card that does not answer.
if [[ -n "${slot}" ]] && grep -q "failed to reset PCI device" <<<"${said}"; then
  echo "The warning above is harmless. The kernel has no reset for that function of the card alone, and Proxmox" >&2
  echo "starts no VM whose card does not answer. The media VM's make transcode proves the card." >&2
fi

# A restart is a boot of its own, and the Pi logs in next, so the build ends
# once the guest agent finds sshd listening again.
agent_up=0 sshd_up=0
deadline=$(( SECONDS + SECOND_BOOT_MINUTES * 60 ))
while (( SECONDS < deadline )); do
  if qm guest cmd "${vmid}" ping >/dev/null 2>&1; then
    agent_up=1
    out="$(qm guest exec "${vmid}" --timeout 10 -- sh -c 'ss -Hltn "sport = :22" | grep -q .' 2>/dev/null || true)"
    if [[ "$(exec_code "${out}")" == 0 ]]; then sshd_up=1; break; fi
  fi
  grep -q 'status: running' < <(qm status "${vmid}" 2>/dev/null) || break
  sleep 5
done
if (( ! sshd_up )); then
  if ! grep -q 'status: running' < <(qm status "${vmid}" 2>/dev/null); then
    echo "VM ${vmid} started again, then stopped before its sshd listened. Debian is made all the same." >&2
    echo "qm start ${vmid} starts it, and its Console in the web UI then shows how far its boot gets." >&2
  elif (( agent_up )); then
    echo "VM ${vmid} started again, but its sshd did not listen within ${SECOND_BOOT_MINUTES} minutes. Debian is made all the same." >&2
    echo "Its Console in the web UI shows why, and root's password above opens it." >&2
  else
    echo "VM ${vmid} started again, but its guest agent did not answer within ${SECOND_BOOT_MINUTES} minutes. Debian is made all the same." >&2
    echo "Its Console in the web UI shows how far its boot got, and root's password above opens it." >&2
  fi
  exit 1
fi

echo
echo "VM ${vmid}, ${vm}, runs Debian 13 at ${ip}, with cloud-init off and its drive gone."
echo
# The Pi's make proxmox-vm takes the steps after this itself.
if [[ "${FROM_PI:-}" == 1 ]]; then
  echo "make proxmox-vm installs it from the Pi next."
else
  echo "Next, from the admin machine: ssh ${user}@${ip}, clone the repository and"
  echo "follow ${vm}/docs/02-install.md. Its make proxmox-firewall prints the file for"
  echo "/etc/pve/firewall/${vmid}.fw (${vm}/docs/01-proxmox.md)."
fi
if [[ "${vm}" == apps || "${vm}" == personal ]]; then
  echo
  if (( hdd_gib )); then
    echo "Its data disk, ${hdd_gib} GiB thin on the host's HDD (storage hdd), is its scsi1, left out of the host's backups."
    echo "Setup's storage step partitions it, then mounts it for the account's images and BACKUP_DEST."
  elif [[ -n "${hdd_kept}" ]]; then
    echo "Its data disk is ${hdd_kept}, kept from the VM ${vmid} before, as its scsi1, left out of the host's backups."
    echo "Setup's storage step mounts it as it is, the newest archive on it."
  else
    echo "It has no data disk, so its images and archives are on the SSD: docs/08-proxmox.md §10 adds one."
  fi
fi
if [[ "${vm}" == media ]]; then
  echo
  if [[ -n "${data_disk}" ]]; then
    echo "The library disk ${data_disk} is its scsi1, left out of the host's backups."
    echo "Setup's storage step partitions it if blank, then mounts it for DATA_ROOT and BACKUP_DEST."
  else
    echo "It has no library disk: media/docs/01-proxmox.md section 2 adds one by hand."
  fi
  if [[ -n "${slot}" ]]; then
    echo "The ${card} card at ${slot} is its hostpci0, and Secure Boot is off for its driver."
    if [[ "${FROM_PI:-}" == 1 ]]; then
      echo "Setup's gpu step installs its driver, and Start at boot goes on once make transcode passes."
    else
      echo "Setup's gpu step installs its driver. Once make transcode passes on the VM, Start"
      echo "at boot goes on: qm set ${vmid} --onboot 1."
    fi
  else
    echo "It has no card, so Jellyfin transcodes on the CPU: media/docs/01-proxmox.md section 3."
  fi
fi
