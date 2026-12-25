#!/usr/bin/env bash
# tools/vm-env.py, the gateway's make vm-env piped into each VM's make
# env-import, on a scratch copy of the tree with tests/fixtures/gateway.env as
# the Pi's .env: what each VM is sent, a .env made at mode 600, a second run
# that changes nothing, COMPOSE_PROFILES kept once the VM has its own, the
# media VM's links following the Pi's other VMs, and
# input refused whole when it is another VM's, cut short or carries a key the
# VM does not take from the Pi. Each case states what it expects, and the run
# exits 1 if any does not hold. Run it when the tool, a Makefile's target or a
# VM's .env.example changes (the estate's AGENTS.md, section 6).
#
#   tests/vm-env.sh          needs python3 and make, and nothing else
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT
passed=0
failed=0
expect() {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    printf 'ok    %s\n' "${what}"
    passed=$((passed + 1))
  else
    printf 'FAIL  %s\n' "${what}"
    failed=$((failed + 1))
  fi
}

mkdir -p "${work}/tools" "${work}/gateway/scripts"
cp "${ROOT}"/tools/vm-env.py "${ROOT}"/tools/envfile.py "${work}/tools/"
cp "${ROOT}/gateway/Makefile" "${work}/gateway/"
cp "${ROOT}/gateway/scripts/renovate-key.sh" "${work}/gateway/scripts/"
install -m 600 "${ROOT}/tests/fixtures/gateway.env" "${work}/gateway/.env"
for vm in media apps personal renovate; do
  mkdir -p "${work}/${vm}"
  cp "${ROOT}/${vm}/.env.example" "${ROOT}/${vm}/Makefile" "${work}/${vm}/"
done

send() { (cd "${work}/gateway" && make -s vm-env VM="$1" 2>/dev/null); }
take() { (cd "${work}/$1" && make -s env-import); }
has() { grep -qx "$2" "${work}/$1/.env"; }
lacks() { ! grep -q "^$2=" "${work}/$1/.env"; }
pi() { sed -n "s/^$1=//p" "${work}/gateway/.env" | tail -n 1; }
mode() { [[ "$(stat -c %a "${work}/$1/.env")" == 600 ]]; }
refused() { ! "$@" && [[ ! -e "${work}/media/.env" ]]; }

for vm in media apps personal renovate; do
  expect "${vm}: the Pi's values arrive, into a .env made from .env.example" bash -c "$(declare -f send take); work='${work}'; send ${vm} | take ${vm}"
  expect "${vm}: its .env is at mode 600" mode "${vm}"
  expect "${vm}: a second run changes nothing" bash -c "$(declare -f send take); work='${work}'; send ${vm} | take ${vm} | grep -q 'were here already, so nothing changed\.$'"
done

expect "media: DOMAIN is the Pi's" has media "DOMAIN=$(pi DOMAIN)"
expect "media: SSO_SEED is the Pi's MEDIA_SSO_SEED" has media "SSO_SEED=$(pi MEDIA_SSO_SEED)"
expect "media: JELLYFIN_SSO_CLIENT_SECRET is the Pi's JELLYFIN_OIDC_CLIENT_SECRET" has media "JELLYFIN_SSO_CLIENT_SECRET=$(pi JELLYFIN_OIDC_CLIENT_SECRET)"
expect "media: COMPOSE_PROFILES is the Pi's MEDIA_PROFILES" has media "COMPOSE_PROFILES=$(pi MEDIA_PROFILES)"
expect "media: DNS_SERVERS is the Pi's address, with failover off" has media "DNS_SERVERS=$(pi PI_LAN_IP)"
expect "personal: SSO_SEED is the Pi's PERSONAL_SSO_SEED" has personal "SSO_SEED=$(pi PERSONAL_SSO_SEED)"
expect "personal: DAWARICH_SSO_CLIENT_SECRET is the Pi's DAWARICH_OIDC_CLIENT_SECRET" has personal "DAWARICH_SSO_CLIENT_SECRET=$(pi DAWARICH_OIDC_CLIENT_SECRET)"
expect "personal: no media secret reaches it" lacks personal JELLYFIN_SSO_CLIENT_SECRET
expect "renovate: GATEWAY_STATUS_KEY is the public half of RENOVATE_STATUS_KEY" has renovate "GATEWAY_STATUS_KEY=$(cd "${work}/gateway" && scripts/renovate-key.sh --show)"
expect "renovate: no DOMAIN, which its .env.example does not name" lacks renovate DOMAIN
expect "media: LINK_APPS is the apps VM's name and the Pi's APPS_PROFILES" has media "LINK_APPS=apps,$(pi APPS_PROFILES)"
expect "media: LINK_PERSONAL is the personal VM's name and the Pi's PERSONAL_PROFILES" has media "LINK_PERSONAL=personal,$(pi PERSONAL_PROFILES)"
expect "apps: no LINK_APPS, which its .env.example does not name" lacks apps LINK_APPS

sed -i 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=qui,music/' "${work}/media/.env"
expect "media: its own COMPOSE_PROFILES is kept, and said so" bash -c "$(declare -f send take); work='${work}'; send media | take media | grep -q '^kept COMPOSE_PROFILES'"
expect "media: COMPOSE_PROFILES is still its own" has media "COMPOSE_PROFILES=qui,music"

sed -i 's/^DNS_VIP=.*/DNS_VIP=192.168.0.53/' "${work}/gateway/.env"
sed -i 's/^VM_APPS_HOST=.*/VM_APPS_HOST=/' "${work}/gateway/.env"
expect "media: DNS_SERVERS follows DNS_VIP once failover is on" bash -c "$(declare -f send take); work='${work}'; send media | take media >/dev/null && grep -qx 'DNS_SERVERS=192.168.0.53' '${work}/media/.env'"
expect "media: LINK_APPS is emptied once the Pi routes to no apps VM" has media "LINK_APPS="

rm -f "${work:?}/media/.env"
expect "another VM's values are refused, and nothing is written" refused bash -c "$(declare -f send take); work='${work}'; send personal | take media"
expect "values cut short are refused, and nothing is written" refused bash -c "$(declare -f send take); work='${work}'; send media | head -n 4 | take media"
expect "a key the VM does not take from the Pi is refused, and nothing is written" refused bash -c "$(declare -f send take); work='${work}'; send media | sed '2i SONARR_API_KEY=x' | take media"
expect "an unknown VM is refused" bash -c "! (cd '${work}/gateway' && make -s vm-env VM=gateway 2>/dev/null)"
expect "the import refuses to run outside a VM's directory" bash -c "! (cd '${work}/gateway' && python3 -I ../tools/vm-env.py import </dev/null 2>/dev/null)"

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
(( failed == 0 ))
