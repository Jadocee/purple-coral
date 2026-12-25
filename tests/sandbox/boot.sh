#!/usr/bin/env bash
# A sandbox box's own set-up at each boot, run by estate-sandbox.service from
# /etc/estate-sandbox/box.env, which tests/sandbox.sh writes when it makes
# the box:
#
#   - an isolated box's LAN: the interface LAN_IF names in the host's .env,
#     eth0 or ens18, one end of a veth pair, given the host's address and a
#     default route through the router's, as the host's own LAN has. A box on
#     the sandbox's LAN has all three from Podman already. The pair's other
#     end is in the namespace lan, a stand-in for the LAN. Its first address,
#     the one it sends from, is the admin's computer's, BOX_ADMIN, so a login
#     comes from another host through the firewall, as the host's policy
#     admits it. Its second is the router's, so the gateway's firewall step
#     finds the router answering. Past the router, every address is
#     unreachable and said so at once, so a connection beyond fails rather
#     than waiting out its timeouts. Each nameserver the box was given that
#     lies beyond the router is unreachable too, so a lookup fails at once
#     rather than after the resolver's: 25 seconds a name, which held the
#     gateway's packages step for six minutes. A dummy interface stands in
#     where the kernel has no veth driver, with nothing behind it.
#   - SSH host keys of the box's own, made once. The image carries none.
#   - this machine's image store as one root's Podman here reads images from,
#     where tests/sandbox.sh mounted it: images pulled there are used here as
#     they are, by tag and digest, and never copied. Debian's Podman reads no
#     storage.conf.d, so the box's storage.conf says so, marked as the
#     sandbox's, and only a marked one is removed.
#   - the PID limits each service sets, switched off where the box's cgroups
#     lack the pids controller and say so, since Podman cannot apply them
#     there. A cgroup2 machine gives the controller, and nothing is changed.
#   - the memory limits each unit sets, the standby's AdGuard's, lifted by a
#     later --memory=0 where the box's cgroups lack the memory controller,
#     since crun refuses to start a container it cannot limit there.
#   - every container's open-files and process limits, the box's own where
#     its root cannot raise them, as where this machine's root lacks
#     CAP_SYS_RESOURCE. Buildah gives each step of a build 1048576 of both
#     otherwise, and crun refuses the step. A run of a service already takes
#     no more than the box's own.
#   - /dev/net/tun open to every account, as udev leaves it on a host, since a
#     rootless account's network, pasta, opens it. The box's /dev is its own,
#     so the machine's device keeps its mode.
#   - modprobe answering for a module the kernel already has, loaded or built
#     in, where the box holds no module tree for this machine's kernel, so the
#     apps and personal VMs' host steps load br_netfilter as on a host. A
#     marked stand-in ahead of modprobe in PATH, removed where the tree is
#     there.
set -uo pipefail

# shellcheck source=/dev/null
source /etc/estate-sandbox/box.env

nic="${BOX_NIC:-eth0}"
if [[ "${BOX_NETWORK}" == isolated ]] && ! ip link show dev "${nic}" >/dev/null 2>&1; then
  peer="${nic:0:10}-peer"
  if ip link add "${nic}" type veth peer name "${peer}" 2>/dev/null; then
    if ip netns add lan && ip link set "${peer}" netns lan; then
      [[ -z "${BOX_ADMIN:-}" ]] || ip -n lan address add "${BOX_ADMIN}/${BOX_ADDRESS#*/}" dev "${peer}"
      ip -n lan address add "${BOX_ROUTER}/${BOX_ADDRESS#*/}" dev "${peer}"
      ip netns exec lan sysctl -qw net.ipv4.ip_forward=1 net.ipv4.icmp_ratelimit=0
      ip -n lan route add unreachable default
      ip -n lan link set lo up
      ip -n lan link set "${peer}" up
    else
      ip link set "${peer}" up
    fi
  else
    ip link add "${nic}" type dummy
  fi
  ip address add "${BOX_ADDRESS}" dev "${nic}"
  ip link set "${nic}" up
  ip route replace default via "${BOX_ROUTER}" dev "${nic}" onlink
  awk '$1 == "nameserver" && $2 !~ /:/ { print $2 }' /etc/resolv.conf | while read -r ns; do
    grep -q " via " < <(ip route get "${ns}" 2>/dev/null) && ip route replace unreachable "${ns}/32"
  done
fi

if command -v ssh-keygen >/dev/null && ! compgen -G '/etc/ssh/ssh_host_*_key' >/dev/null; then
  ssh-keygen -A >/dev/null
fi

shared=/etc/containers/storage.conf
mark="# tests/sandbox/boot.sh: this machine's image store, read-only"
if mountpoint -q /var/lib/estate-sandbox/images; then
  printf '%s\n[storage]\ndriver = "overlay"\nrunroot = "/run/containers/storage"\ngraphroot = "/var/lib/containers/storage"\n[storage.options]\nadditionalimagestores = ["/var/lib/estate-sandbox/images"]\n' \
    "${mark}" >"${shared}"
elif [[ "$(head -n 1 "${shared}" 2>/dev/null)" == "${mark}" ]]; then
  rm -f "${shared}"
fi

pids=(/etc/containers/containers.conf.d/90-estate-sandbox.conf
  /etc/containers/systemd/container.d/90-estate-sandbox.conf
  /etc/containers/systemd/users/container.d/90-estate-sandbox.conf)
if grep -qw pids /sys/fs/cgroup/cgroup.controllers; then
  rm -f "${pids[@]}"
else
  mkdir -p "${pids[0]%/*}" "${pids[1]%/*}" "${pids[2]%/*}"
  printf '[containers]\npids_limit = 0\n' >"${pids[0]}"
  printf '[Container]\nPidsLimit=0\n' | tee "${pids[1]}" >"${pids[2]}"
  echo "This machine's cgroups give the box no pids controller: every service's PID limit is off here."
fi

memory=(/etc/containers/systemd/container.d/91-estate-sandbox-memory.conf
  /etc/containers/systemd/users/container.d/91-estate-sandbox-memory.conf)
if grep -qw memory /sys/fs/cgroup/cgroup.controllers; then
  rm -f "${memory[@]}"
else
  mkdir -p "${memory[0]%/*}" "${memory[1]%/*}"
  printf '[Container]\nPodmanArgs=--memory=0 --memory-swap=0\n' | tee "${memory[0]}" >"${memory[1]}"
  echo "This machine's cgroups give the box no memory controller: every unit's memory limit is off here."
fi

limits=/etc/containers/containers.conf.d/92-estate-sandbox-limits.conf
if (ulimit -Hn 1048576 && ulimit -Hu 1048576) 2>/dev/null; then
  rm -f "${limits}"
else
  mkdir -p "${limits%/*}"
  printf '[containers]\ndefault_ulimits = ["nofile=%s:%s", "nproc=%s:%s"]\n' \
    "$(ulimit -Hn)" "$(ulimit -Hn)" "$(ulimit -Hu)" "$(ulimit -Hu)" >"${limits}"
  echo "The box's root cannot raise its open-files or process limits: every container's are the box's own here."
fi

[[ -c /dev/net/tun ]] && chmod 0666 /dev/net/tun

shim=/usr/local/sbin/modprobe
mark="# tests/sandbox/boot.sh: the box holds no module tree for this kernel"
if [[ ! -d "/lib/modules/$(uname -r)" ]]; then
  { printf '#!/bin/sh\n%s\n' "${mark}"; cat <<'EOF'; } >"${shim}"
# A module the kernel already has, loaded or built in, is reported loaded, as
# modprobe reports it given the tree. Anything else is modprobe's own.
if [ "$#" -eq 1 ]; then
  case "$1" in
    br_netfilter) [ -e /proc/sys/net/bridge/bridge-nf-call-iptables ] && exit 0 ;;
    -*) ;;
    *) [ -d "/sys/module/$(printf '%s' "$1" | tr - _)" ] && exit 0 ;;
  esac
fi
exec /usr/sbin/modprobe "$@"
EOF
  chmod 0755 "${shim}"
elif [[ "$(sed -n 2p "${shim}" 2>/dev/null)" == "${mark}" ]]; then
  rm -f "${shim}"
fi
