#!/usr/bin/env bash
# The library disk the VM was given whole (docs/01-proxmox.md, section 2),
# made ready for DATA_ROOT and BACKUP_DEST: setup's storage step, before the
# host step makes the trees on it. Run as root.
#
#   scripts/storage.sh            apply
#   scripts/storage.sh --check    report, as smoke.sh does
#
# MEDIA_DISK names the disk, the one gateway/scripts/proxmox-vm.sh's
# --data-disk attaches as scsi1 by default. A blank disk gets two ext4
# partitions: backup, a fifth of the disk up to 200 GiB, for the nightly
# archives, and media, the rest, for the library. A disk already holding a
# filesystem labelled media, ext4 or XFS, keeps it as it is, with one
# labelled backup beside it if it has one. Any other disk is refused
# untouched. Each is mounted by its label from /etc/fstab, media at DATA_ROOT
# and backup at BACKUP_DEST's parent, with nofail, so that a disk missing at
# boot leaves the VM reachable and the containers that bind either waiting
# for it (docs/decisions.md). A VM with no such disk keeps both on its own
# disk, and is told so.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env .env

mode=apply
case "${1:-}" in
  "") ;;
  --check) mode=check ;;
  *) echo "usage: scripts/storage.sh [--check]" >&2; exit 2 ;;
esac
[[ "${mode}" == check ]] || require_root

DEFAULT_DISK=/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1
DISK="${MEDIA_DISK:-${DEFAULT_DISK}}"
FSTAB=/etc/fstab
GIB=$((1 << 30))
BACKUP_MAX=$((200 * GIB))
DISK_MIN=$((16 * GIB))
DATA_ROOT="${DATA_ROOT%/}"
BACKUP_MOUNT="${BACKUP_DEST%/*}"

ok() { printf 'OK    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; }
note() { printf 'note  %s\n' "$1"; }
die() { printf '%s\n' "$*" >&2; exit 1; }

case "${BACKUP_MOUNT}" in
  "" | / | /srv | /home | /var | /mnt | /media | /opt | /usr | /etc | /root | /boot | /tmp)
    die "BACKUP_DEST is ${BACKUP_DEST}, and its parent, ${BACKUP_MOUNT:-/}, is no place to mount a partition: give it one of its own, as .env.example's /srv/backup/media has /srv/backup." ;;
esac

# What blkid reads off a device itself, not udev's database, which a
# container lacks: one value, or nothing.
probe() { blkid -p -o value -s "$2" "$1" 2>/dev/null || true; }
# The disk and its partitions, the disk first.
devices() { lsblk -nrpo NAME "$1"; }
labelled() {
  local d
  for d in $(devices "$1"); do
    [[ "$(probe "${d}" LABEL)" == "$2" ]] && { echo "${d}"; return 0; }
  done
  return 0
}
# The fstab line for a label: its mount point, type and options, or nothing.
fstab_of() { awk -v l="LABEL=$1" '$1 == l {print $2, $3, $4; exit}' "${FSTAB}" 2>/dev/null; }

if [[ ! -b "${DISK}" ]]; then
  if [[ -z "${MEDIA_DISK:-}" ]]; then
    if [[ "${mode}" == check ]]; then
      note "no library disk at ${DISK}: DATA_ROOT and BACKUP_DEST are on the VM's own disk (docs/01-proxmox.md, section 2)"
    else
      echo "No library disk at ${DISK}, so DATA_ROOT and BACKUP_DEST stay on the VM's own disk."
      echo "gateway/scripts/proxmox-vm.sh --data-disk gives a new VM one, and docs/01-proxmox.md section 2 an existing one."
    fi
    exit 0
  fi
  [[ "${mode}" == check ]] && { bad "MEDIA_DISK is ${DISK}, which is no disk here: lsblk lists them"; exit 0; }
  die "MEDIA_DISK is ${DISK}, which is no disk here: lsblk lists them."
fi
dev="$(readlink -f "${DISK}")"
case "$(lsblk -ndro TYPE "${dev}" 2>/dev/null)" in
  disk | loop) ;;
  *) die "${DISK} is ${dev}, which is no whole disk: name the disk, not a partition or a volume." ;;
esac

if [[ "${mode}" == check ]]; then
  for pair in "media ${DATA_ROOT}" "backup ${BACKUP_MOUNT}"; do
    label="${pair%% *}" want="${pair#* }"
    part="$(labelled "${dev}" "${label}")"
    if [[ -z "${part}" ]]; then
      [[ "${label}" == backup ]] && { note "${DISK} has no filesystem labelled backup, so BACKUP_DEST is on another disk"; continue; }
      bad "${DISK} has no filesystem labelled media: make storage sets it up"
      continue
    fi
    at="$(findmnt -nro TARGET "${part}" 2>/dev/null | head -n 1 || true)"
    if [[ "${at}" == "${want}" ]]; then
      ok "${part}, labelled ${label}, is mounted at ${want}"
    else
      bad "${part}, labelled ${label}, is mounted at ${at:-nothing}, not ${want}: make storage mounts it"
    fi
    opts="$(fstab_of "${label}")"
    opts="${opts##* }"
    [[ -z "${opts}" || ",${opts}," == *,nofail,* ]] ||
      bad "LABEL=${label}'s line in ${FSTAB} has no nofail, so a disk missing at boot stops the VM in emergency mode: make storage adds it"
  done
  exit 0
fi

# --- apply -------------------------------------------------------------------
media="$(labelled "${dev}" media)"
if [[ -z "${media}" ]]; then
  held="$(for d in $(devices "${dev}"); do wipefs --noheadings -O DEVICE,TYPE,LABEL "${d}" 2>/dev/null; done)"
  half=0
  ! half_partitioned "${dev}" media || half=1
  if (( ! half )) && { [[ -n "${held}" ]] || (( $(devices "${dev}" | wc -l) > 1 )); }; then
    [[ -n "${held}" ]] || held="$(lsblk -no NAME,SIZE,TYPE "${dev}")"
    {
      echo "${DISK} (${dev}) is not blank, and holds no filesystem labelled media:"
      sed 's/^/  /' <<<"${held}"
      echo "Nothing was changed. To keep a library on it, label its filesystem media"
      echo "(e2label <partition> media, or xfs_admin -L media <partition>) and run this again."
      echo "To start it blank, which erases everything on it: wipefs -a on each of its"
      echo "partitions, then on ${dev}."
    } >&2
    exit 1
  fi
  size="$(blockdev --getsize64 "${dev}")"
  (( size >= DISK_MIN )) || die "${DISK} holds $((size / GIB)) GiB, under the 16 GiB a library disk is given at the least."
  backup=$(( size / 5 ))
  (( backup <= BACKUP_MAX )) || backup=${BACKUP_MAX}
  backup_mib=$(( backup >> 20 ))
  if (( half )); then
    echo "Going on with ${DISK}, which an earlier run partitioned and did not finish."
  else
    echo "Partitioning ${DISK}, which is blank: ${backup_mib} MiB labelled backup, and the rest labelled media."
  fi
  (( half )) || printf 'label: gpt\nsize=%sMiB, name=backup\nname=media\n' "${backup_mib}" | sfdisk --quiet --wipe always "${dev}"
  # A kernel that declines sfdisk's re-read of the table is handed each
  # partition by partx instead.
  parts_of() { lsblk -nrpo NAME,TYPE "${dev}" | awk '$2 == "part" {print $1}'; }
  [[ "$(parts_of | wc -l)" == 2 ]] || partx -a "${dev}" 2>/dev/null || true
  ! command -v udevadm >/dev/null || udevadm settle 2>/dev/null || true
  mapfile -t parts < <(parts_of)
  (( ${#parts[@]} == 2 )) || die "sfdisk wrote ${dev}'s table, and the kernel shows ${#parts[@]} partitions on it, not 2: partx -a ${dev}, then run this again."
  mkfs.ext4 -q -F -L backup "${parts[0]}"
  # Few, large files: an inode per MiB rather than per 16 KiB leaves tens of
  # GiB of a multi-terabyte disk to the library. Nothing of root's writes
  # there, so none of it is reserved for root.
  mkfs.ext4 -q -L media -T largefile -m 0 "${parts[1]}"
  media="${parts[1]}"
fi

type="$(probe "${media}" TYPE)"
case "${type}" in
  ext4 | xfs) ;;
  *) die "${media}, labelled media, is ${type:-of no type blkid knows}. Sonarr's and Radarr's hardlinks and the containers' owners need ext4 or XFS: copy the library off, format it, and copy it back." ;;
esac
backup_part="$(labelled "${dev}" backup)"

# Nothing is mounted over files: they would be hidden, and the stack would
# seem to have lost them.
mount_over() {
  local at="$1"
  mountpoint -q "${at}" &&
    die "${at} is a mount of $(findmnt -nro SOURCE --mountpoint "${at}") already, not of ${DISK}: unmount it, then run this again."
  [[ -z "$(find "${at}" -mindepth 1 -type f -print -quit 2>/dev/null)" ]] ||
    die "${at} holds files on the VM's own disk, which mounting ${DISK} there would hide. Move them off it, then run this again."
}

fstab_line() {
  local label="$1" at="$2" fs="$3" have
  have="$(fstab_of "${label}")"
  if [[ -n "${have}" ]]; then
    [[ "${have%% *}" == "${at}" ]] ||
      die "${FSTAB} mounts LABEL=${label} at ${have%% *}, and .env wants it at ${at}: change one to match the other."
    [[ ",${have##* }," == *,nofail,* ]] && return 0
    sed -i -E "/^LABEL=${label}[[:space:]]/ s/^([^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+[[:space:]]+)([^[:space:]]+)/\\1\\2,nofail/" "${FSTAB}"
    echo "Added nofail to LABEL=${label}'s line in ${FSTAB}."
    fstab_changed=1
    return 0
  fi
  grep -qxF "${FSTAB_MARK}" "${FSTAB}" 2>/dev/null || printf '%s\n' "${FSTAB_MARK}" >>"${FSTAB}"
  printf 'LABEL=%-7s %s %s defaults,noatime,nofail 0 2\n' "${label}" "${at}" "${fs}" >>"${FSTAB}"
  echo "Added LABEL=${label} at ${at} to ${FSTAB}."
  fstab_changed=1
}

FSTAB_MARK='# The library disk, written by media/scripts/storage.sh.'
fstab_changed=0
fstab_line media "${DATA_ROOT}" "${type}"
if [[ -n "${backup_part}" ]]; then
  fstab_line backup "${BACKUP_MOUNT}" "$(probe "${backup_part}" TYPE)"
else
  echo "${DISK} has no filesystem labelled backup, so BACKUP_DEST stays where it is, on another disk."
fi
(( fstab_changed )) && [[ -d /run/systemd/system ]] && systemctl daemon-reload

for pair in "${media} ${DATA_ROOT}" "${backup_part} ${BACKUP_MOUNT}"; do
  part="${pair%% *}" at="${pair#* }"
  [[ -n "${part}" ]] || continue
  if [[ "$(findmnt -nro SOURCE "${at}" 2>/dev/null)" == "${part}" ]]; then
    echo "${part} is mounted at ${at}."
    continue
  fi
  mkdir -p "${at}"
  mount_over "${at}"
  mount "${at}"
  echo "Mounted ${part} at ${at}."
done
