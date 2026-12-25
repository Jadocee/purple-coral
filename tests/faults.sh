#!/usr/bin/env bash
# Each fault below, planted in a scratch copy, must fail its host's validate.
# A check that has stopped reading what it guards passes every good tree, so
# only a bad one shows it. Four run at a time, and the tree is not touched.
#
#   tests/faults.sh              every fault
#   tests/faults.sh media fw     those whose run or name holds one of the words
#
# A row is RUN | what is wrong | FILE | the text there | the text in its
# place, \n for a line break. A row whose text is gone from FILE fails too:
# mend the row with the change that moved it.
set -uo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

# shellcheck disable=SC2016  # the files' own ${...}, not the shell's
rows='gateway|CrowdSec lets a request by when its WAF fails|gateway/config/templates/traefik/dynamic/crowdsec.yaml.tmpl|crowdsecAppsecFailureBlock: "true"|crowdsecAppsecFailureBlock: "false"
gateway|HSTS for five minutes|gateway/config/templates/traefik/dynamic/middlewares.yaml.tmpl|stsSeconds: 31536000|stsSeconds: 300
gateway|the access log keeps every header|gateway/config/templates/traefik/traefik.yaml.tmpl|defaultMode: drop|defaultMode: keep
gateway|a passkey without its PIN|gateway/config/static/authentik/blueprints/require-mfa.yaml|webauthn_user_verification: required|webauthn_user_verification: preferred
gateway|recovery without a second factor|gateway/config/static/authentik/blueprints/recovery.yaml|not_configured_action: deny|not_configured_action: skip
gateway|ntfy open to anyone|gateway/config/templates/ntfy/server.yml.tmpl|auth-default-access: "deny-all"|auth-default-access: "read-write"
gateway|a middleware no router can find|gateway/config/templates/traefik/dynamic/middlewares.yaml.tmpl|    lan-only:|    lan-onlyx:
gateway|the DMZ firewall lets file sharing into the LAN|gateway/config/templates/nftables/gateway.nft.tmpl|ip daddr @lan_nets drop comment|ip daddr @lan_nets tcp dport 445 accept comment
gateway|a VM route without its address guard|gateway/config/templates/traefik/dynamic/media.yaml.tmpl|          - personal-vm-only\n|
apps|a firewall opening keyed on two ports|apps/config/templates/nftables/apps.nft.tmpl|    iifname "${LAN_IF}" ip saddr @ssh_from tcp dport 22|    tcp sport 4444 tcp dport 22 accept\n    iifname "${LAN_IF}" ip saddr @ssh_from tcp dport 22
apps|a health key no unit carries|apps/stacks/tools.yaml|    interval: 120s|    intervall: 120s
apps|a key given twice|apps/stacks/tools.yaml|  restart: unless-stopped\n|  restart: unless-stopped\n  restart: always\n
media|a root filesystem that can be written|media/stacks/llm.yaml|    read_only: true\n|
media|the folder of another app|media/stacks/llm.yaml|/ollama:/ollama|/sonarr:/ollama
media|a disk of the VM|media/stacks/llm.yaml|    healthcheck:|    devices: [/dev/sda]\n    healthcheck:
media|a network with a way out|media/stacks/llm.yaml|      ingress: {}|      ingress: {}\n      direct: {}
media|a service that never restarts|media/stacks/automation.yaml|  restart: unless-stopped|  restart: "no"'

work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT

plant() {
  python3 -I - "${ROOT}" "$1" "$2" "$3" <<'PY'
import difflib, sys
root, name, old, new = sys.argv[1:]
old, new = (t.replace("\\n", "\n") for t in (old, new))
text = open("%s/%s" % (root, name), encoding="utf-8").read()
if old not in text:
    sys.exit("%s no longer holds %r" % (name, old))
sys.stdout.writelines(difflib.unified_diff(text.splitlines(True), text.replace(old, new, 1).splitlines(True),
                                           "a/" + name, "b/" + name))
PY
}

wanted() {
  local word
  (( $# > 1 )) || return 0
  for word in "${@:2}"; do [[ "$1" != *"${word}"* ]] || return 0; done
  return 1
}

n=0
labels=()
while IFS='|' read -r run what file old new; do
  wanted "${run} ${what}" "$@" || continue
  labels+=("${run}: ${what}")
  {
    if plant "${file}" "${old}" "${new}" >"${work}/${n}.diff" 2>"${work}/${n}.log"; then
      "${ROOT}/tests/validate.sh" --patch "${work}/${n}.diff" "${run}" >"${work}/${n}.log" 2>&1
      echo "$?" >"${work}/${n}.rc"
    fi
  } &
  n=$((n + 1))
  (( n % 4 )) || wait
done <<<"${rows}"
wait
(( n )) || { echo "no fault's run or name holds: $*" >&2; exit 2; }

caught() { [[ "$(cat "${work}/$1.rc" 2>/dev/null)" == 1 ]] && grep -q FAIL "${work}/$1.log"; }
for (( i = 0; i < n; i++ )); do
  out="$(grep FAIL "${work}/${i}.log" || tail -n 5 "${work}/${i}.log")"
  expect "${labels[i]}" caught "${i}"
done
finish
