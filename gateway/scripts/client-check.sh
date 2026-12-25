#!/usr/bin/env bash
# Verifies, FROM A LAN CLIENT, the things scripts/smoke.sh cannot verify from
# the Pi. Run it on a laptop or desktop: wired, or wireless through the
# downstream access point, not on the gateway.
#
#   on the Pi:      make client-env        # prints the addressing. Nothing secret
#   on the client:  eval "$(ssh pi 'cd /opt/selfhost/gateway && make -s client-env')"
#                   ./scripts/client-check.sh [--strict]
#
# With TRUSTED_ADMIN_NARROW=1 the Pi refuses SSH from outside ADMIN_SUBNET,
# where the run proving chain-admin refuses the LAN is made: paste what make
# client-env prints on the Pi into that client's shell instead. A WireGuard
# peer reaches no sshd at all, so a run from one takes the pasted values too,
# and so does a run from the IoT network (docs/09-iot.md) or the work network
# (docs/10-work-devices.md), where this checks the segment instead: its lease,
# its resolver and AdGuard, and that nothing on the Pi, the router or Proxmox
# but DNS answers it.
#
# Why a second script exists at all: the Pi is not the LAN's default gateway
# and cannot observe LAN traffic, so "is this device using AdGuard" is a
# question only the device can answer. And a connection made on the gateway
# reaches Traefik from an address of the gateway's own, never a LAN client's,
# so the chain split (lan-only admits the LAN, admin-only refuses it) answers
# the Pi the same whether admin-only is narrow or reverted to the whole LAN:
# a pass that means nothing. docs/02-networking.md records both limits. This is
# where the checks they need actually live.
#
# Every check here can fail, and the conditions that make each one fail are the
# failure modes docs/05-router.md and docs/06-segments.md describe: a second
# resolver advertised, the Pi's or the standby's own address advertised in
# place of DNS_VIP, a second DHCP server answering, a Wi-Fi box still NATting
# or still relaying DNS, a device with a hardcoded resolver, and a standby that
# would answer internal names publicly the moment it took over. With failover
# off (DNS_VIP and STANDBY_LAN_IP empty) the right resolver is PI_LAN_IP alone,
# and there is no standby to ask.
#
# Needs bash, curl, and dig or host. Linux and macOS. Other platforms skip the
# platform-specific checks and say so rather than passing.
set -uo pipefail

STRICT=0
MODE=check
for arg in "$@"; do
  case "${arg}" in
    --strict) STRICT=1 ;;
    --print-env) MODE=print-env ;;
    -h|--help) sed -n '2,35p' "$0" | sed 's/^# *//'; exit 0 ;;
    *) echo "Unknown argument: ${arg}" >&2; exit 1 ;;
  esac
done

# The addressing a client needs, and all --print-env ever emits. .env itself
# holds the Cloudflare token and every password and is never committed or
# archived in plaintext (invariant 7). None of these values is a secret. The
# failover pair is empty while failover is off, and WG_ADMIN_SUBNET while no
# peer administers. Each is exported empty then.
CLIENT_VARS=(DOMAIN PI_LAN_IP LAN_SUBNET ROUTER_IP ADMIN_SUBNET WG_SUBNET)
OPTIONAL_VARS=(DNS_VIP STANDBY_LAN_IP WG_ADMIN_SUBNET IOT_SUBNET WORK_SUBNET PROXMOX_HOST)

if [[ "${MODE}" == print-env ]]; then
  ROOT="$(cd "$(dirname "$0")/.." && pwd)"
  # shellcheck source=scripts/lib.sh
  source "${ROOT}/scripts/lib.sh"
  load_env "${ROOT}/.env"
  for var in "${CLIENT_VARS[@]}"; do
    [[ -n "${!var:-}" ]] || { echo "${var} is not set in .env" >&2; exit 1; }
    printf 'export %s=%q\n' "${var}" "${!var}"
  done
  for var in "${OPTIONAL_VARS[@]}"; do
    printf 'export %s=%q\n' "${var}" "${!var:-}"
  done
  exit 0
fi

for var in "${CLIENT_VARS[@]}"; do
  if [[ -z "${!var:-}" ]]; then
    echo "${var} is not set. On the Pi, run 'make client-env' and eval its output" >&2
    echo "here first: it prints addressing, nothing secret." >&2
    exit 1
  fi
done
if [[ -n "${DNS_VIP:-}" && -n "${STANDBY_LAN_IP:-}" ]]; then
  FAILOVER=1
  RESOLVER="${DNS_VIP}"
elif [[ -z "${DNS_VIP:-}" && -z "${STANDBY_LAN_IP:-}" ]]; then
  FAILOVER=0
  RESOLVER="${PI_LAN_IP}"
else
  echo "Only one of DNS_VIP and STANDBY_LAN_IP is set: failover needs both, or neither." >&2
  echo "Fix .env on the Pi ('make validate' says so too), then run 'make client-env' again." >&2
  exit 1
fi

# Two names the AdGuard DNS filter AND HaGeZi Multi both carry as exact rules
# (checked 2026-09-05: ||pagead2.googlesyndication.com^ and ||adnxs.com^ in
# both). ad.doubleclick.net was the first choice and is NOT on HaGeZi Multi:
# only the AdGuard DNS filter's ||doubleclick.net^ covers it, so one list
# dropping it would have read as filtering being off. Override with
# BLOCKED_PROBES="a.example b.example" if your lists differ.
BLOCKED_PROBES="${BLOCKED_PROBES:-pagead2.googlesyndication.com ad.adnxs.com}"

fail=0
skipped=()
pass() { printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }
skip() {
  printf 'SKIP  %s\n' "$1"
  skipped+=("$1")
  [[ "${STRICT}" -eq 1 ]] && fail=1
  return 0
}
need() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------
# Small pure helpers, so the checks below read as checks.
# ---------------------------------------------------------------------------
ip2int() {
  local IFS=. a b c d
  read -r a b c d <<<"$1"
  # Base 10 explicitly: a leading zero would otherwise be read as octal.
  echo $(( (10#$a << 24) | (10#$b << 16) | (10#$c << 8) | 10#$d ))
}
# in_cidr ADDRESS RANGE. A bare address is a /32: validate.sh and Traefik's
# ipAllowList both accept one, so a single admin workstation is a valid range.
in_cidr() {
  local ip="$1" net="${2%/*}" bits=32 mask
  [[ "$2" == */* ]] && bits="${2#*/}"
  [[ "${ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  [[ "${net}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  [[ "${bits}" =~ ^[0-9]+$ && "${bits}" -le 32 ]] || return 1
  mask=$(( bits == 0 ? 0 : (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF ))
  [[ $(( $(ip2int "${ip}") & mask )) -eq $(( $(ip2int "${net}") & mask )) ]]
}
# What AdGuard returns for a blocked name depends on its blocking_mode: default
# and null_ip give 0.0.0.0/:: (a hosts-style rule gives the rule's address),
# nxdomain and refused give an empty answer, custom_ip gives whatever
# blocking_ipv4 holds. The first four read as blocked here. An EMPTY answer is
# only "blocked" when the resolver is known to have answered: the callers
# establish that first, because a timeout is also empty.
looks_blocked() {
  local answers="$1"
  [[ -z "${answers//[[:space:]]/}" ]] && return 0
  while read -r a; do
    [[ -z "${a}" ]] && continue
    case "${a}" in
      0.0.0.0|::|127.0.0.1|::1) ;;
      *) return 1 ;;
    esac
  done <<<"${answers}"
  return 0
}
is_routable() { [[ -n "${1//[[:space:]]/}" ]] && ! looks_blocked "$1"; }
# Addresses via the SYSTEM resolver: whatever DHCP or the operator configured,
# which is the point: this is the path the device really uses. Prints answers.
# Returns 127 when the platform has no tool for it. An empty result is either
# NXDOMAIN or no reply: the system path cannot tell them apart, so the callers
# lean on the direct path for that.
system_lookup() {
  case "$(uname -s)" in
    Linux)  need getent && need awk || return 127
            getent ahostsv4 "$1" 2>/dev/null | awk '{print $1}' | sort -u; return 0 ;;
    Darwin) need dscacheutil || return 127
            dscacheutil -q host -a name "$1" 2>/dev/null | awk '/^ip_address/ {print $2}' | sort -u; return 0 ;;
    *)      return 127 ;;
  esac
}
# direct_lookup NAME SERVER. Prints A answers. Returns 0 when the server
# answered (possibly with nothing: NXDOMAIN), 9 when it did not reply at all,
# 127 with no tool. dig prints nothing for both cases and only its exit status
# separates them, and separating them is what decides between "AdGuard is
# down" and "the rewrite is missing", two different repairs.
direct_lookup() {
  local out rc
  if need dig; then
    out="$(dig +short +time=3 +tries=1 A "$1" "@$2" 2>/dev/null)"; rc=$?
    grep -E '^[0-9.]+$' <<<"${out}"
    [[ ${rc} -eq 9 ]] && return 9
    return 0
  elif need host; then
    out="$(host -W 3 -t A "$1" "$2" 2>&1)"
    awk '/has address/ {print $NF}' <<<"${out}"
    grep -qi 'timed out\|no servers could be reached' <<<"${out}" && return 9
    return 0
  fi
  return 127
}
# curl writes the status itself, including 000 on a failed transfer, so there
# must be no `|| echo 000` fallback here (see smoke.sh for the history). The
# redirect target rides along because a forward-auth redirect is the thing one
# check has to see.
http() { curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' --max-time 10 "$@" 2>/dev/null; }
# tcp_open HOST PORT: whether a TCP connection is made. curl's exit status
# cannot say: 28 is a timeout before a connection and after one alike, and a
# DNS server asked for HTTP takes the connection and answers nothing. The time
# curl took to connect is zero unless it connected, whatever it exits with.
tcp_open() {
  local connect
  connect="$(curl -s -o /dev/null -w '%{time_connect}' --connect-timeout 3 --max-time 5 "http://$1:$2/" 2>/dev/null)"
  [[ "${connect}" =~ [1-9] ]]
}

# ---------------------------------------------------------------------------
# Where am I, and how did I get here.
# ---------------------------------------------------------------------------
OS="$(uname -s)"
IFACE=""; MYIP=""; GATEWAY=""; PI_SRC=""
# PI_SRC is the address this host sends to the Pi from, which Traefik judges.
# For a WireGuard peer it is the tunnel's, while the main table's default route
# stays on the network the device sits on: wg-quick and the WireGuard apps route
# the tunnel through a table of their own, or through split routes.
case "${OS}" in
  Linux)
    # Scan for the keywords rather than counting fields: a gateway-less default
    # ("default dev tun0 scope link") or a multipath one shifts every position.
    IFS='|' read -r GATEWAY IFACE < <(ip -4 route show default 2>/dev/null |
      awk '/^default/ {g="";d="";for(i=1;i<=NF;i++){if($i=="via")g=$(i+1);if($i=="dev")d=$(i+1)};print g "|" d;exit}')
    [[ -n "${IFACE}" ]] && MYIP="$(ip -4 -o addr show dev "${IFACE}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
    PI_SRC="$(ip -4 route get "${PI_LAN_IP}" 2>/dev/null |
      awk '{for(i=1;i<NF;i++)if($i=="src"){print $(i+1);exit}}')"
    ;;
  Darwin)
    GATEWAY="$(route -n get default 2>/dev/null | awk '/gateway:/ {print $2}')"
    IFACE="$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')"
    [[ -n "${IFACE}" ]] && MYIP="$(ipconfig getifaddr "${IFACE}" 2>/dev/null)"
    pi_if="$(route -n get "${PI_LAN_IP}" 2>/dev/null | awk '/interface:/ {print $2}')"
    [[ -n "${pi_if}" ]] && PI_SRC="$(ifconfig "${pi_if}" 2>/dev/null | awk '$1 == "inet" {print $2; exit}')"
    ;;
esac
PI_SRC="${PI_SRC:-${MYIP}}"

echo "Client:   ${MYIP:-?} on ${IFACE:-?} via ${GATEWAY:-?} (${OS})"
echo "Gateway:  Pi ${PI_LAN_IP}, router ${ROUTER_IP}, LAN ${LAN_SUBNET}, admin ${ADMIN_SUBNET}"
if [[ ${FAILOVER} -eq 1 ]]; then
  echo "DNS:      DNS_VIP ${DNS_VIP}, standby ${STANDBY_LAN_IP}"
else
  echo "DNS:      PI_LAN_IP ${PI_LAN_IP} (failover is off)"
fi

# Wireless or wired decides which of the two questions this run answers, so it
# is stated rather than left to the reader to know.
link="unknown"
if [[ "${OS}" == Linux && -n "${IFACE}" ]]; then
  [[ -d "/sys/class/net/${IFACE}/wireless" ]] && link="wireless" || link="wired"
elif [[ "${OS}" == Darwin && -n "${IFACE}" ]]; then
  if grep -q "Wi-Fi" < <(networksetup -listallhardwareports 2>/dev/null | grep -B1 "Device: ${IFACE}$"); then
    link="wireless"
  else
    link="wired"
  fi
fi
note "this client is ${link}: a wireless run tests the access point's bridging, a wired run the router alone"

on_lan=0
[[ -n "${MYIP}" ]] && in_cidr "${MYIP}" "${LAN_SUBNET}" && on_lan=1
# The networks the router routes beside the LAN. From one of them the LAN's
# questions change: the router's leg in the segment is the gateway and hands
# out the lease, the Pi is never one hop away, and what must be shown is that
# nothing but DNS answers.
segment="" segment_net="" segment_doc=""
if [[ ${on_lan} -eq 1 || -z "${MYIP}" ]]; then
  :
elif in_cidr "${MYIP}" "${IOT_SUBNET:-none}"; then
  segment="the IoT network" segment_net="${IOT_SUBNET}" segment_doc=docs/09-iot.md
elif in_cidr "${MYIP}" "${WORK_SUBNET:-none}"; then
  segment="the work network" segment_net="${WORK_SUBNET}" segment_doc=docs/10-work-devices.md
fi
[[ -z "${segment}" ]] ||
  note "this client is on ${segment} ${segment_net}: the segment's checks run in place of the LAN's"

# ---------------------------------------------------------------------------
# 1. Membership. A device behind a Wi-Fi box that is still routing sits in the
#    box's own subnet with the box as its gateway, and everything this
#    deployment attributes by source address then sees the box, not the device.
# ---------------------------------------------------------------------------
if [[ -z "${MYIP}" || -z "${GATEWAY}" ]]; then
  skip "membership: could not read this host's address and default route on ${OS}"
else
  if [[ ${on_lan} -eq 1 ]]; then
    pass "this client holds a ${LAN_SUBNET} address: ${MYIP}"
  elif [[ -n "${segment}" ]]; then
    pass "this client holds an address of ${segment}: ${MYIP}, inside ${segment_net}"
  else
    bad "this client is ${MYIP}, outside ${LAN_SUBNET}: behind a box still NATting (docs/06 §3),"
    printf '      or on a routed segment or the VPN. This script is for %s members. Behind NAT,\n' "${LAN_SUBNET}"
    printf '      AdGuard, Traefik and CrowdSec all see the box, not this device.\n'
  fi
  if [[ -n "${segment}" ]]; then
    if in_cidr "${GATEWAY}" "${segment_net}"; then
      pass "default gateway is ${GATEWAY}, the router's leg in ${segment}"
    else
      bad "default gateway is ${GATEWAY}, outside ${segment_net}: the access point is routing, not bridging (${segment_doc} §5)"
    fi
  elif [[ "${GATEWAY}" == "${ROUTER_IP}" ]]; then
    pass "default gateway is the router, ${ROUTER_IP}"
  elif [[ "${GATEWAY}" == "${PI_LAN_IP}" ]]; then
    bad "default gateway is the Pi: the Pi is not the LAN's router and forwards no LAN→LAN traffic"
  else
    bad "default gateway is ${GATEWAY}, not ${ROUTER_IP}: a second router is in the path"
  fi
fi

# ---------------------------------------------------------------------------
# 2. One hop to the Pi. A bridged access point is transparent at layer 2, so
#    the Pi's own MAC appears in this host's neighbour table after one ping.
#    Behind a box still NATting the Pi is off-link: this host never ARPs for
#    it and has no entry at all. That, with check 1, is the NAT signature.
#    The Pi and the gateway sharing one MAC means something is proxy-ARPing
#    for the Pi, which is its own kind of wrong.
# ---------------------------------------------------------------------------
pi_mac=""; gw_mac=""
if [[ -n "${segment}" ]]; then
  note "layer-2 adjacency, not asked: ${segment} is routed, so the Pi is never one hop away from it"
elif [[ ${on_lan} -eq 0 ]]; then
  skip "layer-2 adjacency: this client is not on ${LAN_SUBNET}, so it cannot ARP for the Pi at all"
else
  if [[ "${OS}" == Linux ]] && need ip && need ping; then
    ping -c1 -W2 "${PI_LAN_IP}" >/dev/null 2>&1; ping -c1 -W2 "${GATEWAY}" >/dev/null 2>&1
    pi_mac="$(ip neigh show to "${PI_LAN_IP}" 2>/dev/null | awk '/lladdr/ {print $5}' | head -n1)"
    gw_mac="$(ip neigh show to "${GATEWAY}" 2>/dev/null | awk '/lladdr/ {print $5}' | head -n1)"
  elif [[ "${OS}" == Darwin ]] && need arp && need ping; then
    # macOS ping's -W is milliseconds. Linux's is seconds.
    ping -c1 -W2000 "${PI_LAN_IP}" >/dev/null 2>&1; ping -c1 -W2000 "${GATEWAY}" >/dev/null 2>&1
    pi_mac="$(arp -n "${PI_LAN_IP}" 2>/dev/null | awk '{print $4}' | grep -E '^([0-9a-f]{1,2}:){5}' | head -n1)"
    gw_mac="$(arp -n "${GATEWAY}" 2>/dev/null | awk '{print $4}' | grep -E '^([0-9a-f]{1,2}:){5}' | head -n1)"
  fi
  if [[ -z "${pi_mac}" && -z "${gw_mac}" ]]; then
    skip "layer-2 adjacency: no neighbour table available on ${OS}"
  elif [[ -z "${pi_mac}" ]]; then
    bad "no neighbour entry for the Pi ${PI_LAN_IP} although ${GATEWAY} answers ARP: the Pi is down,"
    printf '      or a box using this LAN'"'"'s own addressing is translating between here and it\n'
  elif [[ "${pi_mac}" == "${gw_mac}" ]]; then
    bad "the Pi and the gateway answer from the same MAC (${pi_mac}): something is proxy-ARPing"
    printf '      for the Pi. This client is not seeing the Pi itself\n'
  else
    pass "the Pi is one layer-2 hop away (${pi_mac})"
  fi
fi

# ---------------------------------------------------------------------------
# 3. Who handed out the lease. Exactly one DHCP server exists on the LAN and it
#    is the router. A second one: a Wi-Fi box left in its factory mode: wins
#    some leases and loses others, and name resolution goes intermittent per
#    device, which reads as anything but what it is. Only THIS interface's
#    lease counts: dhclient never prunes its files, so a laptop that once
#    docked at work has a wired lease from another network on disk.
# ---------------------------------------------------------------------------
dhcp_server=""
if [[ "${OS}" == Linux && -n "${IFACE}" ]]; then
  if need nmcli; then
    # Multiline mode prints one "DHCP4.OPTION[n]:key = value" per line. -g would
    # join every option onto one line with " | ", and a greedy strip then keeps
    # the rest of the line, which never equals an address.
    dhcp_server="$(nmcli -t -m multiline -f DHCP4.OPTION dev show "${IFACE}" 2>/dev/null |
                   sed -n 's/.*dhcp_server_identifier = \([0-9.]*\).*/\1/p' | head -n1)"
  fi
  if [[ -z "${dhcp_server}" ]]; then
    # networkd names each lease file by interface index and nothing inside it
    # names the interface (systemd v257 src/network/networkd-link.c:2704), so
    # only this interface's index may be read: a glob takes whichever sorts
    # first, and "35" sorts before "4".
    ifindex="$(cat "/sys/class/net/${IFACE}/ifindex" 2>/dev/null)"
    for lease in "/var/lib/dhcp/dhclient.${IFACE}.leases" /var/lib/dhcp/dhclient.leases \
                 /var/lib/NetworkManager/dhclient-*-"${IFACE}".lease \
                 "${ifindex:+/run/systemd/netif/leases/${ifindex}}"; do
      [[ -f "${lease}" && -r "${lease}" ]] || continue
      # dhclient: the LAST lease block naming this interface. networkd: a flat
      # SERVER_ADDRESS= file, one per interface index.
      dhcp_server="$(awk -v i="${IFACE}" '
        /^lease \{/ {b=""; in1=1}
        in1 {b=b $0 "\n"}
        /^\}/ {if (b ~ "interface \"" i "\"") last=b; in1=0}
        /^SERVER_ADDRESS=/ {last=$0 "\n"}
        END {printf "%s", last}' "${lease}" |
        grep -o 'dhcp-server-identifier [0-9.]*\|SERVER_ADDRESS=[0-9.]*' | tail -n1 | grep -o '[0-9.]*$')"
      [[ -n "${dhcp_server}" ]] && break
    done
  fi
  if [[ -z "${dhcp_server}" ]] && need dhcpcd; then
    dhcp_server="$(dhcpcd -U "${IFACE}" 2>/dev/null | sed -n "s/^dhcp_server_identifier='\(.*\)'/\1/p")"
  fi
elif [[ "${OS}" == Darwin && -n "${IFACE}" ]]; then
  dhcp_server="$(ipconfig getpacket "${IFACE}" 2>/dev/null | awk '/server_identifier/ {print $NF}')"
fi
if [[ -z "${dhcp_server}" ]]; then
  skip "DHCP server identity: no lease information readable here (static address, or an unsupported client)"
elif [[ -n "${segment}" && "${dhcp_server}" == "${GATEWAY}" ]]; then
  pass "the lease came from the router's leg in ${segment}, ${GATEWAY}"
elif [[ -n "${segment}" ]]; then
  bad "the lease came from ${dhcp_server}, not the gateway ${GATEWAY}: a second DHCP server is answering"
  printf '      in %s. Turn it off: the router alone hands out leases there (%s §4 and §5).\n' "${segment}" "${segment_doc}"
elif [[ "${dhcp_server}" == "${ROUTER_IP}" ]]; then
  pass "the lease came from the router, ${ROUTER_IP}"
else
  bad "the lease came from ${dhcp_server}, not ${ROUTER_IP}: a second DHCP server is answering"
  printf '      on this segment. docs/06-segments.md §3.2: turn the access point'"'"'s DHCP server off.\n'
fi

# ---------------------------------------------------------------------------
# 4. The resolver this device was told to use. AdGuard is advertised, not
#    enforced, for the LAN, so this is the check that decides whether the
#    advertisement reached this device intact. DNS_VIP, and nothing else, is
#    right: it is held by whichever of the Pi and the standby is healthy. The
#    Pi's own address works until the Pi's AdGuard stops, which is the outage
#    the standby exists to cover. With failover off it is the right answer,
#    alone. A second address is the failure
#    docs/05-router.md §2 calls the worst kind: clients pick between advertised
#    resolvers freely, so half of lookups bypass AdGuard, or, when it is the
#    standby's own address, run through its lean blocklists instead of the
#    Pi's. systemd-resolved queries every default-route link's servers AND its
#    global DNS= list in parallel, so both are "this device's resolvers".
# ---------------------------------------------------------------------------
resolvers=""; beside=""; forwarder=0
if [[ "${OS}" == Linux ]]; then
  if need nmcli && [[ -n "${IFACE}" ]]; then
    # IPv6 too: an RDNSS resolver from the router's RA sits beside the IPv4
    # one, and is the case the IPv6 advice below exists for. -e no, because
    # terse output escapes every ':' in an address with a backslash
    # (NetworkManager 1.52.1 src/nmcli/utils.c:1355-1364).
    resolvers="$(for f in IP4.DNS IP6.DNS; do nmcli -e no -g "${f}" dev show "${IFACE}" 2>/dev/null; done |
                 tr '|' '\n' | tr -d ' ' | sed '/^$/d')"
  fi
  if need resolvectl; then
    # A query no routing domain claims goes to the Global servers and to every
    # link that is a default route (systemd v257 man/systemd-resolved.service.xml
    # :219-221), so all of those count, beside this interface's own. A long
    # list wraps onto lines indented under the first (src/resolve/resolvectl.c
    # :1554-1580), so those are joined back first.
    rdns="$(resolvectl dns 2>/dev/null | awk '/^[^ ]/ {if (l != "") print l; l = $0; next} {l = l $0} END {if (l != "") print l}')"
    links="$(resolvectl default-route 2>/dev/null | sed -n 's/^Link [0-9]* (\(.*\)): yes$/\1/p')"
    [[ -n "${IFACE}" ]] && links="$(printf '%s\n%s' "${links}" "${IFACE}")"
    resolved_dns="$(
      sed -n 's/^Global:\(.*\)/\1/p' <<<"${rdns}"
      while IFS= read -r l; do
        [[ -n "${l}" ]] && grep -F "(${l}):" <<<"${rdns}" | sed -n 's/^Link [0-9]* ([^)]*)://p'
      done <<<"${links}")"
    resolvers="$(printf '%s\n%s\n' "${resolvers}" "$(tr ' ' '\n' <<<"${resolved_dns}")" | sed '/^$/d')"
  fi
  # libc asks what resolv.conf lists, whatever any manager says, so its servers
  # are this device's too. A loopback line only forwards, and only a manager's
  # list can say where to: with none read, the check cannot run, whatever else
  # resolv.conf lists beside it.
  if [[ -r /etc/resolv.conf ]]; then
    beside="$(awk '/^nameserver/ && $2 !~ /^(127\.|::1$)/ {print $2}' /etc/resolv.conf)"
    if [[ -z "${resolvers//[[:space:]]/}" ]] &&
       awk '/^nameserver/ && $2 ~ /^(127\.|::1$)/ {f = 1} END {exit !f}' /etc/resolv.conf; then
      forwarder=1
    else
      resolvers="$(printf '%s\n%s\n' "${resolvers}" "${beside}")"
    fi
  fi
  resolvers="$(sed '/^$/d' <<<"${resolvers}" | sort -u)"
elif [[ "${OS}" == Darwin ]]; then
  resolvers="$(scutil --dns 2>/dev/null | awk '/^resolver #1/,/^resolver #2/' | awk '/nameserver\[/ {print $3}')"
fi
if [[ ${forwarder} -eq 1 ]]; then
  skip "advertised resolver: a local forwarder (127.x or ::1) sits in front of the system resolver. Check its upstream by hand"
  if [[ -n "${beside}" ]]; then
    printf '      resolv.conf also lists %s beside it, which this device may ask directly.\n' "${beside//$'\n'/ }"
  fi
elif [[ -z "${resolvers//[[:space:]]/}" ]]; then
  skip "advertised resolver: could not read the system resolver list on ${OS}"
else
  advertised() { [[ -n "$1" ]] && grep -Fqx "$1" <<<"${resolvers}"; }
  known=(-e "${PI_LAN_IP}")
  [[ ${FAILOVER} -eq 1 ]] && known+=(-e "${DNS_VIP}" -e "${STANDBY_LAN_IP}")
  others="$(grep -Fvx "${known[@]}" <<<"${resolvers}" | sed '/^$/d' | sort -u | tr '\n' ' ')"
  if [[ "$(sed '/^$/d' <<<"${resolvers}" | sort -u)" == "${RESOLVER}" && ${FAILOVER} -eq 1 ]]; then
    pass "the only advertised resolver is DNS_VIP, ${DNS_VIP}: whichever node is healthy answers it"
  elif [[ "$(sed '/^$/d' <<<"${resolvers}" | sort -u)" == "${RESOLVER}" ]]; then
    pass "the only advertised resolver is the Pi, ${PI_LAN_IP}: failover is off, so that is right"
  elif ! advertised "${DNS_VIP:-}" && ! advertised "${PI_LAN_IP}" && ! advertised "${STANDBY_LAN_IP:-}"; then
    bad "this device's resolver is ${resolvers//$'\n'/ }, not $( ((FAILOVER)) && echo DNS_VIP || echo PI_LAN_IP). AdGuard sees nothing from it"
  elif [[ ${FAILOVER} -eq 0 ]]; then
    bad "resolvers include ${others}: clients choose freely, so about half of lookups"
    printf '      bypass AdGuard and miss the split-horizon rewrite. Advertise PI_LAN_IP %s alone.\n' "${PI_LAN_IP}"
    case "${others}" in
      *:*) printf '      An IPv6 address here came from the router'"'"'s RA (RDNSS) or DHCPv6, not the DHCPv4\n'
           printf '      page docs/05-router.md §2 describes: turn that advertisement off.\n' ;;
    esac
  else
    if advertised "${PI_LAN_IP}"; then
      bad "no failover: the router still advertises the Pi's own address, ${PI_LAN_IP}, when the"
      printf '      Pi'"'"'s AdGuard stops, so does DNS here. Advertise DNS_VIP %s alone (docs/05-router.md §2).\n' "${DNS_VIP}"
    fi
    if advertised "${STANDBY_LAN_IP}"; then
      bad "the standby's own address, ${STANDBY_LAN_IP}, is advertised: this device sends queries"
      printf '      straight to the standby, whose lean blocklists filter differently. Advertise DNS_VIP alone.\n'
    fi
    if [[ -n "${others// /}" ]]; then
      bad "resolvers include ${others}: clients choose freely, so about half of lookups"
      printf '      bypass AdGuard and miss the split-horizon rewrite. Advertise DNS_VIP alone.\n'
      case "${others}" in
        *:*) printf '      An IPv6 address here came from the router'"'"'s RA (RDNSS) or DHCPv6, not the DHCPv4\n'
             printf '      page docs/05-router.md §2 describes: turn that advertisement off.\n' ;;
      esac
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 5. Split horizon, both ways. A RANDOM name under the domain: only the
#    *.${DOMAIN} rewrite can answer it, so an /etc/hosts line or a cached
#    entry for a real host cannot satisfy this with no DNS query at all.
#    Through the system resolver proves the device is really using AdGuard.
#    Directly at AdGuard proves the rewrite exists. One without the other
#    cannot tell "AdGuard is fine and this device ignores it" from "AdGuard's
#    wizard step was never done". The standby is asked too: it must hold the
#    same rewrite, or a takeover sends every internal name to the public
#    record. Its silence is the standby's fault, not this device's, but the
#    check did not run, so it is a skip.
# ---------------------------------------------------------------------------
probe="cc-${RANDOM}${RANDOM}.${DOMAIN}"
via_system="$(system_lookup "${probe}")"; sys_rc=$?
via_direct="$(direct_lookup "${probe}" "${PI_LAN_IP}")"; dir_rc=$?
if [[ ${sys_rc} -eq 127 ]]; then
  skip "split horizon via the system resolver: no system lookup tool on ${OS}"
elif grep -Fqx "${PI_LAN_IP}" <<<"${via_system}"; then
  pass "a random *.${DOMAIN} name resolves to ${PI_LAN_IP} through this device's own resolver"
elif [[ -z "${via_system//[[:space:]]/}" ]]; then
  bad "a random *.${DOMAIN} name did not resolve through this device's resolver: it is not"
  printf '      asking AdGuard (or the rewrite is missing, the next line says which)\n'
else
  bad "a random *.${DOMAIN} name resolved to ${via_system//$'\n'/ } through this device's resolver:"
  printf '      a public answer, so this lookup did not go through AdGuard'"'"'s rewrite\n'
fi
if [[ ${dir_rc} -eq 127 ]]; then
  skip "split horizon directly at AdGuard, neither dig nor host is installed"
elif [[ ${dir_rc} -eq 9 ]]; then
  bad "no reply from ${PI_LAN_IP}:53. AdGuard is down, or 53 is not reachable from here"
elif grep -Fqx "${PI_LAN_IP}" <<<"${via_direct}"; then
  pass "AdGuard itself answers ${PI_LAN_IP} for that name: the *.${DOMAIN} rewrite is in place"
elif [[ -z "${via_direct//[[:space:]]/}" ]]; then
  bad "AdGuard answered, but has no record for a random *.${DOMAIN} name: the rewrite has not been added"
else
  bad "AdGuard answers ${via_direct//$'\n'/ } for a random *.${DOMAIN} name: the rewrite has not been added"
fi
if [[ ${FAILOVER} -eq 0 ]]; then
  note "split horizon at the standby, not asked: failover is off, so there is no standby"
elif [[ -n "${segment}" ]]; then
  note "split horizon at the standby, not asked: the router admits ${segment} to DNS_VIP and the Pi alone, so the standby answers it only through DNS_VIP, during a takeover"
elif [[ ${dir_rc} -eq 127 ]]; then
  skip "split horizon at the standby, neither dig nor host is installed"
else
  via_standby="$(direct_lookup "${probe}" "${STANDBY_LAN_IP}")"; sb_rc=$?
  if [[ ${sb_rc} -eq 9 ]]; then
    skip "split horizon at the standby: no reply from ${STANDBY_LAN_IP}:53. It is down or unreachable, so DNS_VIP has nowhere to go if the Pi fails (the standby's fault, not this device's, make smoke says so too)"
  elif grep -Fqx "${PI_LAN_IP}" <<<"${via_standby}"; then
    pass "the standby also answers ${PI_LAN_IP} for that name: a takeover keeps the split horizon"
  elif [[ -z "${via_standby//[[:space:]]/}" ]]; then
    bad "the standby answered, but has no record for a random *.${DOMAIN} name: a takeover would"
    printf '      send every internal name to the public record. Its rewrite is missing\n'
  else
    bad "the standby answers ${via_standby//$'\n'/ } for a random *.${DOMAIN} name, not ${PI_LAN_IP}:"
    printf '      a takeover would send internal names to the wrong place\n'
  fi
fi

# ---------------------------------------------------------------------------
# 6. Filtering reaches this device. "Blocked" is decided by AGREEMENT with
#    AdGuard, never by an empty answer alone: AdGuard, asked directly, must
#    both be up (a public name resolves) and block the probe, which proves
#    the name is on the lists, and then the device's own answer must match.
#    That is what separates "the device bypasses AdGuard" from "the lists do
#    not carry this name" from "a probe timed out", which all look alike.
# ---------------------------------------------------------------------------
if [[ ${sys_rc} -eq 127 ]]; then
  skip "filtering: no system lookup tool on ${OS}"
elif [[ ${dir_rc} -eq 127 ]]; then
  skip "filtering: cannot ask AdGuard directly (no dig or host), so a device answer cannot be judged"
else
  ctl_sys="$(system_lookup example.com)"
  ctl_direct="$(direct_lookup example.com "${PI_LAN_IP}")"; ctl_rc=$?
  if ! is_routable "${ctl_sys}"; then
    bad "example.com does not resolve through this device's resolver: DNS is broken here, so nothing below can be judged"
  elif [[ ${ctl_rc} -eq 9 ]] || ! is_routable "${ctl_direct}"; then
    bad "AdGuard at ${PI_LAN_IP} does not resolve example.com: it is down or Unbound is not resolving for it"
  elif [[ "${segment}" == "the work network" ]]; then
    # The other way round: none of the household's lists applies to this
    # network, and AdGuard refuses it the names of work.txt
    # (docs/10-work-devices.md §7). Such a name may have no address of its own,
    # so here only 0.0.0.0 is a refusal.
    listed=""
    for d in ${BLOCKED_PROBES}; do
      is_routable "$(direct_lookup "${d}" "${PI_LAN_IP}")" || listed+=" ${d}"
    done
    if [[ -z "${listed}" ]]; then
      pass "public names resolve, here and at AdGuard, and none of the household's lists applies here (${BLOCKED_PROBES} resolve)"
    else
      bad "AdGuard gives this network no address for${listed}: the household's lists apply to it. Run make reload on the Pi"
    fi
    d="$(sed -n '/^[^#[:space:]]/{p;q;}' "$(dirname "$0")/../config/static/adguard/work.txt" 2>/dev/null)"
    if [[ -z "${d}" ]]; then
      skip "the names refused to the work network: no config/static/adguard/work.txt beside this script names one"
    elif dir="$(direct_lookup "${d}" "${PI_LAN_IP}")"; [[ -n "${dir}" ]] && looks_blocked "${dir}"; then
      pass "AdGuard refuses this network ${d}, as config/static/adguard/work.txt asks"
    else
      bad "AdGuard answers this network ${dir:-no address} for ${d}, not the 0.0.0.0 of a name in work.txt. Run make reload on the Pi"
    fi
  else
    pass "public names resolve, here and at AdGuard (example.com → ${ctl_sys//$'\n'/ })"
    listed=0; agree=0; bypass=0; total=0
    for d in ${BLOCKED_PROBES}; do
      total=$((total + 1))
      dir="$(direct_lookup "${d}" "${PI_LAN_IP}")"; drc=$?
      # Counts only when AdGuard answered AND blocked: that proves the name is
      # on the lists, which is what makes the device's own answer judgeable.
      if [[ ${drc} -ne 0 ]] || ! looks_blocked "${dir}"; then continue; fi
      listed=$((listed + 1))
      sys="$(system_lookup "${d}")"
      if looks_blocked "${sys}"; then agree=$((agree + 1)); else bypass=$((bypass + 1)); fi
    done
    if [[ ${listed} -eq 0 ]]; then
      bad "AdGuard does not block any of: ${BLOCKED_PROBES}. Filtering is off, the blocklists were"
      printf '      never applied (make adguard-filters), blocking_mode is custom_ip, or these names are not\n'
      printf '      on your lists: set BLOCKED_PROBES to names that are\n'
    elif [[ ${bypass} -gt 0 ]]; then
      bad "AdGuard blocks ${listed}/${total} probe names, but this device resolved ${bypass} of them: its"
      printf '      lookups are not going through AdGuard, or AdGuard has filtering disabled for this client\n'
    else
      pass "AdGuard's filtering reaches this device (${agree}/${listed} listed names blocked here too)"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 7. The chain split. This is the check smoke.sh deliberately omits: from the
#    Pi a probe never arrives as a LAN address, so both halves are only true
#    from here. The names are PINNED to the Pi with --resolve: DNS is check
#    5's job, and without the pin a missing rewrite sends the probe out to the
#    WAN address, where a router doing NAT loopback delivers it to Traefik as
#    ITS address (inside the LAN, outside the admin range) and both halves
#    pass on an address that was never this client's. SNI and the certificate
#    are still checked, so the pin proves nothing about DNS and everything
#    about the chains.
#    home-only must admit this client to the recovery tools, unless it is a
#    WireGuard peer, which it must refuse. admin-only must refuse it, unless
#    it is inside ${ADMIN_SUBNET}, or a peer inside WG_ADMIN_SUBNET, in which
#    case forward auth must REDIRECT it: a 2xx there means authentik has gone
#    from chain-admin, a 5xx that Traefik cannot reach Authentik, and a 404
#    that no router matched at all, so no middleware was consulted.
# ---------------------------------------------------------------------------
explain_curl() {  # explain_curl URL RC
  case "$2" in
    6)  bad "$1: the name did not resolve for curl (exit 6)" ;;
    7)  bad "$1: connection refused (exit 7): nothing listening on ${PI_LAN_IP}:443" ;;
    28) bad "$1: timed out (exit 28): ${PI_LAN_IP}:443 does not answer from here" ;;
    60) bad "$1: certificate not trusted (exit 60): the wildcard has not issued, or this is not Traefik" ;;
    *)  bad "$1: no HTTPS answer (curl exit $2)" ;;
  esac
}
if [[ -n "${segment}" ]] && ! need curl; then
  skip "the boundary of ${segment}: curl is not installed"
elif [[ -n "${segment}" ]]; then
  # The Pi's own firewall drops the segment from all of these, and the router's
  # rules again. Proxmox's admits its admin range and the Pi alone. What
  # connects here is a grant the segment must not have. Every other LAN device
  # has the router's rule alone in front of it, and a listener on one is the
  # test of that (§10 of the segment's page).
  targets=("${PI_LAN_IP}:22" "${PI_LAN_IP}:80" "${PI_LAN_IP}:443" "${PI_LAN_IP}:3128" "${PI_LAN_IP}:51821"
           "${ROUTER_IP}:22" "${ROUTER_IP}:80" "${ROUTER_IP}:443")
  [[ -n "${PROXMOX_HOST:-}" ]] && targets+=("${PROXMOX_HOST}:22" "${PROXMOX_HOST}:8006")
  [[ ${FAILOVER} -eq 1 ]] && targets+=("${STANDBY_LAN_IP}:22" "${STANDBY_LAN_IP}:53")
  [[ "${GATEWAY}" != "${ROUTER_IP}" ]] && targets+=("${GATEWAY}:22" "${GATEWAY}:80" "${GATEWAY}:443")
  hosts="the Pi, the router"
  [[ -n "${PROXMOX_HOST:-}" ]] && hosts+=", Proxmox"
  [[ ${FAILOVER} -eq 1 ]] && hosts+=", the standby"
  hosts="${hosts%, *} or ${hosts##*, }"
  open=()
  for t in "${targets[@]}"; do
    tcp_open "${t%:*}" "${t##*:}" && open+=("${t}")
  done
  if [[ ${#open[@]} -eq 0 ]]; then
    pass "nothing on ${hosts} answers ${segment} over TCP (${#targets[@]} ports)"
  else
    bad "${segment} connects to ${open[*]}: the router's rules (${segment_doc} §4) or the Pi's are missing"
  fi
  [[ -z "${PROXMOX_HOST:-}" ]] && skip "Proxmox's UI from ${segment}: PROXMOX_HOST was not given. make client-env prints it"
  if need dig; then
    if grep -qE '^[0-9.]+$' < <(dig +short +time=3 +tries=1 A example.com @1.1.1.1 2>/dev/null); then
      note "a public resolver answers this network directly: AdGuard is advertised here, not enforced (docs/09-iot.md §4.3 enforces it on the IoT network)"
    else
      pass "no public resolver answers this network: AdGuard is the only way to resolve from here"
    fi
  fi
elif ! need curl; then
  skip "chain split: curl is not installed"
else
  pin=(--resolve "traefik.${DOMAIN}:443:${PI_LAN_IP}" --resolve "pve.${DOMAIN}:443:${PI_LAN_IP}")
  # A peer away from home reaches the household's routes, and chain-admin only
  # from WG_ADMIN_SUBNET. Each verdict here is on PI_SRC, the address Traefik
  # sees, which is the tunnel's when the route to the Pi is the tunnel.
  peer=0; admin_peer=0
  if [[ -n "${PI_SRC}" ]] && in_cidr "${PI_SRC}" "${WG_SUBNET}"; then
    peer=1
    [[ -n "${WG_ADMIN_SUBNET:-}" ]] && in_cidr "${PI_SRC}" "${WG_ADMIN_SUBNET}" && admin_peer=1
  fi

  out="$(http "${pin[@]}" "https://traefik.${DOMAIN}/")"; rc=$?
  read -r code _ <<<"${out}"
  if [[ "${code}" == "000" ]]; then
    explain_curl "https://traefik.${DOMAIN}" "${rc}"
  elif [[ "${code}" == "404" ]]; then
    bad "no router matched traefik.${DOMAIN} (404): home-only was never consulted. The dashboard router is missing"
  elif [[ ${peer} -eq 1 && "${code}" == "403" ]]; then
    pass "chain-recovery refuses this WireGuard peer (traefik.${DOMAIN} → 403): the recovery tools answer the LAN alone"
  elif [[ ${peer} -eq 1 ]]; then
    bad "chain-recovery ADMITTED this WireGuard peer (traefik.${DOMAIN} → ${code}) from ${PI_SRC}: home-only has been widened to the tunnel"
  elif [[ "${code}" == "403" ]]; then
    bad "chain-recovery refused this client (403): home-only no longer covers ${PI_SRC:-this address}"
  elif [[ "${code}" == "418" ]]; then
    bad "recovery-refused took this client for a VM (traefik.${DOMAIN} → 418): ${PI_SRC:-this address} is a VM_*_HOST of the Pi's .env, or the router names more than the VMs"
  elif [[ "${code}" =~ ^(200|30[1278])$ ]]; then
    pass "chain-recovery admits this client (traefik.${DOMAIN} → ${code})"
  else
    bad "traefik.${DOMAIN} → ${code}: not the 200 or 302 chain-recovery gives an admitted client"
  fi

  out="$(http "${pin[@]}" "https://pve.${DOMAIN}/")"; rc=$?
  read -r code loc <<<"${out}"
  if [[ "${code}" == "000" ]]; then
    explain_curl "https://pve.${DOMAIN}" "${rc}"
  elif [[ "${code}" == "404" ]]; then
    bad "no router matched pve.${DOMAIN} (404): admin-only was never consulted"
  elif [[ -z "${PI_SRC}" ]]; then
    skip "chain-admin: cannot tell which side of ${ADMIN_SUBNET} this client is on (pve.${DOMAIN} → ${code})"
  elif [[ ${admin_peer} -eq 1 ]] || { [[ ${peer} -eq 0 ]] && in_cidr "${PI_SRC}" "${ADMIN_SUBNET}"; }; then
    inside="${ADMIN_SUBNET}"
    [[ ${admin_peer} -eq 1 ]] && inside="WG_ADMIN_SUBNET ${WG_ADMIN_SUBNET}"
    case "${code}" in
      403) bad "this client is inside ${inside} but chain-admin refused it (403): admin-only does not match .env" ;;
      302) if [[ "${loc}" == *"/outpost.goauthentik.io/"* || "${loc}" == "https://auth.${DOMAIN}/"* ]]; then
             pass "chain-admin admits this client (inside ${inside}) and forward auth redirected it to Authentik"
           else
             bad "pve.${DOMAIN} redirected to ${loc:-nowhere}, not Authentik's login. Forward auth is not in front of it"
           fi ;;
      2*)  bad "pve.${DOMAIN} answered ${code} with no login redirect: authentik is missing from chain-admin" ;;
      5*)  bad "admin-only admitted this client but forward auth failed (${code}): Traefik cannot reach Authentik" ;;
      *)   bad "pve.${DOMAIN} → ${code}: expected the forward-auth redirect (302)" ;;
    esac
    skip "chain-admin refusing the LAN, not testable from ${PI_SRC}, which is inside ${inside}. Run once from an ordinary LAN address, given make client-env's output by hand if it cannot ssh to the Pi"
  else
    outside="outside ${ADMIN_SUBNET}"
    [[ ${peer} -eq 1 ]] && outside="a WireGuard peer outside WG_ADMIN_SUBNET${WG_ADMIN_SUBNET:+ ${WG_ADMIN_SUBNET}}"
    case "${code}" in
      403) pass "chain-admin refuses this client, ${outside} (pve.${DOMAIN} → 403)" ;;
      *)   bad "chain-admin ADMITTED this client (pve.${DOMAIN} → ${code}) from ${PI_SRC}, ${outside}:"
           printf '      admin-only has been widened, or this address is inside a range it should not be\n' ;;
    esac
  fi

  # Homarr's MCP endpoints make a lasting API key from any session that
  # reaches them, so homarr-refused answers them from Traefik itself, 418, on
  # chain-internal and ahead of Homarr's route. Without it forward auth on
  # that route answers 302, and Homarr itself 201 or 400.
  url="https://mediahub.${DOMAIN}/api/mcp/oauth/register"
  out="$(http --resolve "mediahub.${DOMAIN}:443:${PI_LAN_IP}" -X POST -H 'Content-Type: application/json' \
              -d '{"redirect_uris":["https://example.invalid/cb"]}' "${url}")"; rc=$?
  read -r code _ <<<"${out}"
  case "${code}" in
    000) explain_curl "${url}" "${rc}" ;;
    418) pass "Traefik refuses Homarr's MCP endpoints at mediahub.${DOMAIN} (418), ahead of Homarr's route" ;;
    404) bad "no router matched mediahub.${DOMAIN} (404), neither homarr-refused nor Homarr's route is loaded" ;;
    403) bad "chain-internal refused this client at mediahub.${DOMAIN} (403): lan-only no longer covers ${PI_SRC:-this address}" ;;
    302) bad "mediahub.${DOMAIN} sent Homarr's MCP registration to forward auth (302): homarr-refused is not loaded, so a"
         printf "      signed-in session there reaches Homarr's MCP endpoints and can make an API key\n" ;;
    *)   bad "mediahub.${DOMAIN} answered Homarr's MCP registration ${code}, not Traefik's 418: homarr-refused is not loaded" ;;
  esac
fi

# ---------------------------------------------------------------------------
# What only the operator can see from here.
# ---------------------------------------------------------------------------
echo
if [[ "${segment}" == "the work network" ]]; then
  note "AdGuard's query log must hold none of the lookups this run just made from ${MYIP}. Look on whichever"
else
  note "in AdGuard's query log, filter to ${MYIP:-this client}: the lookups this run just made must"
  note "appear under THAT address, not the router's, not the access point's. Look on whichever"
fi
if [[ ${FAILOVER} -eq 1 ]]; then
  note "node held DNS_VIP at the time: the Pi's log, or the standby's after a takeover"
else
  note "node answered: with failover off, that is always the Pi"
fi

echo
if [[ ${#skipped[@]} -gt 0 ]]; then
  echo "${#skipped[@]} check(s) could not run on this client:"
  printf '  - %s\n' "${skipped[@]}"
fi
if [[ ${fail} -eq 0 && ${#skipped[@]} -eq 0 && -n "${segment}" ]]; then
  echo "Client check passed: this ${link} device is on ${segment}, uses AdGuard through $( ((FAILOVER)) && echo DNS_VIP || echo PI_LAN_IP), and nothing but DNS answers it."
elif [[ ${fail} -eq 0 && ${#skipped[@]} -eq 0 ]]; then
  echo "Client check passed: this ${link} device is a LAN member using AdGuard through $( ((FAILOVER)) && echo DNS_VIP || echo PI_LAN_IP), and the chain split holds."
elif [[ ${fail} -eq 0 ]]; then
  echo "No failures, but not everything could be checked from here."
else
  echo "Client check FAILED."
fi
exit "${fail}"
