#!/usr/bin/env bash
# The Pi's smoke checks of the LAN itself, against real servers and
# devices: what the LAN's DHCP hands a device, which tools/dhcp-offers.py
# reads, whether a router offers it IPv6, which tools/router-adverts.py
# reads, and who holds each VM's address, which arping reads. In a
# privileged Debian 13 container, network namespaces stand in for the Pi,
# the LAN's switch, two servers, each dnsmasq or an IPv6 router, two VMs
# and a device, and the Pi's input chain drops each offer, as gateway.nft's
# does. The router speaks through a packet socket, so the machine's kernel
# may be without IPv6. Nothing is made in the container's own network
# namespace, which is the machine's. Each tool runs alone, then the smoke's
# three checks, cut from gateway/scripts/smoke.sh. Each case states what it
# expects, and the run exits 1 if any does not hold. Run it when either
# changes.
#
#   tests/lan-smoke.sh    needs Podman, or Docker, that can run a privileged
#                         container, and Debian's archive over HTTP
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
if [[ "${1:-}" != --inside ]]; then
  [[ -z "${1:-}" ]] || { echo "usage: tests/lan-smoke.sh" >&2; exit 2; }
  in_debian --privileged --network host
fi

# --- inside the container, as root -------------------------------------------
shown() { cat <<<"${out}"; }

apt_ready
apt_get "the tools the test uses" python3 iproute2 nftables dnsmasq-base iputils-arping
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

# --- tools/router-adverts.py ---------------------------------------------------
# A stand-in router, which answers one solicitation it may answer (RFC 4861
# §6.1.1), from no address, with one advertisement:
#   router.py ADDRESS HOPS LIFETIME PREFIXES DNS [TAG]
# PREFIXES and DNS are lists split by commas, whose entries may end in
# =SECONDS, a lifetime of their own. TAG is a VLAN's, in hex.
mkdir -p /work
cat >/work/router.py <<'PY'
import socket, struct, sys
from ipaddress import IPv6Address as addr

router, hops, lifetime, prefixes, dns = sys.argv[1:6]
tag = bytes.fromhex("".join(sys.argv[6:]))
s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x86DD))
s.bind(("eth0", 0x86DD))
s.setsockopt(263, 1, struct.pack("iHH8s", socket.if_nametoindex("eth0"), 1, 6, bytes(8)))  # every frame
mac = s.getsockname()[4]


def total(ends, body):
    data = ends + struct.pack("!II", len(body), 58) + body
    n = sum(struct.unpack("!%dH" % (len(data) // 2), data))
    while n > 0xFFFF:
        n = (n & 0xFFFF) + (n >> 16)
    return n


def each(entries):
    for e in filter(None, entries.split(",")):
        name, _, seconds = e.partition("=")
        yield name, int(seconds or 3600)


print("ready", flush=True)
while True:
    f = s.recv(2048)
    if (f[:6] == bytes.fromhex("333300000002") and f[20:22] == bytes([58, 255]) and f[54:56] == bytes([133, 0])
            and f[22:38] == bytes(16) and f[38:54] == addr("ff02::2").packed and len(f) == 62
            and total(f[22:54], f[54:]) == 0xFFFF):
        break
body = struct.pack("!BBHBBHII", 134, 0, 0, 64, 0, int(lifetime), 0, 0) + b"\x01\x01" + mac
for prefix, seconds in each(prefixes):
    net, size = prefix.split("/")
    body += struct.pack("!BBBBIII", 3, 4, int(size), 0xC0, seconds, seconds, 0) + addr(net).packed
for server, seconds in each(dns):
    body += struct.pack("!BBHI", 25, 3, 0, seconds) + addr(server).packed
ends = addr(router).packed + addr("ff02::1").packed
body = body[:2] + struct.pack("!H", ~total(ends, body) & 0xFFFF) + body[4:]
s.send(bytes.fromhex("333300000001") + mac + tag + b"\x86\xdd"
       + struct.pack("!IHBB", 6 << 28, len(body), 58, int(hops)) + ends + body)
PY
route() {
  local ns="$1"
  shift
  ip netns exec "${ns}" python3 -I /work/router.py "$@" >"/run/${ns}.router" &
  pids["${ns}"]=$!
  for _ in $(seq 50); do
    grep -q ready "/run/${ns}.router" && return 0
    read -rt 0.1 _ <> <(:)
  done
  echo "the stand-in router did not start in ${ns}"
  exit 2
}
solicit() { out="$(ip netns exec pi python3 -I /tree/tools/router-adverts.py eth0 1 2>&1)"; rc=$?; }
# The switch hands each frame to the machine's IPv6 filter where it has one
# loaded, which drops it on a kernel without IPv6.
ip netns exec lan sh -c 'f=/proc/sys/net/bridge/bridge-nf-call-ip6tables; [ ! -e "$f" ] || echo 0 >"$f"'

section "a router that offers IPv6"
route srv1 fe80::1 255 1800 2001:db8:1::/64,fd12:3456::/64 2001:db8:1::53,2001:db8:1::54
solicit
expect "it prints the router, its MAC, its lifetime, the networks and the DNS servers" \
  printed "router=fe80::1 mac=${mac1} lifetime=1800 prefixes=2001:db8:1::/64,fd12:3456::/64 dns=2001:db8:1::53,2001:db8:1::54"
stop srv1

section "a router that takes back what it offered"
route srv1 fe80::1 255 0 2001:db8:1::/64=0,2001:db8:2::/64 2001:db8:1::53=0
solicit
expect "a network and a DNS server given for 0 seconds are left out" \
  printed "router=fe80::1 mac=${mac1} lifetime=0 prefixes=2001:db8:2::/64 dns="
stop srv1

section "two routers, an advertisement in a VLAN and one from beyond the network"
route srv1 fe80::1 255 1800 "" ""
route srv2 fe80::2 255 0 fd12:3456::/64 ""
solicit
expect "each router is printed once" \
  printed_both "router=fe80::1 mac=${mac1} lifetime=1800 prefixes= dns=" \
    "router=fe80::2 mac=${mac2} lifetime=0 prefixes=fd12:3456::/64 dns="
stop srv1
stop srv2
route srv1 fe80::1 255 1800 2001:db8:1::/64 "" 8100001e
route srv2 fe80::2 64 1800 2001:db8:1::/64 ""
solicit
expect "one in another VLAN, and one some router passed on, are nobody's on this network" printed ""
stop srv1
stop srv2

section "no router"
solicit
expect "nothing is printed, and it passes" printed ""
out="$(ip netns exec pi python3 -I /tree/tools/router-adverts.py nosuch0 1 2>&1)"; rc=$?
expect "an interface that is not there exits 2, naming it" refused "could not send a router solicitation on nosuch0"

# --- smoke's checks ------------------------------------------------------------
# Cut from smoke.sh between the comment opening them and the standby sync's,
# and run in the Pi's namespace with smoke's reporting functions, as root.
sed -n "/^# What the LAN's DHCP hands each device/,/^# The standby sync\./p" /tree/gateway/scripts/smoke.sh |
  head -n -2 >/work/lan-checks.sh
grep -q dhcp-offers.py /work/lan-checks.sh && grep -q router-adverts.py /work/lan-checks.sh &&
  grep -q 'arping -c 2' /work/lan-checks.sh ||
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

section "smoke: the router hands out the Pi alone, and no IPv6"
serve srv1 --dhcp-option=6,192.0.2.2
smoke
expect "it passes, and checks no VM with none in .env" \
  eval 'only_says "OK    the router hands devices 192.0.2.2 alone as their DNS server" && ! says ARP'
expect "and says that no router offers IPv6" says "OK    no router offers the LAN IPv6"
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

section "smoke: a router that offers IPv6, and a Thread border router"
route srv1 fe80::1 255 1800 2001:db8:1::/64,fd12:3456::/64 2001:db8:1::53
route srv2 fe80::2 255 0 fd12:3456:1::/64 ""
smoke
expect "the router fails, by address and MAC, naming what it offers" \
  says "FAIL  fe80::1 (${mac1}) offers the LAN IPv6: a way out, addresses in 2001:db8:1::/64, DNS 2001:db8:1::53."
expect "the border router is noted" \
  says "note  fe80::2 (${mac2}) advertises IPv6 on the LAN for a private network alone"
expect "and nothing else fails" eval '(( $(grep -c "^FAIL" <<<"${out}") == 1 ))'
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

finish
