#!/usr/bin/env bash
# The data disk a rootless VM is given from the Proxmox host's HDD, storage
# hdd (gateway/docs/08-proxmox.md §10), made ready for the stack account's
# home, where its images and containers are kept, and for BACKUP_DEST: the
# apps and personal VMs' storage step, ahead of the host step. Run as root.
#
#   tools/data-disk.sh <dir>            apply
#   tools/data-disk.sh <dir> --check    report, as smoke.sh does
#
# <dir> is the VM's directory, whose scripts/lib.sh names the account's home,
# STACK_HOME, and whose .env gives BACKUP_DEST and PUID. The disk is the one
# gateway/scripts/proxmox-vm.sh attaches as scsi1. A blank disk gets two ext4
# partitions: backup, a fifth of the disk up to 200 GiB, for the nightly
# archives, and podman, the rest. A disk already holding a filesystem
# labelled podman, ext4 or XFS, keeps it as it is, with one labelled backup
# beside it if it has one, unless its backup filesystem holds another VM's
# archives. Any other disk is refused untouched. A disk grown on the host has
# podman, when it is the last partition, grown into the room, its filesystem
# with it, while mounted. Each is
# mounted by its label from /etc/fstab with nofail, podman at STACK_HOME and
# backup at BACKUP_DEST's parent. What either directory held on the VM's own
# disk is copied onto its filesystem first and then removed from beneath it,
# the account's processes stopped while its home moves and started again
# after. The account's manager, user@PUID.service, then requires the home's
# mount, so a disk missing at boot keeps the stack down rather than letting
# Podman start afresh on the VM's own disk. A VM with no such disk keeps both
# on its own disk, and is told so.
set -euo pipefail

dir="$(cd "${1:?usage: tools/data-disk.sh <dir> [--check]}" && pwd)"
mode=apply
case "${2:-}" in
  "") ;;
  --check) mode=check ;;
  *) echo "usage: tools/data-disk.sh <dir> [--check]" >&2; exit 2 ;;
esac
# shellcheck disable=SC2034  # read by the lib.sh sourced next
ROOT="${dir}"
# shellcheck source=/dev/null
source "${dir}/scripts/lib.sh"
load_env "${dir}/.env"
[[ "${mode}" == check ]] || require_root

DISK=/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1
FSTAB=/etc/fstab
FSTAB_MARK="# The data disk, written by tools/data-disk.sh."
GIB=$((1 << 30))
BACKUP_MAX=$((200 * GIB))
DISK_MIN=$((8 * GIB))
HOME_DIR="${STACK_HOME:?scripts/lib.sh sets no STACK_HOME}"
BACKUP_MOUNT="${BACKUP_DEST%/*}"
DROPIN="/etc/systemd/system/user@${PUID:?PUID must be set in .env}.service.d/selfhost-data-disk.conf"

ok() { printf 'OK    %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; }
note() { printf 'note  %s\n' "$1"; }
die() { printf '%s\n' "$*" >&2; exit 1; }

case "${BACKUP_MOUNT}" in
  "" | / | /srv | /home | /var | /mnt | /media | /opt | /usr | /etc | /root | /boot | /tmp)
    die "BACKUP_DEST is ${BACKUP_DEST}, and its parent, ${BACKUP_MOUNT:-/}, is no place to mount a partition: give it one of its own, as .env.example's has /srv/backup." ;;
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
dropin_text() {
  printf '%s\n' "# Written by tools/data-disk.sh: the account's home is on the data disk." \
    "[Unit]" "RequiresMountsFor=${HOME_DIR}"
}
# A disk grown on the host keeps its partitions as they were. The last of
# them, and the bytes past its end, by the kernel's own account in sysfs,
# whose sectors are 512 bytes whatever the disk's. A MiB is kept back for
# the GPT's copy at the end and the table's alignment.
last_part() {
  local name="${1##*/}" p e end=0 last=""
  for p in "/sys/class/block/${name}/${name}"*; do
    [[ -f "${p}/partition" ]] || continue
    e=$(( $(<"${p}/start") + $(<"${p}/size") ))
    (( e > end )) && { end=${e}; last="/dev/${p##*/}"; }
  done
  echo "${last} ${end}"
}
room_after() {
  local end
  end="$(last_part "$1")"
  end="${end##* }"
  (( end > 0 )) || { echo 0; return 0; }
  echo $(( ($(<"/sys/class/block/${1##*/}/size") - end) * 512 - (1 << 20) ))
}
gib() { echo $(( ($1 + GIB / 2) / GIB )); }

if [[ ! -b "${DISK}" ]]; then
  if [[ "${mode}" == check ]]; then
    note "no data disk at ${DISK}: the account's images and BACKUP_DEST are on the VM's own disk (the gateway's docs/08-proxmox.md §10)"
  else
    echo "No data disk at ${DISK}, so the account's images and BACKUP_DEST stay on the VM's own disk."
    echo "gateway/scripts/proxmox-vm.sh gives a new VM one from the host's storage hdd, and the gateway's"
    echo "docs/08-proxmox.md §10 an existing one."
  fi
  exit 0
fi
dev="$(readlink -f "${DISK}")"
case "$(lsblk -ndro TYPE "${dev}" 2>/dev/null)" in
  disk | loop) ;;
  *) die "${DISK} is ${dev}, which is no whole disk." ;;
esac

if [[ "${mode}" == check ]]; then
  for pair in "podman ${HOME_DIR}" "backup ${BACKUP_MOUNT}"; do
    label="${pair%% *}" want="${pair#* }"
    part="$(labelled "${dev}" "${label}")"
    if [[ -z "${part}" ]]; then
      [[ "${label}" == backup ]] && { note "${DISK} has no filesystem labelled backup, so BACKUP_DEST is on the VM's own disk"; continue; }
      bad "${DISK} has no filesystem labelled podman: make storage sets it up"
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
  room="$(room_after "${dev}")"
  if (( room >= GIB )); then
    last="$(last_part "${dev}")"
    last="${last% *}"
    if [[ "$(probe "${last}" LABEL)" == podman ]]; then
      note "$(gib "${room}") GiB at the end of ${DISK} lie past podman, its last partition: make storage grows podman into them"
    else
      note "$(gib "${room}") GiB at the end of ${DISK} lie past ${last}, which is not podman, so make storage leaves them unused"
    fi
  fi
  if [[ -n "$(labelled "${dev}" podman)" ]]; then
    if cmp -s "${DROPIN}" <(dropin_text); then
      ok "user@${PUID}.service requires ${HOME_DIR}'s mount, so the stack waits for the data disk"
    else
      bad "${DROPIN} is missing or not as make storage writes it, so the stack could start on the VM's own disk without the data disk"
    fi
  fi
  exit 0
fi

# --- apply -------------------------------------------------------------------
podman_part="$(labelled "${dev}" podman)"
fresh=0
if [[ -z "${podman_part}" ]]; then
  held="$(for d in $(devices "${dev}"); do wipefs --noheadings -O DEVICE,TYPE,LABEL "${d}" 2>/dev/null; done)"
  half=0
  ! half_partitioned "${dev}" podman || half=1
  if (( ! half )) && { [[ -n "${held}" ]] || (( $(devices "${dev}" | wc -l) > 1 )); }; then
    [[ -n "${held}" ]] || held="$(lsblk -no NAME,SIZE,TYPE "${dev}")"
    {
      echo "${DISK} (${dev}) is not blank, and holds no filesystem labelled podman:"
      sed 's/^/  /' <<<"${held}"
      echo "Nothing was changed. To start it blank, which erases everything on it: wipefs -a"
      echo "on each of its partitions, then on ${dev}."
    } >&2
    exit 1
  fi
  size="$(blockdev --getsize64 "${dev}")"
  (( size >= DISK_MIN )) || die "${DISK} holds $((size / GIB)) GiB, under the 8 GiB a data disk is given at the least."
  backup=$(( size / 5 ))
  (( backup <= BACKUP_MAX )) || backup=${BACKUP_MAX}
  backup_mib=$(( backup >> 20 ))
  if (( half )); then
    echo "Going on with ${DISK}, which an earlier run partitioned and did not finish."
  else
    echo "Partitioning ${DISK}, which is blank: ${backup_mib} MiB labelled backup, and the rest labelled podman."
  fi
  (( half )) || printf 'label: gpt\nsize=%sMiB, name=backup\nname=podman\n' "${backup_mib}" | sfdisk --quiet --wipe always "${dev}"
  # A kernel that declines sfdisk's re-read of the table is handed each
  # partition by partx instead.
  parts_of() { lsblk -nrpo NAME,TYPE "${dev}" | awk '$2 == "part" {print $1}'; }
  [[ "$(parts_of | wc -l)" == 2 ]] || partx -a "${dev}" 2>/dev/null || true
  ! command -v udevadm >/dev/null || udevadm settle 2>/dev/null || true
  mapfile -t parts < <(parts_of)
  (( ${#parts[@]} == 2 )) || die "sfdisk wrote ${dev}'s table, and the kernel shows ${#parts[@]} partitions on it, not 2: partx -a ${dev}, then run this again."
  mkfs.ext4 -q -F -L backup "${parts[0]}"
  # The account writes here, never root, so none of it is held back for root.
  mkfs.ext4 -q -L podman -m 0 "${parts[1]}"
  podman_part="${parts[1]}"
  fresh=1
fi
backup_part="$(labelled "${dev}" backup)"
for part in "${podman_part}" ${backup_part:+"${backup_part}"}; do
  type="$(probe "${part}" TYPE)"
  case "${type}" in
    ext4 | xfs) ;;
    *) die "${part}, labelled $(probe "${part}" LABEL), is ${type:-of no type blkid knows}, and the step takes ext4 or XFS alone." ;;
  esac
done

# A kept disk's archives name the VM it served. Another VM's would sit beside
# this one's, and its images would run as this VM's account.
if (( ! fresh )) && [[ -n "${backup_part}" ]] &&
   [[ "$(findmnt -nro SOURCE --mountpoint "${BACKUP_MOUNT}" 2>/dev/null)" != "${backup_part}" ]]; then
  peek="$(mktemp -d /run/selfhost-data-disk.XXXXXX)"
  mount -o ro "${backup_part}" "${peek}" ||
    { rmdir "${peek}"; die "${backup_part}, labelled backup, would not mount to be read, so nothing was changed."; }
  others="$(find "${peek}" -mindepth 1 -maxdepth 1 ! -name lost+found ! -name "${BACKUP_DEST##*/}" -printf '%f\n' | sort | paste -sd ',' | sed 's/,/, /g')"
  umount "${peek}"
  rmdir "${peek}"
  [[ -z "${others}" ]] ||
    die "${backup_part}, labelled backup, holds ${others}, and this VM keeps ${BACKUP_DEST##*/} alone there: it is another VM's data disk. Nothing was changed. Detach it on the host, and give this VM its own (the gateway's docs/08-proxmox.md §10)."
fi

fstab_agrees() {
  local have
  have="$(fstab_of "$1")"
  [[ -z "${have}" || "${have%% *}" == "$2" ]] ||
    die "${FSTAB} mounts LABEL=$1 at ${have%% *}, and this VM wants it at $2: change one to match the other."
}
fstab_line() {
  local label="$1" at="$2" fs="$3" have
  have="$(fstab_of "${label}")"
  if [[ -n "${have}" ]]; then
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

fstab_changed=0
fstab_agrees podman "${HOME_DIR}"
if [[ -n "${backup_part}" ]]; then
  fstab_agrees backup "${BACKUP_MOUNT}"
else
  echo "${DISK} has no filesystem labelled backup, so BACKUP_DEST stays where it is, on the VM's own disk."
fi

systemd=0
[[ -d /run/systemd/system ]] && systemd=1
# The account's processes, stopped while its home moves: a container's
# overlay or an open database left running would be copied half written, and
# its mounts would keep the directory busy. Started again once it is on the
# data disk, the stack's target with it if it was running.
stopped=0 stack_was=""
stop_account() {
  local uid _
  (( stopped )) && return 0
  uid="${PUID}"
  if (( systemd )) && getent passwd "${uid}" >/dev/null; then
    stack_was="$(pm_ctl is-active "${STACK_PROJECT}.target" 2>/dev/null || true)"
    systemctl stop "user@${uid}.service" 2>/dev/null || true
  fi
  if getent passwd "${uid}" >/dev/null; then
    for _ in $(seq 30); do
      pgrep -u "${uid}" >/dev/null || break
      sleep 1
    done
    ! pgrep -u "${uid}" >/dev/null ||
      die "The account ${uid}'s processes are still running after 30 seconds, so its home was not moved: ps -u ${uid} lists them."
  fi
  stopped=1
}
start_account() {
  local _
  (( stopped && systemd )) || return 0
  stopped=0
  getent passwd "${PUID}" >/dev/null || return 0
  systemctl start "user@${PUID}.service"
  for _ in $(seq 30); do
    [[ -S "/run/user/${PUID}/bus" ]] && break
    sleep 1
  done
  if [[ "${stack_was}" == active ]]; then
    pm_ctl start "${STACK_PROJECT}.target" && echo "Started ${STACK_PROJECT}.target again, from ${HOME_DIR}."
  fi
}

# What a directory held on the VM's own disk, copied onto the partition and
# then removed, so that mounting the partition there hides nothing. cp -a
# keeps owners, modes, links, extended attributes and the device nodes that
# mark an overlay's deletions.
move_onto() {
  local part="$1" at="$2" stage owner mode
  [[ -d "${at}" && -n "$(find "${at}" -mindepth 1 -maxdepth 1 -print -quit)" ]] || return 0
  [[ -z "$(findmnt -rno TARGET | awk -v d="${at}/" 'index($0, d) == 1' | head -n 1)" ]] ||
    die "Something is mounted beneath ${at}, so it was not moved: findmnt -R ${at} lists it."
  owner="$(stat -c %u:%g "${at}")" mode="$(stat -c %a "${at}")"
  echo "Moving what ${at} holds onto ${part}."
  stage="$(mktemp -d /run/selfhost-data-disk.XXXXXX)"
  mount "${part}" "${stage}"
  if ! cp -a "${at}/." "${stage}/"; then
    umount "${stage}"
    rmdir "${stage}"
    die "Copying ${at} onto ${part} failed, so nothing was removed from ${at}."
  fi
  chown "${owner}" "${stage}"
  chmod "${mode}" "${stage}"
  sync -f "${stage}"
  umount "${stage}"
  rmdir "${stage}"
  find "${at}" -mindepth 1 -delete
}

# Copied first and named in fstab last, so that a run cut short in the copy
# leaves nothing that would mount a half-copied partition at the next boot over
# what is whole beneath it: the next run copies again.
trap start_account EXIT
for pair in "${podman_part} ${HOME_DIR}" "${backup_part} ${BACKUP_MOUNT}"; do
  part="${pair%% *}" at="${pair#* }"
  [[ -n "${part}" ]] || continue
  label=podman
  [[ "${at}" == "${HOME_DIR}" ]] || label=backup
  if [[ "$(findmnt -nro SOURCE --mountpoint "${at}" 2>/dev/null)" == "${part}" ]]; then
    fstab_line "${label}" "${at}" "$(probe "${part}" TYPE)"
    echo "${part} is mounted at ${at}."
    continue
  fi
  mountpoint -q "${at}" 2>/dev/null &&
    die "${at} is a mount of $(findmnt -nro SOURCE --mountpoint "${at}") already, not of ${part}: unmount it, then run this again."
  [[ "${at}" == "${HOME_DIR}" ]] && stop_account
  move_onto "${part}" "${at}"
  mkdir -p "${at}"
  fstab_line "${label}" "${at}" "$(probe "${part}" TYPE)"
  (( ! systemd )) || systemctl daemon-reload
  mount "${at}"
  echo "Mounted ${part} at ${at}."
done

dropin_changed=0
if ! cmp -s "${DROPIN}" <(dropin_text); then
  install -d -m 0755 "${DROPIN%/*}"
  dropin_text | install -T -m 0644 /dev/stdin "${DROPIN}"
  echo "user@${PUID}.service now requires ${HOME_DIR}'s mount."
  dropin_changed=1
fi
(( (fstab_changed || dropin_changed) && systemd )) && systemctl daemon-reload

# A disk grown on the host (the gateway's docs/08-proxmox.md §10): podman,
# when it is the last partition, is grown into the room, and its filesystem
# with it, both while mounted. The filesystem is grown on every run, which
# also finishes a run stopped between the two, and does nothing when it fills
# its partition already. A failure is said, and the account started again
# before the step exits 1.
grow_podman() {
  local part room last num fs said
  part="$(readlink -f "${podman_part}")"
  room="$(room_after "${dev}")"
  if (( room >= GIB )); then
    last="$(last_part "${dev}")"
    last="${last% *}"
    if [[ "${last}" != "${part}" ]]; then
      echo "$(gib "${room}") GiB at the end of ${DISK} lie past ${last}, which is not podman, so they are left unused."
    else
      num="$(<"/sys/class/block/${part##*/}/partition")"
      echo "Growing ${part}, labelled podman, by $(gib "${room}") GiB into the end of ${DISK}, which grew."
      said="$(
        {
          { [[ "$(probe "${dev}" PTTYPE)" != gpt ]] ||
            sfdisk --no-reread --no-tell-kernel --relocate gpt-bak-std "${dev}"; } &&
            printf ',+\n' | sfdisk --force --no-reread --no-tell-kernel --wipe-partitions never -N "${num}" "${dev}" &&
            partx -u --nr "${num}" "${dev}"
        } 2>&1
      )" || { echo "Growing ${part} failed, and its filesystem is as it was: ${said}" >&2; return 1; }
    fi
  fi
  fs="$(probe "${part}" TYPE)"
  if [[ "${fs}" == xfs ]]; then
    said="$(xfs_growfs "${HOME_DIR}" 2>&1)" || { echo "xfs_growfs could not grow ${HOME_DIR}: ${said}" >&2; return 1; }
    [[ "${said}" == *"data blocks changed"* ]] || return 0
  else
    said="$(resize2fs "${part}" 2>&1)" || { echo "resize2fs could not grow ${part}: ${said}" >&2; return 1; }
    [[ "${said}" != *"Nothing to do"* ]] || return 0
  fi
  echo "podman's filesystem now fills ${part}, $(gib "$(blockdev --getsize64 "${part}")") GiB."
}
grow_failed=0
if [[ "$(findmnt -nro SOURCE --mountpoint "${HOME_DIR}" 2>/dev/null)" == "$(readlink -f "${podman_part}")" ]]; then
  grow_podman || grow_failed=1
fi
start_account
exit "${grow_failed}"
