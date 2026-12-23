#!/usr/bin/env bash
# Whether Unbound recurses now, asked with a name no cache holds. A public name
# answered says little: Unbound keeps an answer cache-min-ttl, 300 s, at least,
# and serves it expired for serve-expired-ttl, 3600 s, more, so a name asked in
# the last hour resolves for up to an hour after recursion stops, while every
# name not yet asked fails (docs/failure-modes.md, DNS: AdGuard and Unbound).
#
# So this asks Unbound at 172.28.1.53, past AdGuard and its *.DOMAIN rewrite,
# for a random label under DOMAIN. Only the root, DOMAIN's registry and
# DOMAIN's own nameservers see it, and qname-minimisation shows the first two
# no more than the zone. Cloudflare's nameservers deny a name of a signed zone
# with an NSEC record that spans that name alone, and of an unsigned one with
# none, so aggressive-nsec cannot answer the next label from the last one's
# denial.
#
#   recursion.sh   exit 0 for NOERROR or NXDOMAIN, else 1 with the reason:
#                  gateway-recursion.timer every five minutes, whose success
#                  feeds Uptime Kuma's push monitor (scripts/schedule.sh), and
#                  make smoke
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

command -v dig >/dev/null 2>&1 || { echo "dig is not installed, so Unbound could not be asked (apt install bind9-dnsutils)"; exit 1; }
label="$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')"
[[ "${label}" =~ ^[0-9a-f]{12}$ ]] || { echo "no random label could be read from /dev/urandom"; exit 1; }
name="probe-${label}.${DOMAIN:?DOMAIN must be set in .env}"

# Eight seconds, one try: a cold cache walks the root, the TLD and DOMAIN's
# zone with their DNSSEC keys, which takes Unbound a second or two.
out="$(dig +time=8 +tries=1 +noall +comments A "${name}" @172.28.1.53 2>&1)"
rc=$?
status="$(sed -n 's/^;; ->>HEADER<<-.* status: \([A-Z0-9]*\),.*/\1/p' <<<"${out}" | tail -n1)"
case "${status}" in
  NOERROR|NXDOMAIN)
    echo "Unbound resolved a name no cache holds: ${status}"
    exit 0 ;;
  "") said="no answer within 8 s (dig exit ${rc})" ;;
  *) said="${status}" ;;
esac
echo "Unbound gave ${said} for a name no cache holds, while names asked in the last hour still come from its cache: the WAN is down, the Pi's own route out is broken, its clock is too far wrong for DNSSEC, or gw-unbound is down (docs/failure-modes.md, DNS: AdGuard and Unbound)"
exit 1
