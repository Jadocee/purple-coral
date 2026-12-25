#!/usr/bin/env bash
# Answers one question: is anything actually using the proxy, and is the cache
# earning its disk?
#
# Squid is opt-in. A client that was never pointed at it simply does not
# appear here. A report showing no clients means the cache is doing nothing,
# which is indistinguishable from a working cache until you look.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# Root: Squid's container and its cache are root's Podman's.
require_root
load_env "${ROOT}/.env"

# Not LINES, which bash sets to the terminal's rows.
TAIL_LINES="${1:-20000}"
CONTAINER=gw-squid

pm container exists "${CONTAINER}" ||
  { echo "${CONTAINER} is not running. Start it with: sudo ../tools/stack.sh . up squid" >&2; exit 1; }

log="$(mktemp)"
raw="$(mktemp)"
served="$(mktemp)"
refused="$(mktemp)"
trap 'rm -f "${log}" "${raw}" "${served}" "${refused}"' EXIT

# The copy Squid keeps for this report (gateway.conf), not the container's log,
# where Pebble puts a timestamp and "[squid]" before every line: shifting each
# field this report reads, so a busy proxy would report no requests at all. A
# read that fails is said so, rather than reported as "nothing used the proxy".
if ! pm exec "${CONTAINER}" tail -n "${TAIL_LINES}" /var/log/squid/access-report.log > "${raw}" 2>&1; then
  echo "Could not read /var/log/squid/access-report.log inside ${CONTAINER}:" >&2
  sed 's/^/  /' "${raw}" >&2
  exit 1
fi

# Squid's native format: time elapsed client code/status bytes method url ...
awk '$4 ~ /^[A-Z_]+\/[0-9]{3}$/ && NF >= 7' "${raw}" > "${log}"

total="$(wc -l < "${log}")"
if [[ "${total}" -eq 0 ]]; then
  cat <<EMPTY
No requests in the retained log.

Nothing has used the proxy, or the container was recently recreated. Squid is
opt-in: point a client at it and check again.

  Debian/Ubuntu VMs   /etc/apt/apt.conf.d/01proxy:
                      Acquire::http::Proxy "http://${PI_LAN_IP}:3128";
  Shell               export http_proxy=http://${PI_LAN_IP}:3128
EMPTY
  exit 0
fi

echo "Squid activity over the last ${total} logged requests"
echo

# A refusal (TCP_DENIED: a source or destination Squid's rules turn away) and
# a connection Squid never handled as a request (NONE_NONE/000, closed before
# its headers, as a port probe is, or NONE_NONE/400, malformed) fetched and
# tunnelled nothing, so they are counted apart and kept out of the clients and
# origins below: a VM every request of which is refused is not using the proxy.
awk -v served="${served}" -v refused="${refused}" '
  $4 ~ /DENIED/        { print > refused; next }
  $4 ~ /^(TAG_)?NONE/  { next }
                       { print > served }
' "${log}"

awk -v total="${total}" -v refused="$(wc -l < "${refused}")" '
  { code = $4; sub("/.*", "", code); bytes = $5 + 0; method = $6
    if (method == "CONNECT") { tunnel++; tunnel_bytes += bytes; next }
    plain++; plain_bytes += bytes
    if (code ~ /HIT|UNMODIFIED/) { hit++; hit_bytes += bytes }
  }
  END {
    printf "  HTTPS tunnels (CONNECT)   %8d requests, %9.1f MB, never cacheable\n",
           tunnel, tunnel_bytes / 1048576
    printf "  Plain HTTP                %8d requests, %9.1f MB\n",
           plain, plain_bytes / 1048576
    if (plain > 0) {
      printf "    served from cache       %8d requests (%.1f%%), %9.1f MB (%.1f%% of bytes)\n",
             hit, 100 * hit / plain, hit_bytes / 1048576,
             (plain_bytes > 0 ? 100 * hit_bytes / plain_bytes : 0)
      printf "    fetched from upstream   %8d requests\n", plain - hit
    }
    printf "  Refused by Squid (DENIED) %8d requests: nothing fetched\n", refused
    printf "  Never a request (NONE)    %8d connections: closed early or malformed\n",
           total - refused - tunnel - plain
  }
' "${served}"

echo
echo "Clients using the proxy:"
awk '{ req[$3]++; bytes[$3] += $5 }
     END { for (c in req) printf "  %-18s %7d requests, %8.1f MB\n", c, req[c], bytes[c] / 1048576 }' \
  "${served}" | sort -k2 -rn

if [[ -s "${refused}" ]]; then
  echo
  echo "Sources Squid refused (a VM here is pointed at the proxy and turned away):"
  awk '{ req[$3]++; split($7, u, "/"); dest[$3] = ($6 == "CONNECT" ? $7 : u[3]) }
       END { for (c in req) printf "  %-18s %7d requests, the last to %s\n", c, req[c], dest[c] }' \
    "${refused}" | sort -k2 -rn
fi

echo
echo "Most-requested plain-HTTP origins (the only traffic a cache can help):"
awk '$6 != "CONNECT" { split($7, u, "/"); host = u[3]; req[host]++; bytes[host] += $5 }
     END { for (h in req) printf "  %-44s %6d requests, %8.1f MB\n", h, req[h], bytes[h] / 1048576 }' \
  "${served}" | sort -k2 -rn | head -n 12

echo
echo "Cache on disk (limit ${SQUID_CACHE_MB} MB, largest cacheable object ${SQUID_MAX_OBJECT_MB} MB):"
# The image is chiselled and carries no du, so the volume is measured from a
# throwaway container instead: read-only, and with no network.
if usage="$(pm run --rm --network none -v gw_squid_cache:/cache:ro "${HELPER_IMAGE}" du -sh /cache 2>/dev/null)"; then
  printf '  %s\n' "${usage}"
else
  echo "  (could not read the cache volume)"
fi

cat <<'NOTE'

Reading this: a low hit rate with mostly CONNECT traffic is the expected
result, not a fault. HTTPS cannot be cached without intercepting TLS, which
this deployment deliberately does not do. The cache earns its place on plain
HTTP (Debian, Ubuntu and Proxmox repositories), so the number that matters is
the plain-HTTP hit rate, and whether your VMs appear in the client list at all,
not among the sources Squid refused.
NOTE
