#!/usr/bin/env bash
# A host's resources against thresholds: each local filesystem's space and
# inodes, the memory available, each container's tasks against its PID limit
# and, where there is a sensor, the SoC's temperature, with a Raspberry Pi's
# throttling (docs/decisions.md). Up or down said nothing of a
# disk at 97% until Postgres failed on it, and a container held at its PID
# limit stays up while it can start nothing. Each filesystem /etc/fstab
# mounts at boot, mounted: one marked nofail, as the media VM's library is,
# lets the host boot without its disk and says nothing. Every process of root's
# containers under Podman's AppArmor profile alone, where the kernel has
# AppArmor on: under another beside it, a container's processes cannot signal
# one another, which showed only as a database that hung. Then every file dpkg
# installed under /usr, read against the checksum dpkg keeps for it once a
# week, a few packages at each run (2026-12-12).
#
#   tools/host-health.sh <dir>            what <host>-health.timer runs
#   tools/host-health.sh <dir> --check    the same, the timer itself and what
#                                         AppArmor refused root's containers in
#                                         the last hour. Each smoke.sh reads it
#
# The timer runs it every five minutes, and a breach fails the unit, which
# each alert.sh holds once, so a moment's spike pages nobody, then reports
# with the breach named, then reminds hourly. On the Pi each success also
# reaches Uptime Kuma's push monitor, so a timer that stopped shows too.
# Thresholds, in <dir>/.env, each with its default when empty:
#   HEALTH_DISK_PCT=85    a filesystem's space or inodes used, per cent. Then
#                         any mount=per-cent pairs, such as /srv/media=95
#   HEALTH_MEM_PCT=10     memory available, per cent of the total, at least
#   HEALTH_TEMP_C=80      the hottest thermal zone, in degrees Celsius
#   HEALTH_PIDS_PCT=75    a container's tasks, threads included, per cent of
#                         its PID limit, at most
# The breaches go to /run/selfhost-health/<dir>.breaches for the alert, and
# the file goes when all is well. The packages' reads keep their place and
# what they found in /var/lib/selfhost-health/packages, and --check reads it
# without reading any package.
#
# It prints OK, FAIL and note lines, as the smoke tests do.
set -uo pipefail

dir="$(cd "${1:?usage: tools/host-health.sh <dir> [--check]}" && pwd)"
mode="${2:-run}"
[[ "${mode}" == run || "${mode}" == --check ]] ||
  { echo "usage: tools/host-health.sh <dir> [--check]" >&2; exit 2; }
host="$(basename "${dir}")"
# The host's Podman, as its lib.sh says it runs the stacks: root's, or the
# service account's (../tools/podman.sh).
# shellcheck disable=SC2034  # read by the lib.sh sourced next
ROOT="${dir}"
stacks=0
# shellcheck source=/dev/null
[[ -f "${dir}/scripts/lib.sh" ]] && source "${dir}/scripts/lib.sh" && declare -F pm >/dev/null && stacks=1

# The value .env gives a key, the last line's, as each host's load_env reads it.
env_value() { sed -n "s/^$1=//p" "${dir}/.env" 2>/dev/null | tail -n1; }
read -r -a disk_spec <<<"$(env_value HEALTH_DISK_PCT)"
mem_pct="$(env_value HEALTH_MEM_PCT)"
temp_c="$(env_value HEALTH_TEMP_C)"
pids_pct="$(env_value HEALTH_PIDS_PCT)"
disk_pct="${disk_spec[0]:-85}"
mem_pct="${mem_pct:-10}"
temp_c="${temp_c:-80}"
pids_pct="${pids_pct:-75}"
declare -A disk_at=()
for pair in "${disk_spec[@]:1}"; do
  [[ "${pair}" =~ ^(/[^=]*)=([0-9]{1,3})$ ]] ||
    { echo "HEALTH_DISK_PCT: '${pair}' is not a mount and a per cent, as /srv/media=95." >&2; exit 2; }
  disk_at["${BASH_REMATCH[1]}"]="${BASH_REMATCH[2]}"
done
for value in "${disk_pct}" "${mem_pct}" "${temp_c}" "${pids_pct}"; do
  [[ "${value}" =~ ^[0-9]{1,3}$ ]] ||
    { echo "HEALTH_DISK_PCT, HEALTH_MEM_PCT, HEALTH_TEMP_C and HEALTH_PIDS_PCT take whole numbers. One is '${value}'." >&2; exit 2; }
done

breaches=()
ok()   { printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; breaches+=("$1"); }
note() { printf 'note  %s\n' "$1"; }
# Lines as a phrase: "a, b and c", or the first three and how many more.
listed() {
  awk '{ a[NR] = $0 } END { k = NR > 3 ? 3 : NR; s = a[1]; for (i = 2; i <= k; i++) s = s (i == k && NR <= 3 ? " and " : ", ") a[i]; if (NR > 3) s = s " and " NR - 3 " more"; print s }'
}

# Every local filesystem that holds files: the root, a backup partition, a
# library, the Pi's /boot/firmware, which a kernel upgrade writes. Not the
# pseudo and image ones, and not Docker's overlays, each its host's own disk.
fs_types=(-x tmpfs -x devtmpfs -x overlay -x squashfs -x iso9660 -x efivarfs -x nsfs -x ramfs)
declare -A seen=()
while read -r source _ _ _ used mount; do
  [[ -n "${seen[${source}]:-}" ]] && continue
  seen["${source}"]=1
  limit="${disk_at[${mount}]:-${disk_pct}}"
  used="${used%\%}"
  if (( used > limit )); then
    bad "${mount} is ${used}% full, past ${limit}%"
  else
    ok "${mount} is ${used}% full"
  fi
done < <(df -P --local "${fs_types[@]}" 2>/dev/null | tail -n +2)
unset seen
declare -A seen=()
while read -r source _ _ _ used mount; do
  [[ "${used}" == - || -n "${seen[${source}]:-}" ]] && continue
  seen["${source}"]=1
  limit="${disk_at[${mount}]:-${disk_pct}}"
  used="${used%\%}"
  (( used > limit )) && bad "${mount} has used ${used}% of its inodes, past ${limit}%: no file can be made once they are gone"
done < <(df -Pi --local "${fs_types[@]}" 2>/dev/null | tail -n +2)
while read -r mount options; do
  [[ "${mount}" == /* && ",${options}," != *,noauto,* ]] || continue
  mountpoint -q "${mount}" ||
    bad "${mount} is not mounted, though /etc/fstab mounts it at boot: its disk is missing or failed, and what is written there lands on the disk beneath"
  [[ ",${options}," == *,ro,* || ",$(findmnt -nro OPTIONS --mountpoint "${mount}" 2>/dev/null)," != *,ro,* ]] ||
    bad "${mount} is read-only, though /etc/fstab does not mount it so: the kernel met an error on its disk. sudo dmesg shows it"
done < <(findmnt -s -n -l -o TARGET,OPTIONS 2>/dev/null)
# The kernel stops an ext4 file system after an error it cannot put right, and
# df goes on giving its size.
for count in /sys/fs/ext4/*/errors_count; do
  [[ -r "${count}" ]] || continue
  errors="$(<"${count}")"
  (( errors > 0 )) || continue
  source="${count%/errors_count}"
  source="/dev/${source##*/}"
  bad "the file system on ${source}, $(findmnt -nro TARGET --source "${source}" 2>/dev/null | head -n 1), has met ${errors} error(s) since its last full check, and may refuse what is written to it. sudo dmesg shows them: copy off what can still be read, then check it unmounted with e2fsck -f"
done

total="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
avail="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)"
if [[ "${total}" =~ ^[0-9]+$ && "${avail}" =~ ^[0-9]+$ ]] && (( total > 0 )); then
  pct=$(( avail * 100 / total ))
  if (( pct < mem_pct )); then
    bad "$(( avail / 1024 )) MiB of memory available, ${pct}% of $(( total / 1024 )) MiB, under ${mem_pct}%"
  else
    ok "$(( avail / 1024 )) MiB of memory available, ${pct}%"
  fi
else
  bad "/proc/meminfo gives no MemAvailable, so the memory available is unknown"
fi

# Every running container's tasks, threads included, against the PID limit
# its stack gives it (each validate.sh holds one on every service): one held
# there by a fork bomb or a thread leak keeps running, and can start nothing.
if (( stacks )) && command -v podman >/dev/null; then
  if mapfile -t ids < <(pm ps -q 2>/dev/null) && pm info >/dev/null 2>&1; then
    declare -A pid_limit=()
    if (( ${#ids[@]} )); then
      while IFS=$'\t' read -r cname climit; do
        pid_limit["${cname#/}"]="${climit}"
      done < <(pm inspect --format '{{.Name}}{{"\t"}}{{.HostConfig.PidsLimit}}' "${ids[@]}" 2>/dev/null)
    fi
    seen_pids=0
    near=0
    while IFS=$'\t' read -r cname cpids; do
      climit="${pid_limit[${cname}]:-}"
      [[ "${cpids}" =~ ^[0-9]+$ && "${climit}" =~ ^[0-9]+$ ]] && (( climit > 0 )) || continue
      seen_pids=$(( seen_pids + 1 ))
      if (( cpids * 100 > climit * pids_pct )); then
        bad "${cname} runs ${cpids} tasks, past ${pids_pct}% of its PID limit of ${climit}: a fork bomb, a thread leak, or a limit too low for it"
        near=1
      fi
    done < <( (( ${#ids[@]} )) && pm stats --no-stream --format '{{.Name}}\t{{.PIDs}}' 2>/dev/null)
    (( near )) || ok "${seen_pids} containers' tasks within ${pids_pct}% of their PID limits"

    # Every process of each container under the AppArmor profile Podman gave
    # it and that alone, where the kernel has AppArmor on and the stacks are
    # root's. Under two at once a container's processes cannot signal one
    # another, so a database hangs and is killed at its stop.
    if [[ "${STACK_ROOTLESS:-0}" != 1 && -r "${STACK_APPARMOR}" ]]; then
      if ! mislabelled="$(stack_apparmor_wrong)"; then
        note "Podman did not list its containers, so none's AppArmor label was read"
      elif [[ -n "${mislabelled}" ]]; then
        n="$(wc -l <<<"${mislabelled}")"
        what="${n} containers run"
        (( n == 1 )) && what="1 container runs"
        remedy="make setup puts this right"
        command -v apparmor_parser >/dev/null ||
          remedy="Podman gives a container no profile without apparmor_parser, which is missing: sudo apt-get install apparmor, then make setup"
        key="$(stack_apparmor_key)"
        [[ -z "${key}" ]] || remedy="${key} sets apparmor_profile so that Podman gives none its profile: take that key out, then make setup"
        byhand="$(cut -f 1 <<<"${mislabelled}" | grep -vxF -f <(stack_services) | listed)"
        [[ -z "${byhand}" ]] || remedy+=". No unit of the stack runs ${byhand}, so sudo podman restart it after that"
        bad "${what} under another AppArmor label than Podman's profile alone: $(sed -E 's/^([^\t]*)\t(.*)$/\1 (\2)/; s/ \([a-z]+\)\)$/)/' <<<"${mislabelled}" | listed). ${remedy}"
      elif (( ${#ids[@]} )); then
        ok "${#ids[@]} containers' processes each under Podman's AppArmor profile alone"
      fi
      # What it refused their processes in the last hour, by program, and when
      # it last did, as a fault put right since shows too. Podman's profile
      # refuses files and mounts without a line in the kernel's log, so a line
      # is a signal, a trace or the like, and names a fault that otherwise
      # shows as a hang.
      if [[ "${mode}" == --check ]]; then
        refused="$(journalctl -k -q -o short-unix --since -1h 2>/dev/null |
          sed -nE 's/^([0-9]+)\..*apparmor="DENIED" operation="([^"]+)".* profile="containers-default-.* comm="?([^" ]+).*/\1 \3 (\2)/p')"
        if [[ -n "${refused}" ]]; then
          n="$(wc -l <<<"${refused}")"
          when="once in the last hour, at"
          (( n == 1 )) || when="${n} times in the last hour, the latest at"
          note "AppArmor refused containers' processes ${when} $(date -d "@$(tail -n 1 <<<"${refused}" | cut -d ' ' -f 1)" +%H:%M): $(cut -d ' ' -f 2- <<<"${refused}" | sort | uniq -c | sort -rn | sed -E 's/^ *[0-9]+ //' | listed). sudo journalctl -k -g DENIED shows each"
        fi
      fi
    fi
  else
    note "Podman did not answer, so no container's tasks were read against its PID limit, nor its AppArmor label"
  fi
fi

hottest=""
for zone in /sys/class/thermal/thermal_zone*/temp; do
  [[ -r "${zone}" ]] || continue
  t="$(cat "${zone}" 2>/dev/null)"
  [[ "${t}" =~ ^-?[0-9]+$ ]] || continue
  if [[ -z "${hottest}" ]] || (( t > hottest )); then
    hottest="${t}"
  fi
done
if [[ -n "${hottest}" ]]; then
  if (( hottest / 1000 >= temp_c )); then
    bad "the hottest sensor reads $(( hottest / 1000 ))°C, at or past ${temp_c}°C"
  else
    ok "the hottest sensor reads $(( hottest / 1000 ))°C"
  fi
fi
# A Raspberry Pi's own account of its supply and its heat: the low bits are
# now, the high ones since boot (the firmware's get_throttled).
if command -v vcgencmd >/dev/null; then
  throttled="$(vcgencmd get_throttled 2>/dev/null | sed -n 's/^throttled=//p')"
  if [[ "${throttled}" =~ ^0x[0-9a-fA-F]+$ ]]; then
    now=""
    (( throttled & 0x1 )) && now+="under-voltage, "
    (( throttled & 0x2 )) && now+="the CPU's frequency capped, "
    (( throttled & 0x4 )) && now+="throttled, "
    (( throttled & 0x8 )) && now+="at the soft temperature limit, "
    if [[ -n "${now}" ]]; then
      bad "the firmware reports ${now%, } now (get_throttled ${throttled}): the supply or the cooling is failing"
    elif (( throttled & 0xF0000 )); then
      note "the firmware reports under-voltage or throttling since boot, not now (get_throttled ${throttled})"
    fi
  fi
fi

# Every file dpkg installed under /usr against the checksum dpkg keeps for it,
# a package at a time for about SWEEP_BUDGET seconds of each run, until a
# sweep has read them all. The next sweep starts a week after the last began.
# A package found changed is read again at every run, so the breach stands
# until its files are put back. /usr alone, the programs and libraries Debian
# keeps read-only: dpkg passes over the configuration files it knows, and a
# host's other files under /etc, /var and /boot are its own to change. A
# missing file is passed over too, as dpkg's path-exclude leaves files out by
# design.
PKGS=/var/lib/selfhost-health/packages
SWEEP_EVERY=$(( 7 * 86400 ))
SWEEP_BUDGET="${SWEEP_BUDGET:-20}"

# Files a package's own maintainer script writes into as it installs, so that
# dpkg's checksum, taken of the file as shipped, never matches. Each is passed
# over while undoing that write gives dpkg's checksum back, so any other change
# to it still shows. rpi-usb-gadget 1.0's postinst puts the board's serial
# number from /proc/cpuinfo in place of g_ether.conf's <serial>, and 1.1 ships
# no such file.
declare -A STAMPED=(
  ["rpi-usb-gadget /usr/lib/modprobe.d/g_ether.conf"]='s/iSerialNumber=[0-9A-Fa-f]*/iSerialNumber=<serial>/g'
)
stamped() {
  local undo="${STAMPED["$1 $2"]:-}" want
  [[ -n "${undo}" ]] || return 1
  want="$(dpkg-query --control-show "$1" md5sums 2>/dev/null | awk -v f="${2#/}" '$2 == f { print $1 }')"
  [[ -n "${want}" && "$(sed -E "${undo}" "$2" 2>/dev/null | md5sum)" == "${want}  -" ]]
}

# A package's files under /usr whose checksum is not dpkg's, from dpkg
# --verify's fixed columns: the third flag is the checksum's, the eleventh
# character marks a configuration file, and the path starts at the thirteenth.
changed_files() {
  local f
  nice -n 19 dpkg --verify "$1" </dev/null 2>/dev/null |
    awk 'substr($0, 3, 1) == "5" && substr($0, 11, 1) != "c" && substr($0, 13) ~ /^\/usr\// { print substr($0, 13) }' |
    while IFS= read -r f; do
      stamped "$1" "${f}" || printf '%s\n' "${f}"
    done
}
read_package() {
  local changed
  changed="$(changed_files "$1")"
  if [[ -n "${changed}" ]]; then
    printf '%s\n' "${changed}" >"${PKGS}/changed/$1"
  else
    rm -f "${PKGS}/changed/$1"
  fi
}

if command -v dpkg >/dev/null; then
  if [[ "${mode}" == run ]] && install -d -m 0700 "${PKGS}/changed" 2>/dev/null; then
    mapfile -t installed < <(dpkg-query -W -f '${db:Status-Abbrev} ${binary:Package}\n' 2>/dev/null | awk '$1 == "ii" { print $2 }' | LC_ALL=C sort)
    declare -A is_installed=()
    for p in "${installed[@]}"; do
      is_installed["${p}"]=1
    done
    for f in "${PKGS}"/changed/*; do
      [[ -e "${f}" ]] || continue
      if [[ -n "${is_installed[${f##*/}]:-}" ]]; then
        read_package "${f##*/}"
      else
        rm -f "${f}"
      fi
    done
    started="$(cat "${PKGS}/started" 2>/dev/null)"
    [[ "${started}" =~ ^[0-9]+$ ]] || started=0
    now="$(date +%s)"
    if [[ ! -e "${PKGS}/next" ]] && (( now - started >= SWEEP_EVERY && ${#installed[@]} )); then
      echo "${now}" >"${PKGS}/started"
      echo "${installed[0]}" >"${PKGS}/next"
    fi
    if [[ -e "${PKGS}/next" ]]; then
      from="$(cat "${PKGS}/next")"
      began=${SECONDS}
      left=""
      while read -r p; do
        if (( SECONDS - began >= SWEEP_BUDGET )); then
          left="${p}"
          break
        fi
        read_package "${p}"
      done < <(printf '%s\n' "${installed[@]}" | LC_ALL=C awk -v from="${from}" '$0 >= from')
      if [[ -n "${left}" ]]; then
        echo "${left}" >"${PKGS}/next"
      else
        rm -f "${PKGS}/next"
        date +%s >"${PKGS}/finished"
      fi
    fi
  fi

  changed=()
  for f in "${PKGS}"/changed/*; do
    [[ -e "${f}" ]] && changed+=("${f##*/}")
  done
  finished="$(cat "${PKGS}/finished" 2>/dev/null)"
  if (( ${#changed[@]} )); then
    files="$(for p in "${changed[@]}"; do sed "s|\$| (${p})|" "${PKGS}/changed/${p}"; done)"
    n="$(wc -l <<<"${files}")"
    what="${n} files under /usr differ"
    (( n == 1 )) && what="1 file under /usr differs"
    bad "${what} from what dpkg installed: $(listed <<<"${files}"). Something changed them since, a program, a person or the disk: find out which, then sudo apt-get install --reinstall ${changed[*]} puts them back"
  elif [[ "${finished}" =~ ^[0-9]+$ ]]; then
    ok "every file dpkg installed under /usr matched its checksum at the last weekly read, finished $(date -d "@${finished}" '+%Y-%m-%d %H:%M')"
  else
    note "the first read of every file dpkg installed under /usr is under way, and none has differed yet"
  fi
fi

if [[ "${mode}" == --check ]]; then
  if [[ "$(systemctl is-active "${host}-health.timer" 2>/dev/null)" == active &&
        "$(systemctl is-enabled "${host}-health.timer" 2>/dev/null)" == enabled ]]; then
    ok "${host}-health.timer checks these every five minutes"
  else
    bad "${host}-health.timer is not running, so a disk filling or memory running out is seen only by this test: setup's schedule step installs it"
  fi
  exit 0
fi

state=/run/selfhost-health
install -d -m 0755 "${state}" 2>/dev/null || true
if (( ${#breaches[@]} )); then
  printf '%s\n' "${breaches[@]}" >"${state}/${host}.breaches" 2>/dev/null || true
  exit 1
fi
rm -f "${state}/${host}.breaches"
