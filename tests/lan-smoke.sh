#!/usr/bin/env bash
# The Pi's smoke checks of the LAN itself, against real servers and
# devices: what the LAN's DHCP hands a device, which tools/dhcp-offers.py
# reads, and who holds each VM's address, which arping reads. In a
# privileged Debian 13 container, network namespaces stand in for the Pi,
# the LAN's switch, two DHCP servers, each dnsmasq, two VMs and a device,
# and the Pi's input chain drops at its policy, as gateway.nft's does.
# Nothing is made in the container's own network namespace, which is the
# machine's. The tool runs alone, then the smoke's two checks, cut from
# gateway/scripts/smoke.sh. Each case states what it expects, and the run
# exits 1 if any does not hold. Run it when either changes.
#
#   tests/lan-smoke.sh    needs Podman, or Docker, that can run a privileged
#                         container, and Debian's archive over HTTP
set -uo pipefail

IMAGE="docker.io/library/debian:trixie@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c"

if [[ "${1:-}" != --inside ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  engine="$(command -v podman || command -v docker)" ||
    { echo "Neither Podman nor Docker is installed here." >&2; exit 2; }
  [[ -z "${1:-}" ]] || { echo "usage: tests/lan-smoke.sh" >&2; exit 2; }
  "${engine}" run --rm --privileged --network host -e HTTP_PROXY -e HTTPS_PROXY -e NO_PROXY \
    -e http_proxy -e https_proxy -e no_proxy -v "${ROOT}:/tree:ro" "${IMAGE}" \
    bash /tree/tests/lan-smoke.sh --inside
  exit $?
fi

# --- inside the container, as root -------------------------------------------
passed=0
failed=0
section() { printf '\n== %s\n' "$1"; }
expect() {
  local what="$1"
  shift
  if "$@"; then
    passed=$((passed + 1)); printf 'PASS  %s\n' "${what}"
  else
    failed=$((failed + 1)); printf 'FAIL  %s\n' "${what}"
    [[ -z "${out:-}" ]] || sed 's/^/      | /' <<<"${out}"
  fi
}

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null 2>&1 || { echo "apt-get update failed: is Debian's archive reachable?"; exit 2; }
apt-get install -y -qq --no-install-recommends python3 iproute2 nftables dnsmasq-base iputils-arping >/dev/null 2>&1 ||
  { echo "apt-get could not install the tools the test uses"; exit 2; }
echo "dnsmasq $(dpkg-query -W -f '${Version}' dnsmasq-base), iputils-arping $(dpkg-query -W -f '${Version}' iputils-arping), python3 $(dpkg-query -W -f '${Version}' python3)"

# The LAN: a bridge in its own namespace, and the Pi, two servers, two VMs
# and a device, each in its own, on a port of it. The VMs' MACs are in
# Proxmox's block, and the device holds one VM's address and shares
# another's.
ip netns add lan
ip -n lan link add br0 type bridge
ip -n lan link set br0 up
for ns in pi srv1 srv2 vm1 vm2 dev1; do
  ip netns add "${ns}"
  ip -n "${ns}" link add eth0 type veth peer name "${ns}" netns lan
  ip -n lan link set "${ns}" master br0 up
  ip -n "${ns}" link set lo up
  ip -n "${ns}" link set eth0 up
done
ip -n pi addr add 192.0.2.2/24 dev eth0
ip -n srv1 addr add 192.0.2.1/24 dev eth0
ip -n srv2 addr add 192.0.2.5/24 dev eth0
ip -n vm1 link set eth0 address bc:24:11:0a:0b:0c
ip -n vm1 addr add 192.0.2.21/24 dev eth0
ip -n vm2 link set eth0 address bc:24:11:0a:0b:0d
ip -n vm2 addr add 192.0.2.23/24 dev eth0
ip -n dev1 link set eth0 address 02:00:00:00:00:22
ip -n dev1 addr add 192.0.2.22/24 dev eth0
ip -n dev1 addr add 192.0.2.23/24 dev eth0
ip netns exec pi nft -f - <<'NFT'
table inet gateway {
  chain input {
    type filter hook input priority filter; policy drop;
    udp dport 68 counter drop
  }
}
NFT
mac1="$(ip -n srv1 -o link show eth0 | sed -n 's|.*link/ether \([0-9a-f:]*\) .*|\1|p')"
mac2="$(ip -n srv2 -o link show eth0 | sed -n 's|.*link/ether \([0-9a-f:]*\) .*|\1|p')"

# A server on NS, handing out the DHCP options given after it. It answers
# at once, where dnsmasq would ping an address before offering it.
declare -A pids=()
serve() {
  local ns="$1"
  shift
  ip netns exec "${ns}" dnsmasq --keep-in-foreground --conf-file=/dev/null --port=0 --user=root --group=root \
    --interface=eth0 --bind-interfaces --no-ping --dhcp-range=192.0.2.50,192.0.2.99,255.255.255.0,5m \
    --dhcp-leasefile="/run/${ns}.leases" "$@" 2>/dev/null &
  pids["${ns}"]=$!
  for _ in $(seq 50); do
    grep -q . < <(ip netns exec "${ns}" ss -Hlun 'sport = :67') && return 0
    read -rt 0.1 _ <> <(:)
  done
  echo "dnsmasq did not listen in ${ns}"
  exit 2
}
stop() {
  kill "${pids[$1]}" 2>/dev/null
  wait "${pids[$1]}" 2>/dev/null
  unset 'pids[$1]'
}
dropped() { ip netns exec pi nft list chain inet gateway input | sed -n 's/.*counter packets \([0-9]*\) .*/\1/p'; }
probe() { out="$(ip netns exec pi "$@" python3 -I /tree/tools/dhcp-offers.py eth0 "${wait_s:-2}" 2>&1)"; rc=$?; }
printed() { (( rc == 0 )) && [[ "${out}" == "$1" ]]; }
printed_both() { (( rc == 0 )) && (( $(grep -c . <<<"${out}") == 2 )) && grep -qxF "$1" <<<"${out}" && grep -qxF "$2" <<<"${out}"; }
refused() { (( rc == 2 )) && grep -qF -- "$1" <<<"${out}"; }

section "one server, handing out the Pi alone"
serve srv1 --dhcp-option=6,192.0.2.2
probe
expect "it prints the server, its MAC and the one DNS server" printed "server=192.0.2.1 mac=${mac1} dns=192.0.2.2"
expect "the Pi's input chain dropped the offer, which the packet socket saw first" eval '(( $(dropped) >= 1 ))'
expect "and no lease was made" eval '[[ ! -s /run/srv1.leases ]]'
stop srv1

section "one server, handing out a second resolver"
serve srv1 --dhcp-option=6,192.0.2.2,198.51.100.1
probe
expect "both DNS servers are printed, in the offer's order" printed "server=192.0.2.1 mac=${mac1} dns=192.0.2.2,198.51.100.1"
stop srv1

section "one server, handing out no DNS server"
serve srv1 --dhcp-option=6
probe
expect "dns is empty" printed "server=192.0.2.1 mac=${mac1} dns="
stop srv1

section "two servers on the one network"
serve srv1 --dhcp-option=6,192.0.2.2
serve srv2 --dhcp-option=6,192.0.2.5
probe
expect "each server is printed once" \
  printed_both "server=192.0.2.1 mac=${mac1} dns=192.0.2.2" "server=192.0.2.5 mac=${mac2} dns=192.0.2.5"
stop srv1
stop srv2

section "no server"
wait_s=1 probe
expect "nothing is printed, and it passes" printed ""

section "refusals"
out="$(ip netns exec pi python3 -I /tree/tools/dhcp-offers.py nosuch0 1 2>&1)"; rc=$?
expect "an interface that is not there exits 2, naming it" refused "on nosuch0"
probe setpriv --reuid=65534 --regid=65534 --clear-groups
expect "without CAP_NET_RAW it exits 2" refused "could not send a DISCOVER on eth0"
out="$(python3 -I /tree/tools/dhcp-offers.py eth0 soon 2>&1)"; rc=$?
expect "SECONDS that is not a number exits 2" refused "not soon"

# --- smoke's checks ------------------------------------------------------------
# Cut from smoke.sh between the comment opening them and the standby sync's,
# and run in the Pi's namespace with smoke's reporting functions, as root.
mkdir -p /work
sed -n "/^# What the LAN's DHCP hands each device/,/^# The standby sync\./p" /tree/gateway/scripts/smoke.sh |
  head -n -2 >/work/lan-checks.sh
grep -q dhcp-offers.py /work/lan-checks.sh && grep -q 'arping -c 2' /work/lan-checks.sh ||
  { echo "gateway/scripts/smoke.sh no longer holds the checks this test cuts from it"; exit 2; }
smoke() {
  out="$(ip netns exec pi env -i PATH="${PATH}" ROOT=/tree/gateway LAN_IF=eth0 PI_LAN_IP=192.0.2.2 \
    ROUTER_IP=192.0.2.1 DNS_VIP= DOMAIN=example.test "$@" bash -c '
      pass() { printf "OK    %s\n" "$1"; }
      bad() { printf "FAIL  %s\n" "$1"; }
      note() { printf "note  %s\n" "$1"; }
      skip() { printf "SKIP  %s\n" "$1"; }
      need() { command -v "$1" >/dev/null 2>&1; }
      . /work/lan-checks.sh' 2>&1)"
}
says() { grep -qF -- "$1" <<<"${out}"; }
only_says() { says "$1" && ! grep -q '^FAIL' <<<"${out}"; }

section "smoke: the router hands out the Pi alone"
serve srv1 --dhcp-option=6,192.0.2.2
smoke
expect "it passes, and checks no VM with none in .env" \
  eval 'only_says "OK    the router hands devices 192.0.2.2 alone as their DNS server" && ! says ARP'
stop srv1

section "smoke: the router hands out a second resolver"
serve srv1 --dhcp-option=6,192.0.2.2,198.51.100.1
smoke
expect "it fails, naming both and the guide's section" \
  eval 'says "FAIL  the router hands devices DNS 192.0.2.2,198.51.100.1, not 192.0.2.2 alone" && says "§2"'
stop srv1

section "smoke: failover on, and the router hands out DNS_VIP"
serve srv1 --dhcp-option=6,192.0.2.10
smoke DNS_VIP=192.0.2.10
expect "DNS_VIP alone passes" only_says "OK    the router hands devices 192.0.2.10 alone as their DNS server"
stop srv1

section "smoke: a second DHCP server"
serve srv1 --dhcp-option=6,192.0.2.2
serve srv2 --dhcp-option=6,192.0.2.5
smoke
expect "the second fails, by address and MAC, and the router's offer passes" \
  eval 'says "FAIL  192.0.2.5 (${mac2}) answers the LAN'"'"'s DHCP as well as the router" &&
        says "OK    the router hands devices 192.0.2.2 alone"'
stop srv1
stop srv2

section "smoke: who holds the VMs' addresses, with no DHCP server"
smoke VM_MEDIA_HOST=192.0.2.21 VM_APPS_HOST=192.0.2.22 VM_PERSONAL_HOST=192.0.2.23 VM_RENOVATE_HOST=192.0.2.24
expect "with no DHCP server it notes so" says "note  no DHCP server answered a DISCOVER on eth0"
expect "a VM alone at its address passes" \
  says "OK    192.0.2.21, the media VM's address, is held by one Proxmox guest, BC:24:11:0A:0B:0C"
expect "a device at a VM's address fails" \
  says "FAIL  192.0.2.22, the apps VM's address, is held by 02:00:00:00:00:22, not a Proxmox guest"
expect "a device beside a VM at its address fails, naming both" \
  says "FAIL  2 devices answer ARP for 192.0.2.23, the personal VM's address: 02:00:00:00:00:22, BC:24:11:0A:0B:0D."
expect "an address nothing holds is noted" says "note  nothing answers ARP for 192.0.2.24, the Renovate VM's address"

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
