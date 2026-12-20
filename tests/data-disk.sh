#!/usr/bin/env bash
# shellcheck disable=SC2016  # expanded in the shells bash -c starts, not here
# tools/data-disk.sh, the apps and personal VMs' storage step, run in a
# privileged Debian 13 container on sparse disks attached to loop devices, a
# stub standing in for udev's nodes. The account's home and BACKUP_DEST hold
# what Podman and backup.sh leave there, which must arrive whole on the data
# disk and leave nothing beneath it. With no systemd in the container, the
# account's manager is neither stopped nor started here: tests/proxmox-vm.sh
# does that in a booted VM. Each case states what it expects, and the run
# exits 1 if any does not hold. A case the container cannot run is skipped,
# and named. Run it when the script changes.
#
#   tests/data-disk.sh    needs Podman, or Docker, that can run a privileged
#                         container with loop devices, and Debian's archive
#                         over HTTP
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:a6a49c76a9f57125e5351d1fabd20e68b6ee5a0d4a2346dc95e793f240f081c9"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  "${engine}" run --rm --privileged --network host -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
    -e http_proxy -e https_proxy -e no_proxy -v "${ROOT}:/tree:ro" "${IMAGE}" \
    bash /tree/tests/data-disk.sh --inside
  exit $?
fi

# --- inside the container, as root -------------------------------------------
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
W=/work/apps
run() { out="$(cd "${W}" && ../tools/data-disk.sh . "$@" 2>&1)"; rc=$?; }
done_with() { (( rc == 0 )) && has "${out}" "$1"; }
refused() { (( rc == 1 )) && has "${out}" "$1"; }
clean() { (( rc == 0 )) && has "${out}" "$1" && lacks "${out}" FAIL; }
envset() { sed -i "s|^$1=.*|$1=$2|" "${W}/.env"; }
tune() { tune2fs -l "$1" | sed -n "s/^$2: *//p"; }
label_of() { blkid -p -o value -s LABEL "$1" 2>/dev/null; }
type_of() { blkid -p -o value -s TYPE "$1" 2>/dev/null; }
src_of() { findmnt -nro SOURCE --mountpoint "$1" 2>/dev/null; }
# The kernel grows a mounted ext4 for a holder of CAP_SYS_RESOURCE alone, and
# a privileged container has it only where its engine does.
resource_cap() { (( (0x$(sed -n 's/^CapEff:[[:space:]]*//p' /proc/self/status) >> 24) & 1 )); }

export DEBIAN_FRONTEND=noninteractive
printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 0755 /usr/sbin/policy-rc.d
apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
apt-get install -y -qq --no-install-recommends fdisk e2fsprogs xfsprogs procps python3 >/dev/null 2>&1 ||
  { echo "apt-get could not install the tools the step uses"; exit 2; }

mkdir -p /work /disks
cp -a /tree/apps /tree/personal /tree/tools /work/
for vm in apps personal; do
  cp "/tree/tests/fixtures/${vm}.env" "/work/${vm}/.env"
  chmod 0600 "/work/${vm}/.env"
done
FSTAB0='# UNCONFIGURED FSTAB FOR BASE SYSTEM'
DD=/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1
H=/var/lib/selfhost-apps/podman
B=/srv/backup
DROPIN=/etc/systemd/system/user@2000.service.d/selfhost-data-disk.conf
groupadd -g 2000 apps
useradd -u 2000 -g 2000 -M -d "${H}" -s /usr/sbin/nologin apps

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
unmount() { umount "${H}" "${B}" /var/lib/selfhost-personal/podman 2>/dev/null; }
cleanup() {
  local l
  unmount
  for l in "${LOOPS[@]}"; do losetup -d "${l}" 2>/dev/null; done
}
trap cleanup EXIT
# A sparse disk of $2 on a loop device that scans its partitions, in DEV,
# under the name Proxmox gives scsi1.
disk() {
  local f="/disks/$1.img"
  truncate -s "$2" "${f}"
  DEV="$(losetup -f)"
  [[ -b "${DEV}" ]] || mknod "${DEV}" b 7 "${DEV#/dev/loop}"
  losetup -P "${DEV}" "${f}" || { echo "losetup could not attach ${f}"; exit 2; }
  LOOPS+=("${DEV}")
  udevadm settle
  mkdir -p "${DD%/*}"
  ln -sfn "${DEV}" "${DD}"
}
undisk() {
  unmount
  losetup -d "${DEV}"
  rm -f /run/blkid/blkid.tab "${DEV}"p[0-9]* "${DD}"
  rm -f /disks/*.img
  printf '%s\n' "${FSTAB0}" >/etc/fstab
}
# A partition table of $@'s sizes in MiB, an empty one taking the rest.
table() {
  local s spec="label: gpt"
  for s in "$@"; do
    if [[ -n "${s}" ]]; then spec+=$'\n'"size=${s}MiB"; else spec+=$'\n,'; fi
  done
  sfdisk --quiet "${DEV}" <<<"${spec}"
  partx -a "${DEV}" 2>/dev/null
  udevadm settle
}
# What the account's home holds once Podman has pulled an image and run a
# container: a layer with a hard link, a symbolic link, an overlay's whiteout
# and an opaque directory's extended attribute, all the account's. And an
# archive in BACKUP_DEST, root's.
plant() {
  local d="${H}/.local/share/containers/storage/overlay/0a1b/diff"
  install -d -o 2000 -g 2000 -m 0700 "${H}"
  install -d -o 2000 -g 2000 -m 0755 "${d}/etc"
  head -c 300000 /dev/urandom >"${d}/layer.bin"
  ln "${d}/layer.bin" "${d}/layer.link"
  ln -s layer.bin "${d}/latest"
  mknod "${d}/etc/deleted" c 0 0
  python3 -I -c 'import os, sys; os.setxattr(sys.argv[1], "user.overlay.opaque", b"y")' "${d}/etc"
  chown -R -h 2000:2000 "${H}/.local"
  chmod 0640 "${d}/layer.bin"
  install -d -m 0700 "${B}/apps"
  head -c 100000 /dev/urandom >"${B}/apps/apps-20261214T020000.tar.gz"
}
# Each entry under $1 by its path, owner, mode and type, with a file's links,
# a directory's opaque attribute and a file's checksum. A new filesystem's
# lost+found is not the account's.
manifest() {
  (cd "$1" && find . -path ./lost+found -prune -o -printf '%p %u:%g %m %y\n' | sort
   find . -path ./lost+found -prune -o -type f -printf '%p links %n\n' | sort
   python3 -I -c 'import os, sys
for root, dirs, files in os.walk(sys.argv[1]):
    for n in dirs + files:
        p = os.path.join(root, n)
        if not os.path.islink(p) and "user.overlay.opaque" in os.listxattr(p):
            print("opaque", os.path.relpath(p, sys.argv[1]))' . | sort
   find . -path ./lost+found -prune -o -type f -exec sha256sum {} + | sort -k 2)
}
empty() { [[ -z "$(find "$1" -mindepth 1 -print -quit)" ]]; }
printf '%s\n' "${FSTAB0}" >/etc/fstab

section "no data disk"
run
expect "it says so" done_with "No data disk at ${DD}, so the account's images and BACKUP_DEST stay on the VM's own disk."
expect "... and changes nothing" test "$(cat /etc/fstab)" = "${FSTAB0}"
run --check
expect "--check notes it" done_with "note  no data disk at ${DD}"

section "BACKUP_DEST's parent"
envset BACKUP_DEST /srv/apps-backup
disk parent 16G
run
expect "a parent shared with the rest of /srv: refused" refused "its parent, /srv, is no place to mount a partition"
expect "... nothing written to the disk" test -z "$(blkid -p "${DEV}" 2>/dev/null)"
envset BACKUP_DEST /srv/backup/apps
undisk

section "a blank disk of 64 GiB"
plant
home_before="$(manifest "${H}")" backup_before="$(manifest "${B}")"
disk blank 64G
run
expect "exit 0, a fifth of it for the archives" done_with "Partitioning ${DD}, which is blank: 13107 MiB labelled backup, and the rest labelled podman."
expect "... backup and podman, each ext4" test "$(label_of "${DEV}p1") $(type_of "${DEV}p1") $(label_of "${DEV}p2") $(type_of "${DEV}p2")" = "backup ext4 podman ext4"
expect "... nothing held back for root on podman, the default on backup" \
  bash -c '[[ "$1" == 0 && "$2" -gt 0 ]]' _ "$(tune "${DEV}p2" 'Reserved block count')" "$(tune "${DEV}p1" 'Reserved block count')"
expect "... both in /etc/fstab by label, with nofail, under the step's mark" test "$(tail -n 3 /etc/fstab)" = \
  "# The data disk, written by tools/data-disk.sh.
LABEL=podman  ${H} ext4 defaults,noatime,nofail 0 2
LABEL=backup  ${B} ext4 defaults,noatime,nofail 0 2"
expect "... podman mounted at the account's home, backup at BACKUP_DEST's parent" test "$(src_of "${H}") $(src_of "${B}")" = "${DEV}p2 ${DEV}p1"
expect "... the home's files whole: owners, modes, links, the whiteout and the attribute" test "$(manifest "${H}")" = "${home_before}"
expect "... the archive whole" test "$(manifest "${B}")" = "${backup_before}"
expect "... the home itself still the account's, 0700" test "$(stat -c '%u:%g %a' "${H}")" = "2000:2000 700"
expect "... saying what it moved" bash -c '[[ "$1" == *"Moving what '"${H}"' holds onto"* && "$1" == *"Moving what '"${B}"' holds onto"* ]]' _ "${out}"
expect "... user@2000.service made to require the home's mount" test "$(cat "${DROPIN}")" = \
  "# Written by tools/data-disk.sh: the account's home is on the data disk.
[Unit]
RequiresMountsFor=${H}"
unmount
expect "... nothing left beneath either mount" bash -c '[[ -z "$(find "$1" "$2" -mindepth 1 -print -quit)" ]]' _ "${H}" "${B}"
mount "${H}"
mount "${B}"

section "again"
fstab="$(cat /etc/fstab)"
run
expect "exit 0, both already mounted" bash -c '[[ $1 -eq 0 && "$2" == *"${3}p2 is mounted at"* && "$2" == *"${3}p1 is mounted at"* ]]' _ "${rc}" "${out}" "${DEV}"
expect "... nothing moved, nothing added" bash -c '[[ "$1" != *Moving* && "$1" != *Added* && "$2" == "$3" ]]' _ "${out}" "${fstab}" "$(cat /etc/fstab)"
run --check
expect "--check: both mounted where they belong, and the manager waits for the home" clean "OK    user@2000.service requires ${H}'s mount"
expect "... podman's mount named" has "${out}" "OK    ${DEV}p2, labelled podman, is mounted at ${H}"

section "drift, then the step again"
rm -f "${DROPIN}"
sed -i -E "/^LABEL=podman/ s/,nofail//" /etc/fstab
umount "${B}"
run --check
expect "--check: the drop-in gone" has "${out}" "FAIL  ${DROPIN} is missing or not as make storage writes it"
expect "... the line without nofail" has "${out}" "FAIL  LABEL=podman's line in /etc/fstab has no nofail"
expect "... backup not mounted" has "${out}" "FAIL  ${DEV}p1, labelled backup, is mounted at nothing, not ${B}"
run
expect "the step puts each back" bash -c '[[ $1 -eq 0 && "$2" == *"Added nofail to LABEL=podman"* && "$2" == *"user@2000.service now requires"* && "$2" == *"Mounted ${3}p1 at /srv/backup."* ]]' _ "${rc}" "${out}" "${DEV}"
run --check
expect "... and --check passes" clean "OK    user@2000.service requires"

section "the disk grown on the host"
home_before="$(manifest "${H}")" backup_before="$(manifest "${B}")"
truncate -s 96G /disks/blank.img
losetup -c "${DEV}"
run --check
expect "--check notes the room past podman" has "${out}" "note  32 GiB at the end of ${DD} lie past podman, its last partition: make storage grows podman into them"
run
expect "podman grown into it while mounted" has "${out}" "Growing ${DEV}p2, labelled podman, by 32 GiB into the end of ${DD}, which grew."
expect "... nothing of sfdisk's said" lacks "${out}" "GPT"
expect "... the table sound, its copy at the disk's end" bash -c 'sfdisk --verify "$1" 2>&1 | grep -q "No errors detected"' _ "${DEV}"
if resource_cap; then
  expect "... exit 0, its filesystem with it" done_with "podman's filesystem now fills ${DEV}p2, 83 GiB."
  expect "... as df sees it" bash -c '[[ "$(df -BG --output=size "$1" | tail -n 1 | tr -d " G")" -ge 82 ]]' _ "${H}"
else
  skip "ext4 grown while mounted: this container lacks CAP_SYS_RESOURCE"
  expect "... the kernel's refusal said, the partition grown regardless" refused "resize2fs could not grow ${DEV}p2"
  umount "${H}"
  e2fsck -fp "${DEV}p2" >/dev/null && resize2fs "${DEV}p2" >/dev/null 2>&1
  mount "${H}"
fi
expect "... still mounted, backup untouched" test "$(src_of "${H}") $(src_of "${B}") $(blockdev --getsize64 "${DEV}p1")" = "${DEV}p2 ${DEV}p1 $((13107 << 20))"
expect "... the home's files and the archive whole" test "$(manifest "${H}")$(manifest "${B}")" = "${home_before}${backup_before}"
run
expect "again: nothing grown" bash -c '[[ $1 -eq 0 && "$2" != *Growing* && "$2" != *"now fills"* ]]' _ "${rc}" "${out}"
run --check
expect "... and --check notes nothing" clean "OK    user@2000.service requires"
expect "... no room named" lacks "${out}" "GiB at the end of"

section "the disk kept, the VM rebuilt"
printf 'kept\n' >"${H}/kept"
unmount
rm -rf "${H:?}" "${DROPIN:?}"
printf '%s\n' "${FSTAB0}" >/etc/fstab
run
expect "exit 0, the disk adopted, not partitioned" bash -c '[[ $1 -eq 0 && "$2" != *Partitioning* ]]' _ "${rc}" "${out}"
expect "... its files there, at a home that did not exist" test "$(cat "${H}/kept" 2>/dev/null)" = kept
unmount
printf '%s\n' "${FSTAB0}" >/etc/fstab
W=/work/personal
run
W=/work/apps
expect "the apps VM's disk given to the personal VM: refused, naming its archives" refused "labelled backup, holds apps, and this VM keeps personal alone there: it is another VM's data disk"
expect "... nothing mounted, /etc/fstab as it was" bash -c '[[ -z "$(findmnt -nro SOURCE --mountpoint /var/lib/selfhost-personal/podman)" && -z "$(findmnt -nro SOURCE --mountpoint /srv/backup)" && "$(cat /etc/fstab)" == "$1" ]]' _ "${FSTAB0}"
undisk

section "refusals"
disk photos 16G
mkfs.ext4 -q -L photos "${DEV}"
run
expect "a disk holding something else: refused, naming it" refused "is not blank, and holds no filesystem labelled podman"
expect "... untouched" test "$(label_of "${DEV}") $(cat /etc/fstab)" = "photos ${FSTAB0}"
undisk
disk small 4G
run
expect "a disk under 8 GiB: refused" refused "holds 4 GiB, under the 8 GiB a data disk is given at the least."
undisk
disk ext2 16G
table ""
mkfs.ext2 -q -L podman "${DEV}p1"
run
expect "podman on ext2: refused" refused "labelled podman, is ext2, and the step takes ext4 or XFS alone."
undisk
disk xfs 16G
table ""
mkfs.xfs -q -L podman "${DEV}p1"
printf '%s\n' "${FSTAB0}" "LABEL=podman /srv/elsewhere xfs defaults 0 2" >/etc/fstab
run
expect "/etc/fstab mounting podman elsewhere: refused" refused "mounts LABEL=podman at /srv/elsewhere, and this VM wants it at ${H}"
printf '%s\n' "${FSTAB0}" >/etc/fstab
mkdir -p "${H}/.local/share/containers/storage/overlay"
mount -t tmpfs tmpfs "${H}/.local/share/containers/storage/overlay"
run
expect "a mount beneath the home: refused, nothing moved" bash -c '[[ $1 -eq 1 && "$2" == *"Something is mounted beneath"* && -z "$(findmnt -nro SOURCE --mountpoint "$3")" ]]' _ "${rc}" "${out}" "${H}"
umount "${H}/.local/share/containers/storage/overlay"
mount -t tmpfs tmpfs "${H}"
run
expect "the home a mount of something else: refused" refused "${H} is a mount of tmpfs already, not of ${DEV}p1"
umount "${H}"
printf '%s\n' "${FSTAB0}" >/etc/fstab
setpriv --reuid=2000 --regid=2000 --clear-groups sleep 300 &
sleeper=$!
run
kill "${sleeper}" 2>/dev/null
wait "${sleeper}" 2>/dev/null
expect "the account's processes still running after 30 seconds: refused" refused "The account 2000's processes are still running after 30 seconds"
expect "... the home not moved" test -z "$(src_of "${H}")"
run
expect "XFS labelled podman, and no backup: mounted, BACKUP_DEST left where it is" \
  bash -c '[[ $1 -eq 0 && "$(findmnt -nro SOURCE --mountpoint "$3")" == "${4}p1" && "$2" == *"no filesystem labelled backup, so BACKUP_DEST stays where it is"* ]]' _ "${rc}" "${out}" "${H}" "${DEV}"
run --check
expect "... --check notes the archives on the VM's own disk" has "${out}" "note  ${DD} has no filesystem labelled backup, so BACKUP_DEST is on the VM's own disk"
truncate -s 24G /disks/xfs.img
losetup -c "${DEV}"
run
expect "XFS grown into a disk grown by 8 GiB" bash -c '[[ $1 -eq 0 && "$2" == *"Growing ${3}p1, labelled podman, by 8 GiB"* && "$2" == *"filesystem now fills ${3}p1, 24 GiB."* ]]' _ "${rc}" "${out}" "${DEV}"
expect "... XFS itself the size of its partition" bash -c '[[ "$(df -BG --output=size "$1" | tail -n 1 | tr -d " G")" -ge 23 ]]' _ "${H}"
run
expect "... again: nothing grown" bash -c '[[ $1 -eq 0 && "$2" != *Growing* && "$2" != *"now fills"* ]]' _ "${rc}" "${out}"
undisk
disk notlast 16G
table 4096 1024
mkfs.ext4 -q -L podman "${DEV}p1"
mkfs.ext4 -q -L backup "${DEV}p2"
run --check
expect "podman not the last partition: --check says the room stays unused" has "${out}" "note  11 GiB at the end of ${DD} lie past ${DEV}p2, which is not podman, so make storage leaves them unused"
run
expect "... the step says so and grows nothing" bash -c '[[ $1 -eq 0 && "$2" == *"11 GiB at the end of"*"lie past ${3}p2, which is not podman, so they are left unused."* && "$2" != *Growing* && "$(blockdev --getsize64 "${3}p1")" == $((4096 << 20)) ]]' _ "${rc}" "${out}" "${DEV}"
undisk

section "a disk of 1.1 TiB"
disk large 1100G
run
expect "the archives' partition held to 200 GiB" done_with "which is blank: 204800 MiB labelled backup, and the rest labelled podman."
undisk

section "the personal VM"
W=/work/personal
rm -f "${DROPIN}"
disk personal 32G
run
expect "exit 0, podman at the personal account's home" bash -c '[[ $1 -eq 0 && "$(findmnt -nro SOURCE --mountpoint /var/lib/selfhost-personal/podman)" == "${2}p2" ]]' _ "${rc}" "${DEV}"
expect "... and its manager made to wait for it" test "$(tail -n 1 "${DROPIN}")" = "RequiresMountsFor=/var/lib/selfhost-personal/podman"
undisk

printf '\n%d passed, %d failed, %d skipped\n' "${passed}" "${failed}" "${skipped}"
(( failed == 0 ))
