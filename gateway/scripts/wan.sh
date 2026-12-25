#!/usr/bin/env bash
# What WG_HOST must point at, and whether a peer away from home can reach the
# Pi through this connection at all (docs/02-networking.md, The endpoint from
# away). It changes nothing, needs no root and runs before setup as well as
# after it:
#
#   make wan                          the WAN address, the path out and WG_HOST
#   make wan ROUTER_WAN=<address>     the same, held against the WAN address
#                                     the router's own status page shows
#
# The WAN address is the one the internet sees this connection by, asked of
# four services outside, among them Cloudflare's trace, the one the DDNS
# updater reads. The first hops of the path out show a second NAT beyond the router,
# carrier-grade NAT's above all, which no forward on the router can pass.
# WG_HOST is asked of 1.1.1.1, as a peer's resolver away from home would be.
# It exits 0 when nothing here stops a peer, 1 when something does and 2
# when no service outside gave an address.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() { echo "usage: scripts/wan.sh [--router-wan <address>]" >&2; exit 2; }
router_wan=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --router-wan) router_wan="${2:-}"; [[ -n "${router_wan}" ]] || usage; shift 2 ;;
    *) usage ;;
  esac
done

[[ -r "${ROOT}/.env" ]] && load_env "${ROOT}/.env"
WG_HOST="${WG_HOST:-}"
[[ "${WG_HOST}" == wg.example.net ]] && WG_HOST=""
port="${WG_PORT:-51820}"
pi="${PI_LAN_IP:-PI_LAN_IP}"

failed=0
ok()   { printf 'OK    %s\n' "$*"; }
bad()  { printf 'FAIL  %s\n' "$*"; failed=1; }
note() { printf 'note  %s\n' "$*"; }
more() { printf '      %s\n' "$@"; }

command -v curl >/dev/null || { echo "curl is not installed: sudo apt install curl" >&2; exit 2; }

# Which of the ranges an address is in: cgnat for carrier-grade NAT's shared
# space (RFC 6598), private for RFC 1918's, and public otherwise.
kind() {
  python3 -I - "$1" <<'KIND'
import ipaddress, sys
try:
    a = ipaddress.ip_address(sys.argv[1])
except ValueError:
    print("invalid")
    raise SystemExit
if a.version != 4:
    print("invalid")
elif a in ipaddress.ip_network("100.64.0.0/10"):
    print("cgnat")
elif any(a in ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8", "169.254.0.0/16")):
    print("private")
else:
    print("public")
KIND
}

if [[ -n "${router_wan}" ]]; then
  [[ "$(kind "${router_wan}")" != invalid ]] ||
    { echo "ROUTER_WAN is '${router_wan}', not an IPv4 address as the router's status page shows it." >&2; exit 2; }
fi

declare -A said=()
for src in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com https://1.1.1.1/cdn-cgi/trace; do
  body="$(curl -4 -sS --max-time 8 "${src}" 2>/dev/null)" || continue
  if [[ "${src}" == */cdn-cgi/trace ]]; then
    addr="$(sed -n 's/^ip=//p' <<<"${body}" | tr -d '[:space:]')"
    name="Cloudflare's trace"
  else
    addr="$(tr -d '[:space:]' <<<"${body}")"
    name="${src#https://}"
    name="${name%%/*}"
  fi
  [[ "${addr}" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || continue
  said["${addr}"]+="${name}|"
done

if (( ${#said[@]} == 0 )); then
  bad "no service outside answered with an address, so this connection's WAN address is unknown: curl -4 https://api.ipify.org says why"
  exit 2
fi
wan="" best=0
for addr in "${!said[@]}"; do
  n="$(tr -cd '|' <<<"${said[${addr}]}" | wc -c)"
  (( n > best )) && { wan="${addr}"; best="${n}"; }
done
names() { sed 's/|$//; s/|/, /g; s/\(.*\), /\1 and /' <<<"$1"; }
verb=see
(( best == 1 )) && verb=sees
ok "this connection's WAN address is ${wan}, as $(names "${said[${wan}]}") ${verb} it"
if (( ${#said[@]} > 1 )); then
  others=""
  for addr in "${!said[@]}"; do
    [[ "${addr}" == "${wan}" ]] || others+="${addr} ($(names "${said[${addr}]}")), "
  done
  note "others saw ${others%, }. An address that changes from one request to the next is a connection that leaves by more than one WAN link, or carrier-grade NAT's pool"
fi

# The first three hops towards 1.1.1.1, each the router that said the packet's
# time to live ran out, the first being the router itself.
hops=()
if command -v ping >/dev/null; then
  for ttl in 1 2 3; do
    hop="$(ping -n -c 1 -W 2 -t "${ttl}" 1.1.1.1 2>/dev/null |
           sed -n 's/^From \([0-9.]*\)[ :].*[Tt]ime to live exceeded.*/\1/p' | head -n 1)"
    hops+=("${hop:-*}")
  done
fi
if (( ${#hops[@]} == 0 )); then
  note "ping is not installed, so the path out was not followed: sudo apt install iputils-ping"
else
  [[ -z "${ROUTER_IP:-}" || "${hops[0]}" == "${ROUTER_IP}" || "${hops[0]}" == "*" ]] ||
    note "the first hop out is ${hops[0]}, where ROUTER_IP is ${ROUTER_IP}: this Pi's default route leaves by another router"
  shared="" private="" answered=""
  for hop in "${hops[@]:1}"; do
    [[ "${hop}" == "*" ]] && continue
    answered+="${hop}, "
    case "$(kind "${hop}")" in
      cgnat) shared="${shared:-${hop}}" ;;
      private) private="${private:-${hop}}" ;;
    esac
  done
  path="$(printf '%s, then ' "${hops[@]}")"
  path="${path%, then }"
  if [[ -n "${shared}" ]]; then
    path_kind=cgnat
    note "the path out passes ${shared}, in 100.64.0.0/10, the range carrier-grade NAT uses (${path})"
  elif [[ -n "${private}" ]]; then
    path_kind=private
    note "the path out passes ${private}, a private address, after the router (${path}): a second router, or the ISP's own network"
  elif [[ -n "${answered}" ]]; then
    path_kind=public
    answered="$(sed 's/, $//; s/\(.*\), /\1 and /' <<<"${answered}")"
    ok "no second NAT on the path out: after the router, ${answered} (${path})"
  else
    path_kind=unknown
    note "nothing after the router answered, so the path says nothing of a second NAT (${path})"
  fi
fi

if [[ -n "${router_wan}" ]]; then
  case "$(kind "${router_wan}")" in
    cgnat)
      bad "the router's WAN address, ${router_wan}, is in 100.64.0.0/10: the ISP's carrier-grade NAT shares ${wan} among its customers, so no forward on the router reaches the Pi"
      more "Ask the ISP for a public IPv4 address, or a static one, for this service." ;;
    private)
      bad "the router's WAN address, ${router_wan}, is private: another router stands between it and the internet, a double NAT"
      more "Put that device, usually the ISP's modem, in bridge mode, so the router holds ${wan} itself." \
           "Or forward UDP ${port} on that device to ${router_wan} as well as on the router." ;;
    public)
      if [[ -n "${said[${router_wan}]:-}" ]]; then
        ok "the router holds ${router_wan} itself, so its forward of UDP ${port} reaches the Pi"
      else
        bad "the router's WAN address, ${router_wan}, is not ${wan}, the one the internet sees: the ISP translates it again, so no forward on the router reaches the Pi"
        more "Ask the ISP for a public IPv4 address that is the router's own."
      fi ;;
  esac
elif [[ "${path_kind:-unknown}" == cgnat ]]; then
  bad "this connection is almost certainly behind carrier-grade NAT, which no forward on the router passes"
  more "Compare the WAN address on the router's status page: make wan ROUTER_WAN=<that address>." \
       "If it is in 100.64.0.0/10, ask the ISP for a public IPv4 address."
elif [[ "${path_kind:-unknown}" != public ]]; then
  note "only the router's own WAN address settles whether a forward on it can reach the Pi: make wan ROUTER_WAN=<the address its status page shows>"
fi

# Whether an address is Cloudflare's, as a proxied record's is.
cloudflare() {
  local ranges
  ranges="$(curl -sS --max-time 10 https://www.cloudflare.com/ips-v4 2>/dev/null)" || return 2
  [[ -n "${ranges}" ]] || return 2
  printf '%s\n' "${ranges}" | python3 -I -c '
import ipaddress, sys
a = ipaddress.ip_address(sys.argv[1])
for line in sys.stdin:
    try:
        if line.strip() and a in ipaddress.ip_network(line.strip()):
            raise SystemExit(0)
    except ValueError:
        continue
raise SystemExit(1)
' "$1"
}

if [[ -z "${WG_HOST}" ]]; then
  note "WG_HOST is not set in .env yet: make the record below, then give its name to setup's env step"
elif ! command -v dig >/dev/null; then
  note "dig is not installed, so ${WG_HOST} was not looked up: sudo apt install bind9-dnsutils"
else
  a="$(dig +short +time=3 +tries=1 A "${WG_HOST}" @1.1.1.1 2>/dev/null | grep -E '^[0-9.]+$' | head -n 1)"
  aaaa="$(dig +short +time=3 +tries=1 AAAA "${WG_HOST}" @1.1.1.1 2>/dev/null | grep ':' | head -n 1)"
  if [[ -z "${a}" ]]; then
    bad "${WG_HOST} has no A record at 1.1.1.1, so no peer away from home can find the Pi: make the record below"
  elif [[ -n "${said[${a}]:-}" ]]; then
    ok "${WG_HOST} resolves to ${a} at 1.1.1.1, this connection's WAN address"
  elif cloudflare "${a}"; then
    bad "${WG_HOST} resolves to ${a}, a Cloudflare address: the record is proxied, and WireGuard cannot pass the proxy. Set it to DNS only, which make reload does while CF_DDNS_API_TOKEN is set"
  else
    bad "${WG_HOST} resolves to ${a} at 1.1.1.1, not this connection's WAN address, ${wan}: the record is stale, or 1.1.1.1 still holds the old answer"
  fi
  if [[ -n "${aaaa}" ]]; then
    bad "${WG_HOST} also has an AAAA record, ${aaaa}: nothing here answers over IPv6, and a peer on a network with IPv6 may dial it and never connect. Delete it"
  fi
  if [[ -n "${CF_DDNS_API_TOKEN:-}" ]]; then
    note "gw-cloudflare-ddns keeps ${WG_HOST} at the WAN address. make smoke checks its last cycle"
  fi
fi

echo
echo "What a peer away from home needs:"
cat <<NEEDS
  Cloudflare  in the zone that holds ${WG_HOST:-WG_HOST}: an A record, its name
              ${WG_HOST:-WG_HOST}, its IPv4 address ${wan}, proxy status DNS only
              (the grey cloud), TTL Auto, and no AAAA record. Where the
              address can change, the DDNS updater keeps it instead
              (docs/01-install.md, Post-install, step 6)
  Router      one forward: UDP ${port} to ${pi}, port ${port}, and nothing
              else (docs/05-router.md §3)
  A test      a phone on mobile data, its Wi-Fi off, with a client made at
              https://vpn.${DOMAIN:-<domain>}, its handshake then seconds old
              in: sudo podman exec gw-wg-easy wg show wg0 latest-handshakes
              (docs/02-networking.md, The endpoint from away)
NEEDS
exit "${failed}"
