#!/usr/bin/env bash
# Prepares the Pi Zero 2 W to run the standby resolver: Podman's settings, the
# kernel settings the floating address depends on, the memory controller
# compose.yaml's limits need, radios off, a resolver and clock that never
# depend on the gateway, and the network and volumes compose.yaml expects to
# find.
#
# Safe to re-run, including while the standby holds DNS_VIP: nothing here
# restarts a container. The boot-partition edits take effect at the next
# boot, and this says so when it makes one.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

for var in STANDBY_LAN_IP LAN_IF; do
  [[ -n "${!var:-}" ]] || { echo "${var} is unset in .env." >&2; exit 1; }
done

reboot_needed=()

# --- Podman, and where it came from -------------------------------------------
# Debian's, from the host's own archive at the floors ../tools/host-packages.txt
# gives, which setup's packages step installs. A podman no package owns, a
# static build or a hand install, is refused.
if ! command -v podman >/dev/null; then
  echo "Podman is not installed. setup.sh's first step installs it from the host's archive:" >&2
  echo "  ./scripts/setup.sh --only packages" >&2
  exit 1
fi
podman_pkg="$(dpkg-query -S "$(readlink -f "$(command -v podman)")" 2>/dev/null || true)"
if [[ "${podman_pkg%%:*}" != podman ]]; then
  echo "$(command -v podman) belongs to no installed package: a static binary or a hand install." >&2
  echo "Remove it, and let ./scripts/setup.sh --only packages install Debian's." >&2
  exit 1
fi
echo "Podman: $(dpkg-query -W -f='${Version}' podman), from the host's archive."

# Podman's settings for root, where every podman it runs reads them: netavark
# writes its rules as nftables, beside table inet standby, and the containers
# log to the journal, which is capped below (../tools/podman.sh).
stack_host_prepare

# ip_forward is set here rather than left to netavark, which turns it on as
# it brings a network up. The outcome should not depend on which ran first
# after a boot.
#
# ip_nonlocal_bind is load-bearing: AdGuard publishes on DNS_VIP, which the
# gateway holds whenever this host is not MASTER, and rootful Podman binds every
# published address, so that nothing else can take it. Without it that bind
# fails, and the container, STANDBY_LAN_IP:53 with it, does not start. The cost
# is that a mistyped address in a publish no longer fails loudly. make smoke
# checks that STANDBY_LAN_IP is really on LAN_IF.
#
# The socket-buffer ceilings are the gateway's, so the same Unbound is granted
# the same buffers on both hosts. IPv6 is off: nothing here is offered on it,
# and an address nobody wrote a rule for is one more way in.
cat >/etc/sysctl.d/99-standby.conf <<'SYSCTL'
net.ipv4.ip_forward=1
net.ipv4.ip_nonlocal_bind=1
net.core.rmem_max=2500000
net.core.wmem_max=4194304
net.ipv6.conf.all.disable_ipv6=1
net.ipv6.conf.default.disable_ipv6=1
SYSCTL
sysctl --system >/dev/null

# --- boot partition: memory controller, radios --------------------------------
# Raspberry Pi OS boots with the memory cgroup controller disabled, and without
# it Podman discards mem_limit with no more than a warning: AdGuard's filter
# rebuild would then be bounded by nothing but the kernel's choice of what to
# kill.
CMDLINE=/boot/firmware/cmdline.txt
if [[ -f "${CMDLINE}" && "$(grep -c . "${CMDLINE}")" -gt 1 ]]; then
  echo "WARNING: ${CMDLINE} has more than one line, which the firmware does not read," >&2
  echo "         so it is left as it is. Join it into one line and re-run." >&2
elif [[ -f "${CMDLINE}" ]]; then
  read -r -a words <"${CMDLINE}" || true
  kept=()
  for w in "${words[@]}"; do
    [[ "${w}" == cgroup_disable=memory ]] || kept+=("${w}")
  done
  for opt in cgroup_enable=memory cgroup_memory=1; do
    [[ " ${kept[*]} " == *" ${opt} "* ]] || kept+=("${opt}")
  done
  if [[ "${kept[*]}" != "${words[*]}" ]]; then
    # One line, as the firmware requires. The original stays beside it.
    cp "${CMDLINE}" "${CMDLINE}.$(date +%Y%m%d%H%M%S).bak"
    printf '%s\n' "${kept[*]}" >"${CMDLINE}.new"
    mv -f "${CMDLINE}.new" "${CMDLINE}"
    reboot_needed+=("the memory cgroup controller (${CMDLINE})")
  fi
  if grep -qw memory /sys/fs/cgroup/cgroup.controllers 2>/dev/null; then
    echo "Memory cgroup controller: active."
  elif ! grep -qw cgroup_enable=memory /proc/cmdline; then
    echo "Memory cgroup controller: off until the next boot, and mem_limit with it."
  else
    echo "WARNING: the kernel booted with cgroup_enable=memory, yet the memory controller" >&2
    echo "         is off, so compose.yaml's memory limits do nothing. Check /proc/cmdline." >&2
  fi
else
  echo "WARNING: no ${CMDLINE}. Add 'cgroup_enable=memory cgroup_memory=1' to the kernel" >&2
  echo "         command line by hand, or compose.yaml's memory limits do nothing." >&2
fi

# The Zero's Wi-Fi joins whatever network the imager configured, and a second
# address in LAN_SUBNET would answer ARP for DNS_VIP on the wrong interface,
# where standby.nft grants nothing. Bluetooth has no job here either.
CONFIG=/boot/firmware/config.txt
if [[ -f "${CONFIG}" ]]; then
  add=()
  for overlay in dtoverlay=disable-wifi dtoverlay=disable-bt; do
    grep -qx "${overlay}" "${CONFIG}" || add+=("${overlay}")
  done
  if [[ ${#add[@]} -gt 0 ]]; then
    cp "${CONFIG}" "${CONFIG}.$(date +%Y%m%d%H%M%S).bak"
    # Under an explicit [all]: appended after a model filter such as [cm5] the
    # overlays would apply to that model only.
    printf '\n[all]\n' >>"${CONFIG}"
    printf '%s\n' "${add[@]}" >>"${CONFIG}"
    reboot_needed+=("radios off (${CONFIG})")
  fi
else
  echo "WARNING: no ${CONFIG}. Disable Wi-Fi and Bluetooth by hand" >&2
  echo "         (dtoverlay=disable-wifi, dtoverlay=disable-bt)." >&2
fi

# rpi-swap's zram is what the rest of the host leans on while AdGuard, held to
# its limit, rebuilds. The memory budget assumed it.
if grep -qx /dev/zram0 < <(swapon --show=NAME --noheadings 2>/dev/null); then
  echo "zram swap: /dev/zram0 active."
else
  echo "WARNING: /dev/zram0 is not an active swap device. Raspberry Pi OS trixie" >&2
  echo "         provides it through rpi-swap (/etc/rpi/swap.conf). Without it a" >&2
  echo "         filter rebuild leaves the rest of the host less headroom." >&2
fi

# --- resolver and clock ------------------------------------------------------
# Raspberry Pi OS Lite does not ship systemd-resolved. If it is here, its stub
# listener would hold 127.0.0.53:53.
if [[ -n "$(systemctl list-unit-files --no-legend systemd-resolved.service 2>/dev/null)" ]]; then
  mkdir -p /etc/systemd/resolved.conf.d
  cat >/etc/systemd/resolved.conf.d/99-standby.conf <<'RESOLVED'
[Resolve]
DNSStubListener=no
RESOLVED
  systemctl restart systemd-resolved || true
fi

# NetworkManager, Raspberry Pi OS's default, rewrites /etc/resolv.conf on every
# lease or link event unless told the file is not its own.
if [[ -d /etc/NetworkManager ]]; then
  mkdir -p /etc/NetworkManager/conf.d
  printf '[main]\ndns=none\n' >/etc/NetworkManager/conf.d/90-standby-dns.conf
  systemctl reload NetworkManager 2>/dev/null || true
fi

# This host resolves through its own AdGuard, then a public resolver, never
# the gateway: the standby must not depend on the thing it stands in for. The
# public line is load-bearing, not optional: before the stack exists this host
# cannot pull the images that would answer it, and after a long power cut a
# stale clock fails DNSSEC in Unbound, so only this line lets anything resolve
# until NTP (by address, below) catches up. 'timeout:1' keeps it out of normal
# operation, where it would resolve internal names to public addresses.
rm -f /etc/resolv.conf
cat >/etc/resolv.conf <<RESOLV
nameserver ${STANDBY_LAN_IP}
nameserver 1.1.1.1
options edns0 trust-ad timeout:1 attempts:1
RESOLV

# NTP by address, so the clock recovers without DNS: Unbound validates DNSSEC,
# and after a long power-off its signatures fail against the stale clock until
# NTP has run, and the clock is one of keepalived's probes. The gateway's
# addresses: time.cloudflare.com and time.google.com, resolved 2026-09-26.
mkdir -p /etc/systemd/timesyncd.conf.d
cat >/etc/systemd/timesyncd.conf.d/60-standby.conf <<'NTP'
[Time]
FallbackNTP=162.159.200.1 162.159.200.123 216.239.35.0 216.239.35.4
NTP
systemctl restart systemd-timesyncd 2>/dev/null || true

# An SD card and 512 MB: the journal is capped so it never competes with
# AdGuard's work volume for the card, or grows without limit. The cap counts on
# the card alone, where the baseline at the end of this script keeps the
# journal, as Raspberry Pi OS would keep it in memory.
mkdir -p /etc/systemd/journald.conf.d
cat >/etc/systemd/journald.conf.d/60-standby.conf <<'JOURNAL'
[Journal]
SystemMaxUse=32M
JOURNAL
systemctl restart systemd-journald 2>/dev/null || true

# --- nothing else may hold :53 ------------------------------------------------
# conmon holds the published addresses for Podman, so it is expected here.
# Anything else on port 53, a resolver stub, dnsmasq, avahi, makes AdGuard's
# bind fail with EADDRINUSE, and the container with it.
others="$(ss -H -lnptu 'sport = :53' 2>/dev/null | grep -v '"conmon"' || true)"
if [[ -n "${others}" ]]; then
  echo "Something other than Podman is listening on port 53:" >&2
  printf '%s\n' "${others}" | sed 's/^/  /' >&2
  names="$(grep -o 'users:(("[^"]*"' <<<"${others}" | sed 's/users:(("//; s/"$//' | sort -u | paste -sd, - || true)"
  echo "Stop and disable ${names:-it} (sudo systemctl disable --now <unit>), then re-run." >&2
  exit 1
fi
echo "Port 53: nothing but Podman listening."

# --- network and volumes ------------------------------------------------------
# name | subnet | bridge interface name
#
# The bridge name is pinned rather than left to Podman's podman<n>, which
# changes with the order networks are made in: standby.nft accepts container
# traffic by interface NAME. The subnet is the gateway's gw_dns subnet, because
# Unbound's fixed 172.28.1.53 is the upstream the gateway's sync mirrors here.
# No name service on it: AdGuard reaches Unbound by that address, and an
# aardvark-dns of the network's own would hold its port 53 on this host.
NETWORKS=(
  "sb_dns|172.28.1.0/24|sb-dns"
)

VOLUMES=(
  sb_adguard_work
  sb_adguard_conf
)

# A bridge name, a subnet and a name service are fixed at creation, and
# Podman changes none of them. A network made otherwise would leave every
# container on it cut off by standby.nft, or Unbound without its address, so
# one that exists is held to them rather than left as a stack that looks
# ready (../tools/podman.sh).
# Each network's default route ranked by name, so a container on two that
# are not internal leaves by the first, as it did under Docker
# (../tools/podman.sh, stack_route_metric).
names=()
for entry in "${NETWORKS[@]}"; do names+=("${entry%%|*}"); done
for entry in "${NETWORKS[@]}"; do
  IFS='|' read -r name subnet bridge <<<"$entry"
  stack_network "${name}" "${subnet}" "" false "${bridge}" false \
    "$(stack_route_metric "${name}" "${names[@]}")"
done

# AdGuard's two are root's from the start. It runs as root with no capability
# but binding 53, and its image's directories are nobody's, so a volume
# Podman gave their owner would stop it at its first start
# (../tools/podman.sh, stack_volume).
for vol in "${VOLUMES[@]}"; do
  case "${vol}" in
    sb_adguard_work|sb_adguard_conf) stack_volume "${vol}" 0:0 ;;
    *) stack_volume "${vol}" ;;
  esac
done

# AdGuard checks its work directory at every start and warns unless it is 0700
# (v1.0.3 internal/permcheck), but never tightens it on a fresh install, so
# this does. compose.yaml mounts the volume with nocopy so that it survives
# the first start. The gateway's host-prep.sh does the same for
# gw_adguard_work.
chmod 0700 "$(volume_path sb_adguard_work)"

# --- the operating system ----------------------------------------------------
# Security updates applied unattended, sudo-rs as sudo, and SSH installed if
# it is not, hardened, and by key alone once an account that can sudo holds
# one: the estate's tools/host-baseline.sh, which every host runs. A checkout
# without tools/ beside this directory says so.
baseline="$(cd "${ROOT}/.." && pwd)/tools/host-baseline.sh"
if [[ -x "${baseline}" ]]; then
  "${baseline}" "${ROOT}"
else
  echo "note: tools/ is not checked out beside this directory, so the host's baseline is not"
  echo "      applied: git -C ${ROOT}/.. sparse-checkout add tools, then this step again."
fi

echo "Host preparation complete."

# Exit 10 is setup.sh's 'stop here, the operator acts next'. Carrying on would
# start AdGuard with its memory limit unenforced and a Wi-Fi address that may
# still sit in LAN_SUBNET, and install keepalived on top of both.
if [[ ${#reboot_needed[@]} -gt 0 ]]; then
  echo
  echo "REBOOT REQUIRED for:"
  printf '  - %s\n' "${reboot_needed[@]}"
  echo "Reboot, then resume with: ./scripts/setup.sh --from firewall"
  exit 10
fi
