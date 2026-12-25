#!/usr/bin/env bash
# The media VM's storage and gpu steps, media/scripts/storage.sh and gpu.sh,
# run in a privileged Debian 13 container. storage.sh partitions, formats and
# mounts sparse disks on loop devices, a stub standing in for udev's nodes,
# and a backup and a drill are run with the backup partition unmounted.
# gpu.sh reads a PCI bus made of files and installs, for real, trixie's GPU
# firmware, NVIDIA's driver built by DKMS against trixie's kernel headers,
# and NVIDIA's container toolkit at its pin. It meets another apt at work, a
# package apt cannot install and a module DKMS cannot build on the way. What
# needs the card itself, modprobe, nvidia-smi, mokutil and systemd, is
# stubbed. The toolkit writes its own spec, with NVML's answers and the
# card's nodes stood in for, and Debian's Podman makes a container on it with
# the root of each unit given the card, so NVIDIA's hooks run for real. Each
# case states what it expects, and the run exits 1 if any does not hold. Run
# it when either script or compose.gpu-nvidia.yaml changes, or the toolkit's
# pin moves.
#
#   tests/media-vm.sh [--ca FILE]    needs Podman, or Docker, that can run a
#                                    privileged container with loop devices,
#                                    Debian's archive over HTTP and NVIDIA's
#                                    repository over HTTPS
#     --ca FILE                      trust FILE's certificate in the
#                                    container, where a proxy on the way to
#                                    NVIDIA's repository signs its own
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  ca=()
  case "${1:-}" in
    "") ;;
    --ca) [[ -f "${2:-}" ]] || { echo "--ca needs a certificate's file." >&2; exit 2; }
      ca=(-v "$(realpath "$2"):/ca.pem:ro") ;;
    *) echo "usage: tests/media-vm.sh [--ca FILE]" >&2; exit 2 ;;
  esac
  "${engine}" run --rm --privileged --network host -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
    -e http_proxy -e https_proxy -e no_proxy "${ca[@]}" -v "${ROOT}:/tree:ro" "${IMAGE}" \
    bash /tree/tests/media-vm.sh --inside
  exit $?
fi

# --- inside the container, as root -------------------------------------------
W=/work/media
passed=0
failed=0
skipped=0
section() { printf '\n== %s\n' "$1"; }
expect() {
  local what="$1"
  shift
  if "$@"; then
    passed=$((passed + 1)); printf 'PASS  %s\n' "${what}"
  else
    failed=$((failed + 1)); printf 'FAIL  %s\n' "${what}"
    [[ -z "${out:-}" ]] || tail -n 15 <<<"${out}" | sed 's/^/      | /'
  fi
}
skip() { skipped=$((skipped + 1)); printf 'SKIP  %s\n' "$1"; }
has() { grep -qF -- "$2" <<<"$1"; }
lacks() { ! grep -qF -- "$2" <<<"$1"; }
# The files named hash as they did when sum was taken.
unchanged() { [[ "$(sha256sum "$@")" == "${sum}" ]]; }
run() { out="$(cd "${W}" && "$@" 2>&1)"; rc=$?; }
done_with() { (( rc == 0 )) && has "${out}" "$1"; }
refused() { (( rc == 1 )) && has "${out}" "$1"; }
clean() { has "${out}" "$1" && lacks "${out}" FAIL; }
installed() { local p; for p; do [[ "$(dpkg-query -W -f='${db:Status-Abbrev}' "${p}" 2>/dev/null)" == "ii " ]] || return 1; done; }
tune() { tune2fs -l "$1" | sed -n "s/^$2: *//p"; }
envset() { sed -i "s|^$1=.*|$1=$2|" "${W}/.env"; }
envget() { sed -n "s|^$1=||p" "${W}/.env"; }

export DEBIAN_FRONTEND=noninteractive
printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
apt-get install -y -qq --no-install-recommends ca-certificates python3 fdisk e2fsprogs xfsprogs >/dev/null 2>&1 ||
  { echo "apt-get could not install the tools the steps use"; exit 2; }
if [[ -f /ca.pem ]]; then
  cp /ca.pem /usr/local/share/ca-certificates/test-proxy.crt
  update-ca-certificates >/dev/null 2>&1
fi

mkdir -p /work /disks /stub/bin /fake/sys/bus/pci/devices
cp -a /tree/media /tree/tools /work/
cp /tree/tests/fixtures/media.env "${W}/.env"
chmod 0600 "${W}/.env"
FIXTURE="$(cat "${W}/.env")"
fresh_env() { printf '%s\n' "${FIXTURE}" >"${W}/.env"; chmod 0600 "${W}/.env"; }
FSTAB0='# UNCONFIGURED FSTAB FOR BASE SYSTEM'
DEFAULT=/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1

# udev's part in a container: a node for each partition the kernel shows on
# a loop device, made again each time, since a partition's minor is handed
# out afresh.
cat >/usr/local/bin/udevadm <<'STUB'
#!/bin/bash
for p in /sys/class/block/loop*p*; do
  [[ -e "${p}/dev" ]] || continue
  n="/dev/${p##*/}"
  rm -f "${n}"
  mknod "${n}" b $(tr ':' ' ' <"${p}/dev")
done
STUB
chmod 0755 /usr/local/bin/udevadm

LOOPS=()
cleanup() {
  local l
  umount /srv/media/data /srv/backup 2>/dev/null
  for l in "${LOOPS[@]}"; do losetup -d "${l}" 2>/dev/null; done
}
trap cleanup EXIT
# A sparse disk of $2 on a loop device that scans its partitions, in DEV.
disk() {
  local f="/disks/$1.img"
  truncate -s "$2" "${f}"
  DEV="$(losetup -f)"
  [[ -b "${DEV}" ]] || mknod "${DEV}" b 7 "${DEV#/dev/loop}"
  losetup -P "${DEV}" "${f}" || { echo "losetup could not attach ${f}"; exit 2; }
  LOOPS+=("${DEV}")
  udevadm settle
}
undisk() {
  umount /srv/media/data /srv/backup 2>/dev/null
  losetup -d "${DEV}"
  rm -f /run/blkid/blkid.tab "${DEV}"p[0-9]* "${DEFAULT}"
  rm -f /disks/*.img
  printf '%s\n' "${FSTAB0}" >/etc/fstab
}
by_id() { mkdir -p "${DEFAULT%/*}"; ln -sfn "${DEV}" "${DEFAULT}"; }
label_of() { blkid -p -o value -s LABEL "$1" 2>/dev/null; }
src_of() { findmnt -nro SOURCE --mountpoint "$1" 2>/dev/null; }
printf '%s\n' "${FSTAB0}" >/etc/fstab

# --- storage.sh ---------------------------------------------------------------
section "storage: no library disk"
fresh_env
run ./scripts/storage.sh
expect "with no disk and MEDIA_DISK empty, it says so" done_with "No library disk at ${DEFAULT}"
expect "and changes nothing" eval '[[ "$(cat /etc/fstab)" == "${FSTAB0}" ]]'
run ./scripts/storage.sh --check
expect "--check notes that DATA_ROOT is on the VM's own disk" has "${out}" "note  no library disk at ${DEFAULT}"
envset MEDIA_DISK /dev/disk/by-id/nothing-here
run ./scripts/storage.sh
expect "a MEDIA_DISK that is no disk is refused" refused "which is no disk here"
run ./scripts/storage.sh --check
expect "--check fails a MEDIA_DISK that is no disk" has "${out}" "FAIL  MEDIA_DISK is /dev/disk/by-id/nothing-here"
fresh_env
envset BACKUP_DEST /srv/media-backup
run ./scripts/storage.sh
expect "a BACKUP_DEST whose parent is /srv is refused" refused "is no place to mount a partition"
fresh_env

section "storage: a blank disk"
disk small 8G
by_id
run ./scripts/storage.sh
expect "a disk under 16 GiB is refused" refused "under the 16 GiB"
expect "and left blank" eval '[[ -z "$(wipefs --noheadings "${DEV}")" ]]'
undisk
disk lib 20G
by_id
run ./scripts/storage.sh
expect "a blank 20 GiB disk is partitioned, formatted and mounted" done_with "Mounted ${DEV}p2 at /srv/media/data"
expect "backup is its first partition, a fifth of it" \
  eval '[[ "$(label_of "${DEV}p1")" == backup && "$(blockdev --getsize64 "${DEV}p1")" == $((4096 << 20)) ]]'
expect "media is the rest, ext4" eval '[[ "$(label_of "${DEV}p2")" == media && "$(blkid -p -o value -s TYPE "${DEV}p2")" == ext4 ]]'
expect "media reserves nothing for root" eval '[[ "$(tune "${DEV}p2" "Reserved block count")" == 0 ]]'
expect "media has an inode per MiB, largefile's ratio" eval '(( $(tune "${DEV}p2" "Inode count") <= 17000 ))'
expect "media is mounted at DATA_ROOT, backup at BACKUP_DEST's parent" \
  eval '[[ "$(src_of /srv/media/data)" == "${DEV}p2" && "$(src_of /srv/backup)" == "${DEV}p1" ]]'
expect "fstab mounts both by label with nofail, under one marker" \
  eval 'grep -qx "LABEL=media   /srv/media/data ext4 defaults,noatime,nofail 0 2" /etc/fstab && grep -qx "LABEL=backup  /srv/backup ext4 defaults,noatime,nofail 0 2" /etc/fstab && (( $(grep -c "written by media/scripts/storage.sh" /etc/fstab) == 1 ))'
run ./scripts/storage.sh --check
expect "--check passes media" clean "OK    ${DEV}p2, labelled media, is mounted at /srv/media/data"
expect "--check passes backup" has "${out}" "OK    ${DEV}p1, labelled backup, is mounted at /srv/backup"
sum="$(sha256sum /etc/fstab)"
run ./scripts/storage.sh
expect "a second run finds it mounted" done_with "is mounted at /srv/media/data"
expect "and leaves fstab as it was" unchanged /etc/fstab
umount /srv/media/data /srv/backup
run ./scripts/storage.sh --check
expect "--check fails an unmounted library" has "${out}" "FAIL  ${DEV}p2, labelled media, is mounted at nothing, not /srv/media/data"
run ./scripts/backup.sh
expect "a backup refuses an unmounted BACKUP_DEST" refused "/srv/backup, where /etc/fstab mounts BACKUP_DEST's filesystem, is not mounted"
expect "and writes nothing on the VM's own disk" eval '[[ -z "$(find /srv/backup -mindepth 1 -print -quit)" ]]'
run ./scripts/restore.sh --drill
expect "a drill refuses it too" refused "/srv/backup, where /etc/fstab mounts BACKUP_DEST's filesystem, is not mounted"
run ./scripts/storage.sh
expect "a run mounts it again from fstab" done_with "Mounted ${DEV}p2 at /srv/media/data"
expect "and leaves fstab as it was" eval '[[ "$(src_of /srv/media/data)" == "${DEV}p2" ]] && unchanged /etc/fstab'
sed -i 's/,nofail / /' /etc/fstab
run ./scripts/storage.sh --check
expect "--check fails a line without nofail" has "${out}" "FAIL  LABEL=media's line in /etc/fstab has no nofail"
run ./scripts/storage.sh
expect "a run adds nofail to the lines an earlier storage.sh wrote" \
  eval 'has "${out}" "Added nofail to LABEL=media" && has "${out}" "Added nofail to LABEL=backup"'
expect "and keeps their columns" \
  eval 'grep -qx "LABEL=media   /srv/media/data ext4 defaults,noatime,nofail 0 2" /etc/fstab && grep -qx "LABEL=backup  /srv/backup ext4 defaults,noatime,nofail 0 2" /etc/fstab'
umount /srv/media/data /srv/backup
touch /srv/media/data/left-behind.mkv
run ./scripts/storage.sh
expect "it refuses to hide files on the VM's own disk" refused "holds files on the VM's own disk"
expect "and mounts nothing over them" eval '[[ -z "$(src_of /srv/media/data)" && -f /srv/media/data/left-behind.mkv ]]'
rm -f /srv/media/data/left-behind.mkv
sed -i 's|^LABEL=media   /srv/media/data|LABEL=media   /mnt/elsewhere|' /etc/fstab
run ./scripts/storage.sh
expect "it refuses an fstab that mounts the label elsewhere" refused "mounts LABEL=media at /mnt/elsewhere"
printf '%s\n' "${FSTAB0}" >/etc/fstab
envset MEDIA_DISK "${DEV}p1"
run ./scripts/storage.sh
expect "a partition named as MEDIA_DISK is refused" refused "which is no whole disk"
fresh_env
undisk

section "storage: a disk that is not blank"
disk used 20G
by_id
mkfs.ext4 -q -L photos "${DEV}"
run ./scripts/storage.sh
expect "a disk with another filesystem is refused" refused "is not blank, and holds no filesystem labelled media"
expect "untouched" eval '[[ "$(label_of "${DEV}")" == photos ]]'
undisk
disk table 20G
by_id
printf 'label: gpt\nsize=1GiB\n' | sfdisk --quiet "${DEV}"
partx -a "${DEV}" 2>/dev/null
udevadm settle
run ./scripts/storage.sh
expect "a disk with a partition table and no filesystem is refused" refused "is not blank"
expect "untouched" eval '[[ "$(lsblk -nrpo NAME "${DEV}" | wc -l)" == 2 ]]'
undisk
disk ext2 20G
by_id
mkfs.ext2 -q -L media "${DEV}"
run ./scripts/storage.sh
expect "a filesystem labelled media that is neither ext4 nor XFS is refused" refused "need ext4 or XFS"
undisk

section "storage: a library already on the disk"
if grep -qw xfs /proc/filesystems; then
  disk xfs 20G
  by_id
  mkfs.xfs -q -L media "${DEV}"
  run ./scripts/storage.sh
  expect "a whole-disk XFS labelled media is adopted as it is" done_with "Mounted ${DEV} at /srv/media/data"
  expect "fstab mounts it as XFS" grep -qx "LABEL=media   /srv/media/data xfs defaults,noatime,nofail 0 2" /etc/fstab
  expect "with no backup partition, BACKUP_DEST stays where it is" \
    eval 'has "${out}" "no filesystem labelled backup" && ! grep -q "^LABEL=backup" /etc/fstab'
  run ./scripts/storage.sh --check
  expect "--check passes it" clean "OK    ${DEV}, labelled media"
  expect "--check notes the backup" has "${out}" "note  ${DEFAULT} has no filesystem labelled backup"
  undisk
else
  skip "this kernel has no XFS, so the adoption of an XFS library did not run"
fi

# --- gpu.sh -------------------------------------------------------------------
# The script with its bus and the kernel's module list made of files.
G=./scripts/gpu-fake.sh
sed -e 's|^SYS=/sys$|SYS=/fake/sys|' -e 's|^MODULES=/proc/modules$|MODULES=/fake/modules|' \
  /tree/media/scripts/gpu.sh >"${W}/scripts/gpu-fake.sh"
chmod 0755 "${W}/scripts/gpu-fake.sh"
grep -qx 'SYS=/fake/sys' "${W}/scripts/gpu-fake.sh" && grep -qx 'MODULES=/fake/modules' "${W}/scripts/gpu-fake.sh" ||
  { echo "gpu.sh no longer sets SYS and MODULES on lines of their own, which this test replaces."; exit 2; }
# The sources of Debian's cloud image, which the VM runs, naming the archive
# through mirror lists that apt reads by mirror+file (debian-cloud-images,
# config_space/13/files/etc/apt). The lists name it over HTTP, as the
# container's own sources did.
install -d -m 0755 /etc/apt/mirrors
echo http://deb.debian.org/debian >/etc/apt/mirrors/debian.list
echo http://deb.debian.org/debian-security >/etc/apt/mirrors/debian-security.list
cat >/etc/apt/sources.list.d/debian.sources <<'SOURCES'
Types: deb deb-src
URIs: mirror+file:///etc/apt/mirrors/debian.list
Suites: trixie trixie-updates trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb deb-src
URIs: mirror+file:///etc/apt/mirrors/debian-security.list
Suites: trixie-security
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SOURCES
SB="/fake/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
pci() {
  local d="/fake/sys/bus/pci/devices/$1"
  mkdir -p "${d}"
  echo "$2" >"${d}/class"
  echo "$3" >"${d}/vendor"
}
# Another apt, as its locks show it: all three held for $1 seconds.
hold_apt() {
  python3 -I -c '
import fcntl, sys, time
held = [open(f, "a") for f in ("/var/lib/dpkg/lock-frontend", "/var/lib/dpkg/lock", "/var/lib/apt/lists/lock")]
for f in held:
    fcntl.lockf(f, fcntl.LOCK_EX)
open("/stub/held", "w").close()
time.sleep(int(sys.argv[1]))' "$1" &
  until [[ -e /stub/held ]]; do sleep 0.1; done
  rm -f /stub/held
}
bus() {
  rm -rf /fake/sys/bus/pci/devices
  mkdir -p /fake/sys/bus/pci/devices
  pci 0000:00:01.0 0x030000 0x1234
  pci 0000:00:1f.2 0x010601 0x8086
}
echo 'loop 45056 0 - Live 0x0' >/fake/modules

cat >/stub/bin/modprobe <<'STUB'
#!/bin/bash
echo "modprobe $*" >>/stub/log
[[ -e /stub/modprobe-fails ]] && exit 1
[[ "$1" == nvidia ]] && echo 'nvidia 104857600 0 - Live 0x0' >>/fake/modules
exit 0
STUB
cat >/stub/bin/nvidia-smi <<'STUB'
#!/bin/bash
grep -q '^nvidia ' /fake/modules || { echo "NVIDIA-SMI has failed" >&2; exit 9; }
echo "NVIDIA GeForce GTX 1070 Ti, 550.163.01"
STUB
cat >/stub/bin/mokutil <<'STUB'
#!/bin/bash
case "$1" in
  --test-key) if [[ -e /stub/mok-enrolled ]]; then echo "$2 is already enrolled"; else echo "$2 is not enrolled"; fi ;;
  --revoke-import) exit 0 ;;
  --import) cat >/stub/mok-pw ;;
esac
STUB
cat >/stub/bin/systemctl <<'STUB'
#!/bin/bash
echo "systemctl $*" >>/stub/log
cmd="$1"
shift
[[ "${1:-}" == --quiet ]] && shift
case "${cmd}" in
  enable) for u; do touch "/stub/enabled.${u}"; done ;;
  is-enabled) [[ -e "/stub/enabled.$1" ]] ;;
  is-active) [[ -e "/stub/active.$1" ]] ;;
  restart)
    if [[ "$1" == nvidia-persistenced.service ]]; then
      [[ -e /stub/persistenced-fails ]] && exit 1
      touch "/stub/active.$1"
      exit 0
    fi
    [[ -e /stub/cdi-fails ]] && exit 1
    # As the service writes it, but for NVML's answers and the card's nodes
    # in sysfs, which no driver gives here.
    exec unshare -m bash -c '
      mount --make-rprivate /
      mount -t tmpfs none /sys/bus/pci/devices
      mkdir -p /sys/bus/pci/devices/0000:01:00.0/drm/{card1,renderD128}
      export LD_PRELOAD=/stub/nvml.so NVIDIA_CTK_CDI_OUTPUT_FILE_PATH=/var/run/cdi/nvidia.yaml
      exec /usr/bin/nvidia-ctk cdi generate' ;;
esac
STUB
chmod 0755 /stub/bin/*
# The card as NVML describes it, in the calls nvidia-ctk makes. Preloaded, it
# leaves Debian's libnvidia-ml.so.1 the library that is found and named in
# the spec.
cat >/stub/nvml.c <<'STUB'
#include <string.h>
#define UUID "GPU-00000000-0000-4000-8000-000000000001"
#define NOT_FOUND 6
#define NOT_SUPPORTED 3
typedef struct { char legacy[16]; unsigned domain, bus, device, id, subsystem; char bus_id[32]; } pci_t;
static int card;
int nvmlInit_v2(void) { return 0; }
int nvmlInitWithFlags(unsigned flags) { return 0; }
int nvmlShutdown(void) { return 0; }
const char *nvmlErrorString(int r) { return r ? "refused by the stand-in" : "success"; }
int nvmlSystemGetDriverVersion(char *v, unsigned n) { strncpy(v, "550.163.01", n); return 0; }
int nvmlDeviceGetCount_v2(unsigned *n) { *n = 1; return 0; }
int nvmlDeviceGetHandleByIndex_v2(unsigned i, void **d) { *d = &card; return i ? NOT_FOUND : 0; }
int nvmlDeviceGetHandleByUUID(const char *u, void **d) { *d = &card; return strcmp(u, UUID) ? NOT_FOUND : 0; }
int nvmlDeviceGetUUID(void *d, char *u, unsigned n) { strncpy(u, UUID, n); return 0; }
int nvmlDeviceGetIndex(void *d, unsigned *i) { *i = 0; return 0; }
int nvmlDeviceGetMinorNumber(void *d, unsigned *m) { *m = 0; return 0; }
int nvmlDeviceGetName(void *d, char *s, unsigned n) { strncpy(s, "NVIDIA GeForce GTX 1070 Ti", n); return 0; }
int nvmlDeviceIsMigDeviceHandle(void *d, unsigned *m) { *m = 0; return 0; }
int nvmlDeviceGetMigMode(void *d, unsigned *now, unsigned *next) { return NOT_SUPPORTED; }
int nvmlDeviceGetAddressingMode(void *d, void *m) { return NOT_SUPPORTED; }
int nvmlDeviceGetPciInfo_v3(void *d, pci_t *p) {
  memset(p, 0, sizeof *p);
  p->bus = 1;
  p->id = 0x1b8210de;
  strcpy(p->legacy, "0000:01:00.0");
  strcpy(p->bus_id, "00000000:01:00.0");
  return 0;
}
STUB
export PATH="/stub/bin:${PATH}"

section "gpu: no card, or the wrong one"
bus
fresh_env
envset COMPOSE_FILE compose.yaml:compose.gpu-nvidia.yaml
run "${G}"
expect "with no card, it says so" done_with "No card is passed through"
expect "and takes the GPU file out of COMPOSE_FILE" eval '[[ "$(envget COMPOSE_FILE)" == compose.yaml && -z "$(envget GPU)" ]]'
expect ".env keeps its mode, 0600" eval '[[ "$(stat -c %a "${W}/.env")" == 600 ]]'
run "${G}" --check
expect "--check notes the CPU transcodes" has "${out}" "note  no card is passed through"
envset GPU bogus
run "${G}"
expect "a GPU that names no maker is refused" refused "GPU is 'bogus'"
fresh_env
pci 0000:01:00.0 0x030000 0x10de
pci 0000:01:00.1 0x040300 0x10de
pci 0000:02:00.0 0x030000 0x8086
run "${G}"
expect "two makers' cards, and GPU empty, are refused" refused "Cards by intel nvidia are here"
bus
pci 0000:01:00.0 0x030000 0x10de
pci 0000:01:00.1 0x040300 0x10de
run "${G}" --check
expect "--check fails a card with GPU empty" has "${out}" "FAIL  a card by nvidia is here, and GPU is empty"
envset GPU amd
run "${G}"
expect "GPU=amd with only NVIDIA's card is refused" refused "no amd card is on the VM's bus"
envset GPU none
envset COMPOSE_FILE compose.yaml:compose.gpu-nvidia.yaml
run "${G}"
expect "GPU=none takes the GPU file out" eval '(( rc == 0 )) && [[ "$(envget COMPOSE_FILE)" == compose.yaml ]]'
run "${G}" --check
expect "--check notes the card left unused" clean "note  GPU=none, and a card by nvidia is here, unused"

section "gpu: Intel's card, its firmware from non-free-firmware"
bus
fresh_env
pci 0000:01:00.0 0x030000 0x8086
cp /etc/apt/sources.list.d/debian.sources /stub/debian.sources.orig
hold_apt 8
run "${G}"
expect "another apt at work is named and waited for" \
  eval 'has "${out}" " holds apt'"'"'s lock, as the daily update does just after a boot. Waiting" && has "${out}" "apt'"'"'s lock is free after "'
wait
expect "GPU is set to the card's maker" eval '[[ "$(envget GPU)" == intel ]]'
expect "non-free-firmware joins main in each of the release's stanzas" \
  eval '(( $(grep -c "^Components: main non-free-firmware$" /etc/apt/sources.list.d/debian.sources) == 2 ))'
expect "the original sources are kept" eval 'cmp -s /stub/debian.sources.orig /var/backups/selfhost-apt/debian.sources.*'
expect "firmware-intel-graphics is installed from it" installed firmware-intel-graphics
expect "with no render node, it says to reboot" refused "reboot the VM, then run make gpu again"
expect "and COMPOSE_FILE waits" eval '[[ "$(envget COMPOSE_FILE)" == compose.yaml ]]'
mkdir -p /dev/dri
mknod /dev/dri/renderD128 c 226 128
run "${G}"
expect "with the render node, it finishes" done_with "The intel card's render node is /dev/dri/renderD128"
expect "and COMPOSE_FILE gains Intel's file, the sources unchanged" \
  eval 'lacks "${out}" "Added" && [[ "$(envget COMPOSE_FILE)" == compose.yaml:compose.gpu-intel.yaml ]]'
run "${G}" --check
expect "--check passes the render node" clean "OK    /dev/dri/renderD128"
rm -f /dev/dri/renderD128

section "gpu: NVIDIA's card, Debian's driver and NVIDIA's toolkit"
bus
fresh_env
pci 0000:01:00.0 0x030000 0x10de
pci 0000:01:00.1 0x040300 0x10de
# The nodes the driver makes, and udev's links to two by path, for the toolkit
# to find.
mkdir -p /dev/dri/by-path
while read -r node major minor; do mknod -m 0666 "/dev/${node}" c "${major}" "${minor}"; done <<'NODES'
nvidia0 195 0
nvidiactl 195 255
nvidia-modeset 195 254
nvidia-uvm 511 0
nvidia-uvm-tools 511 1
dri/card1 226 1
dri/renderD128 226 128
NODES
ln -s ../card1 /dev/dri/by-path/pci-0000:01:00.0-card
ln -s ../renderD128 /dev/dri/by-path/pci-0000:01:00.0-render
mkdir -p "${SB%/*}"
printf '\x06\x00\x00\x00\x01' >"${SB}"
printf 'Package: nvidia-smi\nPin: release *\nPin-Priority: -1\n' >/etc/apt/preferences.d/planted
run "${G}"
expect "a package apt cannot install is refused, in apt's own words" \
  eval 'refused "apt-get could not install NVIDIA'"'"'s driver, as it says above." && has "${out}" "nvidia-smi" && lacks "${out}" DKMS'
rm -f /etc/apt/preferences.d/planted
# Ahead of the package's own on the PATH apt gives dpkg, so DKMS builds none.
printf 'DPkg::Path "/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";\n' >/etc/apt/apt.conf.d/planted
printf '#!/bin/sh\necho "planted: make fails"\nexit 2\n' >/usr/local/bin/make
chmod 0755 /usr/local/bin/make
run "${G}"
expect "a module DKMS cannot build is refused, naming its log" refused "DKMS could not build its module, and /var/lib/dkms/nvidia-current/"
log="$(sed -n 's/.*its module, and \(.*\) says why\.$/\1/p' <<<"${out}")"
expect "... which holds why" grep -qF "planted: make fails" "${log:-/nowhere}"
rm -f /usr/local/bin/make
# apt ends before it calls dpkg where this fails.
echo 'DPkg::Pre-Invoke { "echo planted; exit 1"; };' >/etc/apt/apt.conf.d/planted
run "${G}"
expect "... and is not blamed for the next run's failure, another" refused "apt-get could not install NVIDIA's driver, as it says above."
rm -f /etc/apt/apt.conf.d/planted
run "${G}"
expect "contrib and non-free join the release's sources" \
  eval '(( $(grep -c "^Components: main non-free-firmware contrib non-free$" /etc/apt/sources.list.d/debian.sources) == 2 ))'
expect "the driver's packages are installed" \
  installed linux-headers-amd64 nvidia-kernel-dkms nvidia-smi libcuda1 libnvcuvid1 libnvidia-encode1 nvidia-vulkan-icd \
  libegl-nvidia0 nvidia-persistenced
expect "DKMS built NVIDIA's module for trixie's kernel" eval 'dkms status 2>/dev/null | grep -Eq "^nvidia-current/.*: installed"'
# After DKMS, which must find its compiler among the driver's own packages.
apt-get install -y -qq --no-install-recommends gcc libc6-dev >/dev/null 2>&1 &&
  gcc -shared -fPIC -o /stub/nvml.so /stub/nvml.c || { echo "NVML's stand-in could not be built"; exit 2; }
expect "with Secure Boot on, DKMS's key is queued, and it stops" refused "Enroll MOK"
expect "with a one-time password given twice, and printed" \
  eval '[[ -s /var/lib/dkms/mok.pub ]] && (( $(sort -u /stub/mok-pw | wc -l) == 1 )) && has "${out}" "$(head -n 1 /stub/mok-pw)"'
expect "and COMPOSE_FILE waits" eval '[[ "$(envget GPU)" == nvidia && "$(envget COMPOSE_FILE)" == compose.yaml ]]'
touch /stub/mok-enrolled
echo 'nouveau 2899968 0 - Live 0x0' >>/fake/modules
run "${G}"
expect "with nouveau holding the card, it says to reboot" refused "nouveau holds the card"
sed -i '/^nouveau /d' /fake/modules
touch /stub/modprobe-fails
run "${G}"
expect "a module that does not load is refused, with what DKMS built" refused "The kernel did not load NVIDIA's module"
expect "what DKMS built is shown" has "${out}" "nvidia-current"
rm -f /stub/modprobe-fails
run "${G}"
pin="$(/work/tools/host-packages.sh "${W}" --pin nvidia-container-toolkit-base 2>/dev/null)"
expect "the module loads and nvidia-smi names the card" has "${out}" "nvidia-smi names the card: NVIDIA GeForce GTX 1070 Ti"
expect "nvidia-persistenced, which its package started before the module, is started" \
  eval 'grep -qx "systemctl restart nvidia-persistenced.service" /stub/log && has "${out}" "nvidia-persistenced keeps the card set up"'
expect "NVIDIA's repository is written with the key kept here" \
  eval '[[ -s /etc/apt/sources.list.d/nvidia-container-toolkit.sources ]] && cmp -s /work/tools/apt-keys/nvidia.asc /etc/apt/keyrings/nvidia-container-toolkit-keyring.asc'
expect "the toolkit is installed at its pin, ${pin:-none}, and held" \
  eval '[[ -n "${pin}" && "$(dpkg-query -W -f="\${Version}" nvidia-container-toolkit-base)" == "${pin}" ]] && apt-mark showhold | grep -qx nvidia-container-toolkit-base'
expect "the toolkit ships nvidia-cdi-refresh's service and path" \
  eval '[[ -f /usr/lib/systemd/system/nvidia-cdi-refresh.service && -f /usr/lib/systemd/system/nvidia-cdi-refresh.path ]]'
expect "nvidia-cdi-refresh is enabled and run" \
  eval 'grep -qx "systemctl enable --quiet nvidia-cdi-refresh.service nvidia-cdi-refresh.path" /stub/log && grep -qx "systemctl restart nvidia-cdi-refresh.service" /stub/log'
expect "nvidia-ctk lists the spec's nvidia.com/gpu=all" eval 'nvidia-ctk cdi list 2>/dev/null | grep -qx nvidia.com/gpu=all'
expect "it finishes" done_with "nvidia-cdi-refresh writes it again at each boot"
expect "and COMPOSE_FILE gains NVIDIA's file" eval '[[ "$(envget COMPOSE_FILE)" == compose.yaml:compose.gpu-nvidia.yaml ]]'
run "${G}" --check
expect "--check passes nvidia-smi" clean "OK    nvidia-smi names the card"
expect "--check passes the spec" has "${out}" "OK    /var/run/cdi/nvidia.yaml gives Podman the card"
expect "--check passes the EGL library in it" has "${out}" "OK    /var/run/cdi/nvidia.yaml gives containers the EGL library"
expect "--check passes nvidia-persistenced" has "${out}" "OK    nvidia-persistenced keeps the card set up between transcodes"
sum="$(sha256sum "${W}/.env" /etc/apt/sources.list.d/*)"
run "${G}"
expect "a second run finishes" done_with "nvidia-cdi-refresh writes it again at each boot"
expect "and installs and changes nothing" \
  eval 'lacks "${out}" Installing && lacks "${out}" Added && unchanged "${W}/.env" /etc/apt/sources.list.d/*'
expect "and leaves nvidia-persistenced running" \
  eval '(( $(grep -cx "systemctl restart nvidia-persistenced.service" /stub/log) == 1 ))'
rm -f /var/run/cdi/nvidia.yaml
run "${G}" --check
expect "--check fails a missing spec" has "${out}" "FAIL  /var/run/cdi/nvidia.yaml gives Podman no nvidia.com/gpu=all"
expect "and the EGL library it lacks" has "${out}" "FAIL  /var/run/cdi/nvidia.yaml gives containers no EGL library"
rm -f /stub/enabled.nvidia-cdi-refresh.service
run "${G}" --check
expect "--check fails nvidia-cdi-refresh disabled" has "${out}" "FAIL  nvidia-cdi-refresh.service is not enabled"
touch /stub/cdi-fails
run "${G}"
expect "a refresh that fails is refused" refused "nvidia-cdi-refresh could not write"
rm -f /stub/cdi-fails
rm -f /stub/active.nvidia-persistenced.service
run "${G}" --check
expect "--check fails nvidia-persistenced stopped" has "${out}" "FAIL  nvidia-persistenced is not running"
touch /stub/persistenced-fails
run "${G}"
expect "a daemon that cannot start is refused" refused "nvidia-persistenced could not start"
rm -f /stub/persistenced-fails

section "gpu: a container on the toolkit's spec, its root as each unit's"
apt-get install -y -qq --no-install-recommends podman crun busybox-static python3-yaml >/dev/null 2>&1 ||
  { echo "apt-get could not install Podman"; exit 2; }
systemctl restart nvidia-cdi-refresh.service >/dev/null 2>&1
icd() { python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["ICD"][sys.argv[2]])' "$@"; }
ICD="${W}/config/static/ollama/nvidia_icd.json"
VK="$(icd "${ICD}" library_path)"
expect "Ollama's ICD file names the Vulkan version Debian's does" \
  eval '[[ "$(icd "${ICD}" api_version)" == "$(icd /usr/share/vulkan/icd.d/nvidia_icd.json api_version)" ]]'
expect "and ${VK}, which answers Vulkan's loader and needs no library of X11's" \
  eval 'python3 -I -c "import ctypes, sys; ctypes.CDLL(sys.argv[1]).vk_icdGetInstanceProcAddr" "${VK}" && ! ldd "/usr/lib/x86_64-linux-gnu/nvidia/current/${VK}" | grep -q libX'
# The module's own file, for the hook that keeps the driver in a container
# from making nodes.
mkdir -p /stub/driver/nvidia
echo 'ModifyDeviceFiles: 1' >/stub/driver/nvidia/params
mount --bind /stub/driver /proc/driver
# In the container: each hook's work, or what lacks it.
cat >/stub/hooked <<'STUB'
status=0
lacks() { echo "lacks $1"; status=1; }
[ -s "/usr/lib/x86_64-linux-gnu/nvidia/current/$1" ] || lacks "the links to the driver"
grep -q "$1" /etc/ld.so.cache || lacks "the driver in the linker's cache"
grep -qx 'ModifyDeviceFiles: 0' /proc/driver/nvidia/params || lacks "the module's file, changed"
[ -c /dev/dri/by-path/pci-0000:01:00.0-render ] || lacks "the links to the card"
if (: </dev/dri/renderD128) 2>&1 | grep -q 'ermission denied'; then lacks "a card it can open"; fi
exit "${status}"
STUB
# A container on a root of BusyBox alone, with the card and the root and
# tmpfs options of $1's unit, as the sed script $2 leaves them. A hook says
# which folder it could not write in, which crun shows by its annotation alone.
made() {
  local key value root status=0 flags=(--rm --network none --cgroups disabled -v /stub/driver:/proc/driver:ro)
  flags+=(--annotation run.oci.hooks.stderr=/stub/hooks.log)
  : >/stub/hooks.log
  root="$(mktemp -d)"
  mkdir -p "${root}"/{bin,dev,etc,proc,run,sys,tmp,usr/lib/x86_64-linux-gnu}
  cp /bin/busybox "${root}/bin/sh"
  cp /bin/busybox "${root}/bin/grep"
  cp /stub/hooked "${root}/bin/hooked"
  while IFS='=' read -r key value; do
    case "${key}" in
      ReadOnly) flags+=("--read-only=${value}") ;;
      ReadOnlyTmpfs) flags+=("--read-only-tmpfs=${value}") ;;
      Tmpfs) flags+=(--tmpfs "${value}") ;;
      AddDevice) flags+=(--device "${value}") ;;
    esac
  done < <(sed "${2:-}" "/units/media-$1.container")
  podman --storage-driver vfs run "${flags[@]}" --rootfs "${root}" /bin/sh /bin/hooked "${VK}" || status=$?
  cat /stub/hooks.log
  return "${status}"
}
python3 -I /work/tools/quadlet.py units "${W}" /units --profile '*' >/dev/null 2>&1
mapfile -t units < <(grep -l '^AddDevice=nvidia' /units/media-*.container | sed 's|.*/media-||; s|\.container$||')
expect "the units render, media-ollama's among those with the card" eval '[[ " ${units[*]} " == *" ollama "* ]]'
for unit in "${units[@]}"; do
  run made "${unit}"
  expect "media-${unit}'s root takes what each of NVIDIA's hooks writes" eval '(( rc == 0 ))'
done
mapfile -t folders < <(sed -n 's/^Tmpfs=\([^:]*\):.*/\1/p' /units/media-ollama.container | grep -vx /tmp)
for path in "${folders[@]}"; do
  run made ollama "\\|^Tmpfs=${path}:|d"
  expect "without its tmpfs at ${path}, media-ollama's is refused by a hook" \
    eval '(( rc != 0 )) && has "${out}" "error executing hook" && has "${out}" "read-only file system"'
done
run made ollama 's|^\(Tmpfs=/dev/dri:.*\),dev|\1|'
expect "without dev at /dev/dri, it is made and could not open the card" \
  eval '(( rc != 0 )) && has "${out}" "lacks a card it can open"'
umount /proc/driver

printf '\n%s passed, %s failed, %s skipped\n' "${passed}" "${failed}" "${skipped}"
(( failed == 0 ))
