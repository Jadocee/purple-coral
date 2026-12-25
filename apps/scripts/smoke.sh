#!/usr/bin/env bash
# Proves the running stack works and does not leak, from the VM itself.
#
# Each "must not reach" probe is paired with a "must reach" control run the
# same way: a probe container that could reach nothing at all would otherwise
# pass every negative test and prove nothing. A check that could not run says
# so and counts as a failure, never as a pass. One line is neither: with
# BACKUP_OFFBOX_REMOTE empty, a note says that every archive stays on this
# host, which is the operator's decision to make, not a fault.
#
# What it cannot see from here: that a LAN host other than the Pi is refused
# at the published ports. The VM is the destination, and its own connections
# reach them through loopback's accept, never the Pi's. docs/04-security.md
# has that check, to run from a LAN client.
#
# The stack runs rootless, as the account PUID names: its probes run in that
# account's Podman, on its networks, inside its network namespace, and what
# they reach crosses both the namespace's table and this VM's own.
#
# The media VM's smoke test without its tunnel, its namespace and its media
# apps. What this stack adds is lateral: no container here has any business
# with another, so a probe on each network must open none of them, by its
# address or through a published port, and direct egress must be the web and
# nothing else. No secret is put on a command line: the one this reads,
# SEARXNG_SECRET, reaches python on its standard input, as an argument is in
# a /proc cmdline every local account can read.
set -uo pipefail
# Bash goes on from a child that takes Ctrl-C and exits by itself, as podman
# exec does, and would read it as a failed check.
trap 'exit 130' INT

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"
cd "${ROOT}" || exit 1
# Every request below is to this VM, the Pi or the internet by address, and
# means to arrive directly: a proxy in the caller's environment. The Pi's
# Squid, say, set for apt. Would answer in their place.
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY

fail=0
pass() { printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }

# Named in no stack file, so check-tags.sh reads its pin from this line. A
# probe joins the stack's own bridges, so it holds no more than the stack's
# containers do: no capability, NET_RAW included. It is pulled into the
# account's images at its first run.
PROBE=docker.io/library/alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e
# Cloudflare's trace echoes the caller's address as "ip=...". Reached by
# address, so no resolver is involved in the answer. 1.1.1.1 is also a
# resolver, answering DNS over UDP and TCP to anyone, which makes it the
# canary for every port but the web's. Overridable only to test this script
# against a stand-in internet.
TRACE="${SMOKE_TRACE_URL:-https://1.1.1.1/cdn-cgi/trace}"
probe_out() { pm run --rm --cap-drop ALL --network "$1" "${PROBE}" sh -c "$2" 2>/dev/null; }
# A probe that must fail prints its command's status from inside the container,
# so a container that never started (a missing network, say) is not read as a
# block.
no_egress() {
  local rc
  rc="$(pm run --rm --cap-drop ALL --network "$1" "${PROBE}" sh -c "wget -q -T 8 -O /dev/null ${TRACE} >/dev/null 2>&1; echo \$?" 2>/dev/null | tail -n 1)"
  case "${rc}" in
    0) bad "$2" ;;
    [1-9]*) pass "$3" ;;
    *) bad "no probe ran on $1, so whether it has egress is unverified" ;;
  esac
}
trace_ip() { sed -n 's/^ip=//p'; }

# Tries every target at once from one probe on network $1, and prints each
# with its status from inside the container: "HOST:PORT rc" for a TCP
# connection, "dns:NAME rc" for a lookup through the container's own
# resolver, "dns:NAME@SERVER rc" for one sent to SERVER directly. A target
# missing from the output had no probe, which is never read as refused.
# First in the output is the probe's connection to a listener of its own, on
# its loopback: busybox's nc answers an option it does not know with its
# usage and status 1, as it answers a refused connection, so a refusal counts
# only from a probe whose nc was seen to connect.
SELF_PORT=18099
probe_each() {
  local net="$1"
  shift
  # shellcheck disable=SC2016  # the probe's own shell expands these
  pm run --rm --cap-drop ALL --network "${net}" "${PROBE}" sh -c '
    port="$1"; shift
    nc -l -p "${port}" >/dev/null 2>&1 &
    listener=$!
    sleep 1
    pids=""
    for t in "127.0.0.1:${port}" "$@"; do
      ( case "${t}" in
          dns:*@*) n="${t#dns:}"; timeout 10 nslookup "${n%@*}" "${n#*@}" ;;
          dns:*) timeout 10 nslookup "${t#dns:}" ;;
          *) nc -z -w 5 "${t%:*}" "${t##*:}" ;;
        esac >/dev/null 2>&1
        echo "${t} $?" ) &
      pids="${pids} $!"
    done
    wait ${pids}
    kill "${listener}" 2>/dev/null' sh "${SELF_PORT}" "$@" 2>/dev/null
}
rc_of() { awk -v t="$1" '$1 == t { print $2; exit }' <<<"$2"; }
host_connect() { timeout 6 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null; echo $?; }
# The same, from inside the account's network namespace, where the stack's
# bridges are, so a container's own address answers there as it would not on
# the VM.
netns_connect() {
  pm unshare --rootless-netns timeout 6 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null
  echo $?
}

# --- containers -------------------------------------------------------------
# Each service COMPOSE_PROFILES enables, as the stacks resolve it: its
# container, the port and path its healthcheck asks, where that port is
# published, and the tree it keeps in CONFIG_ROOT. The gateway's routes and
# Uptime Kuma ask the published port at that same path (validate.sh holds the
# healthcheck to it), so what is asked below is what the stack files say.
mapfile -t rows < <(python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --format json 2>/dev/null | python3 -c '
import json, os, re, sys
model = json.load(sys.stdin)
root = os.path.normpath(os.environ.get("CONFIG_ROOT") or "/nonexistent")
health = re.compile(r"(https?)://(?:localhost|127\.0\.0\.1):(\d+)(/[^\s\x27\"|]*)")
for name, s in sorted(model.get("services", {}).items()):
    test = (s.get("healthcheck") or {}).get("test") or []
    found = health.search(" ".join(map(str, test)) if isinstance(test, list) else str(test))
    scheme, target, path = found.groups() if found else ("", "", "")
    published = next((str(p.get("published")) for p in s.get("ports") or []
                      if str(p.get("target")) == target), "")
    state = next(((v["source"], v.get("target") or "") for v in s.get("volumes") or []
                  if v.get("type") == "bind" and os.path.normpath(v.get("source") or "").startswith(root + os.sep)),
                 ("", ""))
    print("|".join((name, s.get("container_name") or "", target, published, scheme + path, *state)))
' 2>/dev/null)
if (( ${#rows[@]} == 0 )); then
  bad "the stacks' model lists no services: the checks below did not run"
  exit 1
fi
services=()
declare -A ctr port published hpath state_src state_dst
for row in "${rows[@]}"; do
  IFS='|' read -r svc c p pub hp src dst <<<"${row}"
  services+=("${svc}")
  ctr["${svc}"]="${c}" port["${svc}"]="${p}" published["${svc}"]="${pub}" hpath["${svc}"]="${hp}"
  state_src["${svc}"]="${src}" state_dst["${svc}"]="${dst}"
done

for svc in "${services[@]}"; do
  name="${ctr[${svc}]}"
  if [[ -z "${name}" ]]; then
    bad "service ${svc} has no container_name, so nothing here can find its container: make validate"
    continue
  fi
  state="$(pm inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${name}" 2>/dev/null)"
  # systemd restarts a unit whose container exits (Restart=always), each time
  # a container of its own, so a crash loop slow enough reads as running, and
  # mostly as healthy. NRestarts counts systemd's own restarts. Any other
  # start, by hand, by make up or at boot, sets it back to 0.
  restarts="$(pm_ctl show -p NRestarts --value "${name}.service" 2>/dev/null)"
  started="$(pm inspect -f '{{.State.StartedAt.Unix}}' "${name}" 2>/dev/null)"
  if [[ "${state}" == running* ]] && (( ${restarts:-0} > 0 )) && [[ "${started}" =~ ^[0-9]+$ ]] \
     && (( $(date +%s) - started < 300 )); then
    bad "${name} exited and was restarted within five minutes (restart count ${restarts}): ../tools/stack.sh . logs ${svc}"
    continue
  fi
  # Every service here has a healthcheck (validate.sh), and the checks below
  # ask the same port: one running without has been made from something else.
  case "${state}" in
    "running healthy") pass "${name} is running and healthy" ;;
    "running none") bad "${name} is running with no healthcheck, which its stack file gives it: make up" ;;
    "running starting") bad "${name} is running but not yet healthy: run this again once it has settled" ;;
    "running unhealthy") bad "${name} is running but unhealthy: ../tools/stack.sh . logs ${svc}" ;;
    "") bad "${name} does not exist: make up" ;;
    *) bad "${name} is ${state%% *}: ../tools/stack.sh . logs ${svc}" ;;
  esac
done

# --- the networks -------------------------------------------------------------
# Each as scripts/lib.sh declares it, in the account's Podman. host-prep.sh
# made it so, but a network recreated by hand since carries Podman's own
# podman<n>, which the namespace's table drops whole, or a route out where
# lib.sh declares none.
declare -A bridge_of
for entry in "${APPS_NETWORKS[@]}"; do
  IFS='|' read -r net _ _ internal bridge _ <<<"${entry}"
  bridge_of["${net}"]="${bridge}"
  have="$(pm network inspect -f '{{.NetworkInterface}}|{{.Internal}}' "${net}" 2>/dev/null)"
  IFS='|' read -r have_bridge have_internal <<<"${have}"
  if [[ -z "${have}" ]]; then
    bad "network ${net} does not exist in the account's Podman: sudo ./scripts/host-prep.sh"
  elif [[ "${have_bridge}" != "${bridge}" ]]; then
    bad "${net} is on bridge '${have_bridge:-<none>}', not ${bridge}: the namespace's table drops every packet on a bridge it does not name. sudo ./scripts/host-prep.sh says how to recreate it"
  elif [[ "${have_internal}" != "${internal}" ]]; then
    bad "${net} is $([[ "${have_internal}" == true ]] && echo internal || echo routed), where scripts/lib.sh declares it $([[ "${internal}" == true ]] && echo internal || echo routed): sudo ./scripts/host-prep.sh says how to recreate it"
  else
    pass "${net} is on ${bridge}, $([[ "${internal}" == true ]] && echo "internal, with no route out" || echo "routed")"
  fi
done
# A packet between two ports of one bridge is switched, never routed, and
# meets the namespace's forward hook, where its drops within a bridge are,
# only through br_netfilter.
case "$(pm unshare --rootless-netns cat /proc/sys/net/bridge/bridge-nf-call-iptables 2>/dev/null)" in
  1) pass "traffic within a bridge passes through the namespace's table (net.bridge.bridge-nf-call-iptables is 1 there)" ;;
  "") bad "br_netfilter is not loaded in the account's namespace, so traffic between two containers on one bridge meets no table: sudo ./scripts/host-prep.sh" ;;
  *) bad "net.bridge.bridge-nf-call-iptables is not 1 in the account's namespace, so traffic between two containers on one bridge meets no table" ;;
esac

# --- egress and lateral reach, network by network ---------------------------
# What each declared network may reach beyond the VM, as the firewall templates
# give it, by the network's name less its apps_ prefix: the key the stack
# files know it by. APPS_NETWORKS declares the networks and this says what
# each is held to, so one added there without a class here fails below
# rather than going unprobed. validate.sh reads EGRESS from its declare line,
# which stays one line, and walks the rendered firewall against the same
# classes.
#   web   the internet's tcp 80 and 443 and udp 443, and DNS through
#         DNS_SERVERS alone. Nothing at home
#   none  nothing beyond the VM
declare -A EGRESS=([direct]=web [ingress]=none)

trace_hostport="${TRACE#*://}"
trace_hostport="${trace_hostport%%/*}"
trace_host="${trace_hostport%:*}"
if [[ "${trace_hostport}" == *:* ]]; then
  trace_port="${trace_hostport##*:}"
elif [[ "${TRACE}" == https:* ]]; then
  trace_port=443
else
  trace_port=80
fi
IFS=',' read -r -a resolvers <<<"${DNS_SERVERS// /}"

# Every running container of the stack, at its address on each declared
# network and the port its healthcheck asks, and each port published on
# VM_APPS_HOST, through which a container would be relayed to another as the
# Pi is. A probe on any network must open none of them. Each is first opened
# from where it answers: a container's address from inside the account's
# namespace, whose own connections are never forwarded, and a published port
# from this host. A target that does not answer there would be refused
# anywhere, and proves nothing.
declare -A what kind via
for svc in "${services[@]}"; do
  [[ -n "${ctr[${svc}]}" && -n "${port[${svc}]}" ]] || continue
  hp="${VM_APPS_HOST}:${published[${svc}]}"
  # A container that is not running has no address.
  while read -r n a; do
    [[ -n "${n}" && "${a}" =~ ^[0-9]+(\.[0-9]+){3}$ && -n "${bridge_of[${n}]:-}" ]] || continue
    what["${a}:${port[${svc}]}"]="${svc} on ${n}"
    kind["${a}:${port[${svc}]}"]="${n}"
    via["${hp}"]="${n}"
  done < <(pm inspect -f '{{range $n, $e := .NetworkSettings.Networks}}{{$n}} {{$e.IPAddress}}{{"\n"}}{{end}}' "${ctr[${svc}]}" 2>/dev/null)
  if [[ -n "${published[${svc}]}" ]]; then
    what["${hp}"]="${svc}'s published port"
    kind["${hp}"]=hairpin
  fi
done
for t in "${!what[@]}"; do
  if [[ "${kind[${t}]}" == hairpin ]]; then
    rc="$(host_connect "${t%:*}" "${t##*:}")" where="this host"
  else
    rc="$(netns_connect "${t%:*}" "${t##*:}")" where="the account's namespace"
  fi
  if [[ "${rc}" != 0 ]]; then
    bad "${what[${t}]} does not answer ${where} at ${t}, so whether a container is refused it is unverified"
    unset 'what[$t]'
  fi
done
lateral=("${!what[@]}")

# Web networks first: what they reach is the control for what the others
# must not.
nets=()
for entry in "${APPS_NETWORKS[@]}"; do
  IFS='|' read -r net _ <<<"${entry}"
  [[ "${EGRESS[${net#*_}]:-}" == web ]] && nets=("${net}" "${nets[@]}") || nets+=("${net}")
done

# The probes' control for every network without egress: a probe on a web
# network reaches the internet, the same way theirs must not.
direct_ip=""
for net in "${nets[@]}"; do
  [[ "${EGRESS[${net#*_}]:-}" == web && -z "${direct_ip}" ]] || continue
  direct_ip="$(probe_out "${net}" "wget -q -T 10 -O - ${TRACE}" | trace_ip)"
  if [[ -z "${direct_ip}" ]]; then
    bad "a probe on ${net} could not reach ${TRACE}, so every egress test below lacks its control"
  else
    pass "${net} reaches the internet (${direct_ip}): the probes' control"
  fi
done

# Each address that a probe must not open, opened from this host first,
# which Proxmox lets reach the Pi's 443, the resolvers' 53 and the whole
# internet: a Pi or a resolver that is down, or a router or provider that
# refuses the home 1.1.1.1's 53, refuses every probe too, and proves
# nothing. A lookup sent to 1.1.1.1 is held to its 53 answering here, and
# one through DNS_SERVERS to a web network resolving the same name. The
# Pi's 80 has no control here, as Proxmox refuses it this host. Its refusal
# is held to the Pi's 443 answering.
declare -A answered=([dns:one.one.one.one]=none)
for t in "${PI_LAN_IP}:443" "${resolvers[@]/%/:53}" "${trace_host}:53"; do
  answered["${t}"]="$(host_connect "${t%:*}" "${t##*:}")"
done
answered["dns:one.one.one.one@${trace_host}"]="${answered[${trace_host}:53]}"

for net in "${nets[@]}"; do
  class="${EGRESS[${net#*_}]:-}"
  # Each "must open" with its "must not", run from the same probe.
  opens=() refuses=()
  case "${class}" in
    web)
      # 1.1.1.1 answers on 53 as on 443, and Proxmox grants this VM the whole
      # public internet, so only this VM's firewall can refuse the one and
      # open the other. Proxmox grants the Pi's 443 as well (lib.sh,
      # proxmox_firewall), so a refusal there, on the web's own port, is
      # this VM's firewall too: its private set, ahead of the web's accept.
      # The Pi's 80, which the Pi answers every LAN host, Proxmox refuses
      # the VM itself.
      opens=("${trace_host}:${trace_port}" "dns:one.one.one.one")
      refuses=("${trace_host}:53" "dns:one.one.one.one@${trace_host}" "${PI_LAN_IP}:443" "${PI_LAN_IP}:80") ;;
    none)
      refuses=("${PI_LAN_IP}:443" "${PI_LAN_IP}:80" "dns:one.one.one.one")
      for r in "${resolvers[@]}"; do refuses+=("${r}:53"); done ;;
    *)
      bad "smoke.sh gives ${net} no egress class, so what it reaches was not checked: add it to EGRESS" ;;
  esac
  if [[ "${class}" == none ]]; then
    if [[ -z "${direct_ip}" ]]; then
      bad "whether ${net} has egress is unverified: no probe reached the internet to show the test could pass"
    else
      no_egress "${net}" "${net} reached the internet" "${net} has no egress"
    fi
  fi
  out="$(probe_each "${net}" "${opens[@]}" "${refuses[@]}" "${lateral[@]}")"
  self="$(rc_of "127.0.0.1:${SELF_PORT}" "${out}")"
  if [[ -z "${out}" ]]; then
    bad "no probe ran on ${net}, so nothing it reaches or is refused is verified: podman run ${PROBE}, as the account"
    continue
  elif [[ "${self}" != 0 ]]; then
    bad "a probe on ${net} could not open a connection to itself (status '${self:-none}'), so no refusal on ${net} is verified"
    continue
  fi
  missing=() wrong=()
  for t in "${opens[@]}"; do
    rc="$(rc_of "${t}" "${out}")"
    [[ -n "${rc}" ]] || { missing+=("${t}"); continue; }
    [[ "${rc}" == 0 ]] || wrong+=("${t}")
  done
  for t in "${wrong[@]}"; do
    case "${t}" in
      dns:*) bad "${net} cannot resolve through ${DNS_SERVERS}: the check that it asks no other resolver has no control" ;;
      *) bad "a probe on ${net} could not open ${t}, where ${TRACE} is served: the port checks on ${net} have no control" ;;
    esac
  done
  [[ "${class}" == web && "$(rc_of dns:one.one.one.one "${out}")" == 0 ]] && answered[dns:one.one.one.one]=0
  leaks=() unverified=()
  for t in "${refuses[@]}"; do
    rc="$(rc_of "${t}" "${out}")"
    [[ -n "${rc}" ]] || { missing+=("${t}"); continue; }
    if [[ "${rc}" == 0 ]]; then
      leaks+=("${t}")
    elif [[ "${answered[${t}]-0}" != 0 ]]; then
      unverified+=("${t}")
    fi
  done
  for t in "${unverified[@]}"; do
    case "${t}" in
      dns:*@*) bad "this VM could not open ${t#*@}:53 itself, so whether ${net} has no answer from it is unverified" ;;
      dns:*) bad "no network here resolved a name through ${DNS_SERVERS}, so whether ${net} resolves none is unverified" ;;
      *) bad "this VM could not open ${t} itself, so whether ${net} is refused it is unverified" ;;
    esac
  done
  for t in "${leaks[@]}"; do
    case "${class}:${t}" in
      web:dns:*) bad "a probe on ${net} had an answer from ${t#*@} directly: DNS leaves by other resolvers than ${DNS_SERVERS}" ;;
      web:"${PI_LAN_IP}":*) bad "a probe on ${net} opened ${t}: direct egress reaches the LAN" ;;
      web:*) bad "a probe on ${net} opened ${t}: direct egress is wider than the web (tcp 80 and 443, udp 443)" ;;
      none:dns:*) bad "a probe on ${net} resolved a name: ${net} reaches DNS_SERVERS" ;;
      *) bad "a probe on ${net} opened ${t}: ${net} reaches the LAN" ;;
    esac
  done
  if (( ${#wrong[@]} + ${#leaks[@]} + ${#unverified[@]} == 0 )); then
    case "${class}" in
      web) pass "${net} reaches the web and no further: ${trace_host} answers it on ${trace_port} and not on 53, it resolves through DNS_SERVERS and through no other resolver, and it opens neither the Pi's 443 nor its 80" ;;
      none) pass "${net} reaches nothing at home: the Pi's 443 and 80 and DNS_SERVERS refuse it, and it resolves no name" ;;
    esac
  fi

  opened=0
  for t in "${lateral[@]}"; do
    rc="$(rc_of "${t}" "${out}")"
    [[ -n "${rc}" ]] || { missing+=("${t}"); continue; }
    [[ "${rc}" == 0 ]] || continue
    opened=$((opened + 1))
    # What each lock is: within a network and across two, the namespace's
    # table refuses a container's address. A published port is the account's
    # relay on the VM, which a probe asks for at the namespace's own copy of
    # VM_APPS_HOST, where nothing listens, and which the VM's own table
    # refuses the account as a private address besides.
    case "${kind[${t}]}:${via[${t}]:-}" in
      hairpin:*) bad "a probe on ${net} opened ${what[${t}]} at ${t}: a published port leads back into the stack, as the VM's table no longer refuses the account a private address" ;;
      "${net}":*) bad "a probe on ${net} opened ${what[${t}]} at ${t}: containers on ${net} reach each other. The namespace's drop within ${bridge_of[${net}]} is missing, or br_netfilter is off there" ;;
      *) bad "a probe on ${net} opened ${what[${t}]} at ${t}: containers reach across networks. The namespace's drop from ${bridge_of[${net}]} to ${bridge_of[${kind[${t}]}]} is missing" ;;
    esac
  done
  if (( ${#lateral[@]} == 0 )); then
    bad "no container of the stack answered this host, so whether one on ${net} reaches another is unverified"
  elif (( opened == 0 )); then
    hairpins=0
    for t in "${lateral[@]}"; do [[ "${kind[${t}]}" == hairpin ]] && hairpins=$((hairpins + 1)); done
    pass "a container on ${net} reaches no other: $(( ${#lateral[@]} - hairpins )) container addresses and ${hairpins} published ports refused it"
  fi
  (( ${#missing[@]} == 0 )) ||
    bad "no probe on ${net} reported ${missing[*]}, so whether ${net} reaches them is unverified"
done

# --- each service, on its published port -------------------------------------
# The port and path its healthcheck asks, at the address the gateway reaches
# it on: what Traefik's route and Uptime Kuma's monitor ask, through the
# redirects they follow. From this host the request arrives through
# loopback's accept, so the firewall's accept for the Pi is not what admits
# it.
for svc in "${services[@]}"; do
  if [[ -z "${published[${svc}]}" ]]; then
    bad "${svc}'s healthcheck asks no port it publishes, so neither this test nor the gateway's monitor has a path to ask: make validate"
    continue
  fi
  # The Omada controller answers HTTPS alone, over its own certificate, as
  # Traefik's insecure transport to it accepts.
  scheme="${hpath[${svc}]%%/*}"
  url="${scheme}://${VM_APPS_HOST}:${published[${svc}]}/${hpath[${svc}]#*/}"
  code="$(curl -s -k -L --max-redirs 5 -o /dev/null -w '%{http_code}' -m 10 "${url}")"
  if [[ "${code}" == 2?? ]]; then
    pass "${svc} answers ${url} (${code}), as the gateway asks it"
  else
    bad "${svc} answered ${url} with ${code}: ../tools/stack.sh . logs ${svc} says why"
  fi
done

# The Omada controller's wizard makes its first account, and until someone
# finishes it, whoever reaches 8043 first does. Only the gateway's admins and
# the Omada devices can, so this asks that one of them finish it. Its own
# automatic backups are what backup.sh archives of it: none yet means the
# controller's configuration is in no archive at all.
if profile_on omada; then
  configured="$(curl -s -k -m 10 "https://${VM_APPS_HOST}:8043/api/info" |
    python3 -c 'import json, sys; print(json.load(sys.stdin)["result"]["configured"])' 2>/dev/null)"
  case "${configured}" in
    True) pass "the Omada controller's wizard is finished" ;;
    False) bad "the Omada controller's wizard is not finished: open https://omada.${DOMAIN}/ and finish it (docs/03-services.md)" ;;
    *) bad "the Omada controller's /api/info did not say whether its wizard is finished" ;;
  esac
  if compgen -G "${CONFIG_ROOT}/omada/data/autobackup/*" >/dev/null; then
    pass "the Omada controller keeps automatic backups for backup.sh to archive"
  else
    bad "the Omada controller has made no automatic backup, so no archive holds its configuration: turn on its Backup Schedule (docs/03-services.md)"
  fi
fi

# Each tree in CONFIG_ROOT belongs to PUID:PGID, the account every service
# with state runs as (stacks/extras.yaml), and a restore gives it back to
# that account. A tree left another owner's: a restore stopped part-way, a
# copy made by hand as root: passes every healthcheck, which writes nothing,
# and fails the first paste or conversion. Asked from inside, as the
# service's own account, and over every file from here.
for svc in "${services[@]}"; do
  src="${state_src[${svc}]}" dst="${state_dst[${svc}]}"
  [[ -n "${src}" && -n "${ctr[${svc}]}" ]] || continue
  # shellcheck disable=SC2016  # the container's shell expands $1
  writable="$(pm exec "${ctr[${svc}]}" sh -c 'test -w "$1" && echo yes || echo no' sh "${dst}" 2>/dev/null)"
  stranger="$(find "${src}" \( ! -user "${PUID}" -o ! -group "${PGID}" \) -print -quit 2>/dev/null)"
  if [[ -z "${writable}" ]]; then
    bad "could not look inside ${ctr[${svc}]}, so whether ${svc} can write ${src} is unverified"
  elif [[ "${writable}" != yes ]]; then
    bad "${svc} cannot write ${dst} (${src}) as its own account: sudo chown -R ${PUID}:${PGID} ${src}"
  elif [[ -n "${stranger}" ]]; then
    bad "${src} holds ${stranger}, which is not ${PUID}:${PGID}'s, so ${svc} may fail to change it. sudo chown -R ${PUID}:${PGID} ${src}"
  else
    pass "${svc} writes ${src}, all of it ${PUID}:${PGID}'s"
  fi
done

# SearXNG. A search through one engine, Wikipedia, so that a daily test sends
# one query to one site: its page is read for structure alone, the results
# container and list that the front page and an empty search lack. Offline,
# or with the engine refusing this address, the list is empty, which SearXNG
# says on that same page. Asked with curl's own User-Agent, which SearXNG's
# limiter, were it on, answers 429.
if [[ -n "${published[searxng]:-}" ]]; then
  sx="http://${VM_APPS_HOST}:${published[searxng]}"
  page="$(curl -s -m 30 -w '\n%{http_code}' "${sx}/search?q=selfhost&engines=wikipedia")"
  code="${page##*$'\n'}"
  if [[ "${code}" == 200 && "${page}" == *'id="results"'* && "${page}" == *'id="urls"'* ]]; then
    pass "SearXNG answers a search with its results page, $(grep -o '<article class="result ' <<<"${page}" | wc -l) results from Wikipedia"
  elif [[ "${code}" == 429 ]]; then
    bad "SearXNG answered a search 429: its limiter is on, refusing anything but a browser and counting the whole household as one client, the Pi"
  elif [[ "${code}" == 200 ]]; then
    bad "SearXNG answered a search 200, but not with its results page"
  else
    bad "SearXNG answered a search with ${code}"
  fi
  # /config reports the limiter as installed (limiter.is_installed() in
  # webapp.py at 2026.12.23-bb5d8579f), whatever settings.yml or
  # SEARXNG_LIMITER asked for: without a Valkey it installs nothing. The
  # limiter refuses /config itself to curl, which says the same. /healthz,
  # which the gateway asks, it never refuses. What it does refuse is anything
  # but a browser, and with nothing here telling it the Pi is a proxy it
  # counts every member as the Pi.
  config="$(curl -s -m 10 -w '\n%{http_code}' "${sx}/config")"
  if [[ "${config##*$'\n'}" == 429 ]]; then
    limiter=True
  else
    limiter="$(python3 -c 'import json, sys; print(json.load(sys.stdin)["limiter"]["enabled"])' \
      <<<"${config%$'\n'*}" 2>/dev/null)"
  fi
  case "${limiter}" in
    False) pass "SearXNG's limiter is off, so nothing behind the gateway's sign-in is turned away for how it asks" ;;
    True) bad "SearXNG's limiter is on, refusing anything but a browser and counting the whole household as one client: settings.yml's server.limiter must be false" ;;
    *) bad "SearXNG's /config did not say whether its limiter is on" ;;
  esac
  # The key SearXNG signs its image proxy's links with. It refuses upstream's
  # published default, ultrasecretkey, at start, but only outside debug mode
  # (init() in webapp.py at 2026.12.23-bb5d8579f), and a container not
  # recreated since .env changed keeps the key it started with. Its settings
  # loader, run beside granian in the same virtual environment (entrypoint.sh
  # at the same tag), and python here each sign a fresh nonce: equal
  # signatures are the same key, and neither key is printed or passed as an
  # argument.
  nonce="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  theirs="$(pm exec -w /usr/local/searxng "${ctr[searxng]}" /usr/local/searxng/.venv/bin/python3 -c '
import hashlib, hmac, sys
from searx import settings
print(hmac.new(settings["server"]["secret_key"].encode(), sys.argv[1].encode(), hashlib.sha256).hexdigest())' "${nonce}" 2>/dev/null | tail -n 1)"
  read -r ours default < <(python3 -c '
import hashlib, hmac, sys
key = sys.stdin.readline().rstrip("\n")
print(*(hmac.new(k.encode(), sys.argv[1].encode(), hashlib.sha256).hexdigest() for k in (key, "ultrasecretkey")))' \
    "${nonce}" <<<"${SEARXNG_SECRET:-}")
  if [[ ! "${theirs}" =~ ^[0-9a-f]{64}$ ]]; then
    bad "could not read the key SearXNG signs with, so whether it is upstream's published default is unverified"
  elif [[ "${theirs}" == "${default}" ]]; then
    bad "SearXNG signs with ultrasecretkey, upstream's published default: anyone can sign links for its image proxy"
  elif [[ "${theirs}" == "${ours}" ]]; then
    pass "SearXNG signs with SEARXNG_SECRET from .env, not upstream's published default"
  else
    bad "SearXNG signs with a key other than .env's SEARXNG_SECRET: it was not recreated after .env changed. make up"
  fi
  # Its tracker remover's rules come from GitHub and ClearURLs, not jsDelivr
  # (images/searxng), and no engine whose data jsDelivr serves is loaded.
  sx_rules="$(pm exec "${ctr[searxng]}" grep -c 'cdn\.jsdelivr\.net' /usr/local/searxng/searx/data/tracker_patterns.py 2>/dev/null)"
  sx_engines="$(pm exec -w /usr/local/searxng "${ctr[searxng]}" /usr/local/searxng/.venv/bin/python3 -c '
from searx import settings
print(sum(e.get("name") in ("devicons", "lucide", "selfhst icons") for e in settings["engines"]))' 2>/dev/null | tail -n 1)"
  if [[ "${sx_rules}" != 0 ]]; then
    bad "SearXNG asks jsDelivr for its tracker rules: it runs an image not built from images/searxng: make build, then make up"
  elif [[ "${sx_engines}" != 0 ]]; then
    bad "SearXNG loads ${sx_engines:-an unknown number of} engines whose data jsDelivr serves: its settings.yml is not this repository's"
  else
    pass "SearXNG asks GitHub and ClearURLs, not jsDelivr, for its tracker rules, and loads no engine whose data jsDelivr serves"
  fi
fi

# PrivateBin passes over a configuration file it cannot read without a word
# and runs on its defaults (lib/Configuration.php at 2.1.1, is_readable),
# which key the ten-second limit between pastes on the connection's address,
# the Pi's: one limit for the whole household. Its page answers either way.
if [[ -n "${ctr[privatebin]:-}" ]]; then
  readable="$(pm exec "${ctr[privatebin]}" sh -c 'test -r /srv/cfg/conf.php && echo yes || echo no' 2>/dev/null)"
  case "${readable}" in
    yes) pass "PrivateBin reads config/static/privatebin/conf.php, so the limit between pastes is each member's" ;;
    no) bad "PrivateBin cannot read config/static/privatebin/conf.php and runs on its defaults: one limit between pastes for the whole household. chmod 644 it" ;;
    *) bad "could not look inside ${ctr[privatebin]}, so whether PrivateBin reads its configuration is unverified" ;;
  esac
fi

# Nothing here sends a browser to jsDelivr. BentoPDF's image is built with
# the files its tools would fetch from there (images/bentopdf): each package
# its Dockerfile adds answers at /npm/, and its policy no longer admits the
# host. IT-Tools reads its sources from config/static/it-tools as each
# browser opens it, so the files it serves must be those.
if [[ -n "${published[bentopdf]:-}" ]]; then
  bp="http://${VM_APPS_HOST}:${published[bentopdf]}"
  mapfile -t packages < <(sed -nE 's#^ADD .* /tmp/npm/(.+)\.tgz$#\1#p' images/bentopdf/Dockerfile)
  missing=()
  for pkg in "${packages[@]}"; do
    [[ "$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${bp}/npm/${pkg}/package.json")" == 200 ]] || missing+=("${pkg}")
  done
  mapfile -t fonts < <(sed -nE 's#^ADD .* /tmp/gh/(.+)$#\1#p' images/bentopdf/Dockerfile)
  for font in "${fonts[@]}"; do
    [[ "$(curl -s -o /dev/null -w '%{http_code}' -m 20 "${bp}/gh/${font}")" == 200 ]] || missing+=("${font##*/}")
  done
  csp="$(curl -s -D - -o /dev/null -m 10 "${bp}/" | tr -d '\r' | grep -i '^content-security-policy:')"
  if (( ${#packages[@]} == 0 || ${#fonts[@]} == 0 || ${#missing[@]} )); then
    bad "BentoPDF does not serve ${missing[*]:-the packages and fonts images/bentopdf/Dockerfile adds}, so it runs an image not built from images/bentopdf: make build, then make up"
  elif [[ -z "${csp}" ]] || grep -qiE 'jsdelivr|githack|fonts\.(googleapis|gstatic)\.com|https://' <<<"${csp}"; then
    bad "BentoPDF's policy ${csp:+still admits an outside host}${csp:-is missing}, so it runs an image not built from images/bentopdf: make build, then make up"
  else
    pass "BentoPDF serves its engines, OCR and editor's fonts itself, ${#packages[@]} packages at /npm/ and ${#fonts[@]} Noto fonts at /gh/, and its policy admits no host but the site"
  fi
fi
if [[ -n "${published[it-tools]:-}" ]]; then
  it="http://${VM_APPS_HOST}:${published[it-tools]}"
  it_data="$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${it}/npm/@iplookup/country-extra/4.idx")"
  if [[ "$(curl -s -m 10 "${it}/tools-settings.json")" != "$(cat config/static/it-tools/tools-settings.json)" ||
        "$(curl -s -m 10 "${it}/tools-filter.json")" != "$(cat config/static/it-tools/tools-filter.json)" ]]; then
    bad "IT-Tools does not serve config/static/it-tools' settings, so its currency rates and OCR languages would send each browser to jsDelivr, and its Short URL expander each URL to a public proxy: make up"
  elif [[ "${it_data}" != 200 ]] || grep -q 'cdn\.jsdelivr\.net' < <(curl -s -m 10 "${it}/iplookup.js"); then
    bad "IT-Tools' My IP asks jsDelivr for its country data (the data here answered ${it_data}): it runs an image not built from images/it-tools: make build, then make up"
  else
    pass "IT-Tools serves config/static/it-tools' settings and My IP's country data, so none of its tools sends a browser to jsDelivr or a URL to a public proxy"
  fi
fi

# ConvertX asks no sign-in of its own. / gives a browser with no cookie an
# identity of its own, a random number from 2^24 up in a cookie signed with
# JWT_SECRET, and makes it a job (src/pages/root.tsx at v0.20.0). Each run
# makes two such jobs, empty, which ConvertX deletes after a day. It still
# makes its first account for whoever opens /setup first, and with
# ACCOUNT_REGISTRATION false refuses every one after (src/pages/user.tsx):
# /setup answers its form until that account exists, and sends the visitor
# to /login after. GET /register only answers, so asking it makes nothing.
if [[ -n "${published[convertx]:-}" ]]; then
  cx="http://${VM_APPS_HOST}:${published[convertx]}"
  ids=()
  for _ in 1 2; do
    ids+=("$(curl -s -o /dev/null -D - -m 10 "${cx}/" | python3 -I -c '
import base64, json, re, sys
found = re.search(r"(?im)^set-cookie:\s*auth=([^;\s]+)", sys.stdin.read())
try:
    part = found.group(1).split(".")[1]
    print(json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))["id"])
except (AttributeError, IndexError, ValueError, KeyError, TypeError):
    print("")
')")
  done
  if [[ ! "${ids[0]}" =~ ^[0-9]+$ || ! "${ids[1]}" =~ ^[0-9]+$ ]]; then
    bad "ConvertX gave a visit to / no identity of its own, so each member signs in again after the gateway: ALLOW_UNAUTHENTICATED must be true"
  elif [[ "${ids[0]}" == "${ids[1]}" ]] || (( ids[0] < 16777216 || ids[1] < 16777216 )); then
    bad "ConvertX gave two browsers the identities ${ids[0]} and ${ids[1]}, so each reaches the other's files: UNAUTHENTICATED_USER_SHARING must be false"
  else
    pass "ConvertX gives each browser the gateway lets in an identity of its own, so no member signs in twice or reaches another's files"
  fi
  read -r code where < <(curl -s -o /dev/null -m 10 -w '%{http_code} %{redirect_url}\n' "${cx}/setup")
  case "${code} ${where:-}" in
    "200 ") bad "ConvertX has no account yet, and whoever opens /setup first makes the only one there will be: make up makes CONVERTX_EMAIL's (scripts/convertx-account.sh)" ;;
    "302 "*/login) pass "ConvertX has its account, so no visitor takes its setup" ;;
    *) bad "ConvertX answered /setup with ${code:-nothing}${where:+ to ${where}} (want a redirect to /login)" ;;
  esac
  # .env's account is the one there: a sign-in with it is sent home, and any
  # other is refused with 403. The form reaches curl on stdin, encoded by
  # python from its environment, so the password is in no command line.
  if [[ -n "${CONVERTX_EMAIL:-}" && -n "${CONVERTX_PASSWORD:-}" && "${code} ${where:-}" == "302 "*/login ]]; then
    form="$(EMAIL="${CONVERTX_EMAIL}" PASSWORD="${CONVERTX_PASSWORD}" python3 -I -c \
      'import os, urllib.parse; print(urllib.parse.urlencode({"email": os.environ["EMAIL"], "password": os.environ["PASSWORD"]}))')"
    read -r code where < <(curl -s -o /dev/null -m 10 -w '%{http_code} %{redirect_url}\n' -d @- "${cx}/login" <<<"${form}")
    case "${code} ${where:-}" in
      "302 "*/) pass "ConvertX signs CONVERTX_EMAIL in with CONVERTX_PASSWORD" ;;
      "403 "*) note "ConvertX refuses CONVERTX_EMAIL with CONVERTX_PASSWORD: its account was made before them, by hand, and its own address and password belong in .env" ;;
      *) bad "ConvertX answered a sign-in with ${code:-nothing}${where:+ to ${where}} (want a redirect to /)" ;;
    esac
  fi
  read -r code where < <(curl -s -o /dev/null -m 10 -w '%{http_code} %{redirect_url}\n' "${cx}/register")
  if [[ "${code} ${where:-}" == "302 "*/login ]]; then
    pass "ConvertX takes no account after its first: /register sends visitors to sign in"
  else
    bad "ConvertX answered /register with ${code:-nothing}: anyone the gateway lets in can make an account. ACCOUNT_REGISTRATION must be false"
  fi
fi
# ConvertX runs soffice by name, and the stack mounts
# config/static/convertx/soffice in /usr/local/bin, first on the image's PATH,
# where it takes each LibreOffice conversion in turn on a lock. An image whose
# PATH puts another soffice first passes it by, and one without flock, or
# without the /usr/bin/soffice the wrapper runs, fails every document.
# validate.sh sees none of it, as it never opens the image.
if [[ -n "${ctr[convertx]:-}" ]]; then
  # shellcheck disable=SC2016  # the container's shell expands it
  wrapped="$(pm exec "${ctr[convertx]}" sh -c 'test "$(command -v soffice)" = /usr/local/bin/soffice && test -x /usr/local/bin/soffice && test -x /usr/bin/soffice && command -v flock >/dev/null && echo yes || echo no' 2>/dev/null)"
  case "${wrapped}" in
    yes) pass "ConvertX runs LibreOffice through config/static/convertx/soffice, one conversion at a time" ;;
    no) bad "ConvertX does not run /usr/bin/soffice through config/static/convertx/soffice with flock, so documents converted together fail one of each pair, or every one fails: check its mount, its mode, the image's PATH, flock and /usr/bin/soffice" ;;
    *) bad "could not look inside ${ctr[convertx]}, so whether ConvertX runs LibreOffice one conversion at a time is unverified" ;;
  esac
fi

# changedetection.io's API takes its key while the access-token check in its
# Settings is ticked, as it is on a new datastore. Unticked, it takes any
# request at all (api/auth.py at 0.71.5).
if [[ -n "${published[changedetection]:-}" ]]; then
  code="$(curl -s -o /dev/null -w '%{http_code}' -m 10 "http://${VM_APPS_HOST}:${published[changedetection]}/api/v1/watch")"
  case "${code}" in
    403) pass "changedetection.io's API refuses a request without its key" ;;
    200) bad "changedetection.io's API answers without its key: in its Settings, API, tick the access token check" ;;
    *) bad "changedetection.io's API answered ${code} to a request without its key (want 403)" ;;
  esac
  # Its pages send a visitor without a session to /login once it has a
  # password, which SALTED_PASS gives it from the first start
  # (check_authentication in flask_app.py at 0.71.5). Without one, any
  # household member the gateway lets in could change or delete every watch.
  read -r code where < <(curl -s -o /dev/null -m 10 -w '%{http_code} %{redirect_url}\n' "http://${VM_APPS_HOST}:${published[changedetection]}/")
  case "${code} ${where:-}" in
    "302 "*/login*) pass "changedetection.io has its password, and sends every visitor to sign in" ;;
    "200 "*) bad "changedetection.io shows its watches to anyone, with no password: make reload gives it CHANGEDETECTION_SALTED_PASS" ;;
    *) bad "changedetection.io answered an anonymous visit to / with ${code:-nothing}${where:+ to ${where}} (want a redirect to /login)" ;;
  esac
  # Its diff page's two scripts come from changedetection.io itself, not
  # jsDelivr (images/changedetection).
  cd_static="http://${VM_APPS_HOST}:${published[changedetection]}/static/js"
  cd_page="$(pm exec "${ctr[changedetection]}" grep -c 'cdn\.jsdelivr\.net' /app/changedetectionio/blueprint/ui/templates/diff.html 2>/dev/null)"
  cd_served="$(for f in html2canvas.min.js piexif.js; do curl -s -o /dev/null -w '%{http_code} ' -m 10 "${cd_static}/${f}"; done)"
  if [[ "${cd_page}" != 0 ]]; then
    bad "changedetection.io's diff page asks jsDelivr for its scripts: it runs an image not built from images/changedetection: make build, then make up"
  elif [[ "${cd_served}" != "200 200 " ]]; then
    bad "changedetection.io answers its diff page's scripts ${cd_served:-not at all}, not 200 each"
  else
    pass "changedetection.io serves its diff page's scripts itself, not from jsDelivr"
  fi
fi

# --- Proxmox's firewall around the VM -------------------------------------------
# Nothing on this VM filters what the host itself sends, and the Pi answers
# every LAN host on 80, so the Pi's 80 is refused this VM by Proxmox alone:
# it must time out, while the Pi's 443, which the same file grants, answers.
# The file also passes no IPv6 and no DHCP (docs/01-proxmox.md, section 6).
held="$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null | grep -F " ${VM_APPS_HOST}/")"
if [[ -z "${held}" ]]; then
  bad "${LAN_IF} does not hold ${VM_APPS_HOST}, the address Proxmox's firewall lets this VM send from"
elif grep -qw dynamic <<<"${held}"; then
  bad "${VM_APPS_HOST} is a DHCP lease on ${LAN_IF}: Proxmox's firewall for this VM passes no DHCP, so it will not renew. Fix the address (docs/01-proxmox.md, section 1)"
else
  pass "${VM_APPS_HOST} is fixed on ${LAN_IF}, as Proxmox's firewall for this VM requires"
fi
control="$(host_connect "${PI_LAN_IP}" 443)"
canary="$(host_connect "${PI_LAN_IP}" 80)"
if [[ "${control}" != 0 ]]; then
  bad "this VM could not open ${PI_LAN_IP}:443, so whether Proxmox confines it is unverified"
elif [[ "${canary}" == 124 ]]; then
  pass "Proxmox confines this VM: ${PI_LAN_IP}:443 answers it, and ${PI_LAN_IP}:80, which the Pi answers every LAN host, does not"
else
  bad "${PI_LAN_IP}:80 answered this VM, and only Proxmox refuses it that: Proxmox's firewall for this VM is not in force (docs/01-proxmox.md, section 6)"
fi
# This VM keeps IPv6 in its kernel for the nginx images (stacks/tools.yaml),
# so LAN_IF has at least its link-local address and the ping below is the
# check that runs. An interface that is not there has no address either, and
# proves nothing.
own6="$(ip -6 -o addr show dev "${LAN_IF}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1)"
if ! ip link show dev "${LAN_IF}" >/dev/null 2>&1; then
  bad "this VM has no interface ${LAN_IF}, LAN_IF in .env, so whether IPv6 reaches the LAN from it is unverified"
elif [[ -z "${own6}" ]]; then
  pass "${LAN_IF} has no IPv6 address, so this VM sends nothing over IPv6"
elif ! command -v ping >/dev/null; then
  bad "ping is not installed, so whether IPv6 reaches the LAN from this VM is unverified: apt install iputils-ping"
else
  heard="$(ping -6 -n -c 3 -i 0.5 -w 4 -I "${LAN_IF}" ff02::1 2>/dev/null \
    | sed -E -n 's/^[0-9]+ bytes from ([^ %]+)(%[^:]*)?: .*/\1/p' | sort -u | grep -vxF "${own6}")"
  if [[ -n "${heard}" ]]; then
    bad "IPv6 reaches the LAN from this VM: $(paste -sd ' ' <<<"${heard}") answered ff02::1, so Proxmox's firewall for this VM is not in force"
  else
    pass "no LAN host answers this VM over IPv6"
  fi
fi

# --- the gateway's recovery tools -----------------------------------------------
# Traefik's dashboard, AdGuard and wg-easy ask for no second factor, and this VM
# is on the LAN their chain admits, so the gateway refuses it them by its
# address, answering 418 itself (gateway/AGENTS.md section 5). The certificate
# is checked, so a 418 counts only from what holds the gateway's for that name.
refused=()
for tool in traefik dns vpn; do
  rc=0
  code="$(curl -s -o /dev/null -w '%{http_code}' -m 10 --resolve "${tool}.${DOMAIN}:443:${PI_LAN_IP}" \
    "https://${tool}.${DOMAIN}/")" || rc=$?
  case "${code}" in
    418) refused+=("${tool}.${DOMAIN}") ;;
    000)
      if (( rc == 60 )); then
        bad "${tool}.${DOMAIN} on ${PI_LAN_IP}:443 served this VM a certificate it does not trust for that name (curl exit 60), so what answered is not shown to be the gateway"
      else
        bad "${tool}.${DOMAIN} did not answer this VM on ${PI_LAN_IP}:443 (curl exit ${rc}), so whether the gateway refuses it the recovery tools is unverified"
      fi ;;
    *)   bad "${tool}.${DOMAIN} answered this VM ${code}, not the gateway's 418: its recovery-refused does not name ${VM_APPS_HOST}, or the Pi has not run make reload since it was pulled (gateway/AGENTS.md section 8)" ;;
  esac
done
[[ ${#refused[@]} -eq 3 ]] && pass "the gateway refuses this VM its recovery tools: ${refused[*]} answer 418"

# --- the host -----------------------------------------------------------------
# Each published port is the account's own relay, rootlessport, on
# VM_APPS_HOST alone, which the input chain admits the Pi to: anything else
# holding one would answer in the container's place.
listeners="$(ss -Hltnp 2>/dev/null)"
held=() wrong=()
for svc in "${services[@]}"; do
  p="${published[${svc}]}"
  [[ -n "${p}" ]] || continue
  line="$(awk -v a="${VM_APPS_HOST}:${p}" '$4 == a' <<<"${listeners}")"
  if [[ "${line}" == *'"rootlessport"'* ]]; then held+=("${p}"); else wrong+=("${p}"); fi
done
if (( ${#wrong[@]} )); then
  bad "VM_APPS_HOST's ports ${wrong[*]} are not the account's relay's: make up, then ss -ltnp names what holds them"
elif (( ${#held[@]} )); then
  pass "every published port, ${held[*]}, is the account's own relay on ${VM_APPS_HOST}"
fi
if nft list table inet apps >/dev/null 2>&1; then
  if fw_out="$("${ROOT}/scripts/firewall.sh" --check 2>&1)"; then
    pass "table inet apps is loaded and matches .env, as does /etc/nftables.conf, which nftables.service loads at boot"
  else
    bad "the firewall, as loaded or as persisted, is not what .env renders: sudo ./scripts/firewall.sh:"
    printf '%s\n' "${fw_out}" | sed 's/^/      /'
  fi
else
  bad "table inet apps is not loaded: every published port is open to the LAN, and the account to every port at home"
fi

# --- backups ------------------------------------------------------------------
# The newest of backup.sh's finished archives, by the name it gives one only
# once it is whole (APPS_ARCHIVE in lib.sh). Within 26 hours: the timer fires
# nightly at 02:40, up to twenty minutes late, and a run may take two hours
# (schedule.sh). A backup that fails alerts by itself. One that stopped
# running (a timer disabled, a unit removed) alerts nothing, and this is
# where it shows.
newest="$(find "${BACKUP_DEST}" -maxdepth 1 -type f -name "${APPS_ARCHIVE}" -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n 1)"
if [[ -z "${newest}" ]]; then
  bad "no backup in ${BACKUP_DEST}: sudo ./scripts/backup.sh makes one, and apps-backup.timer one each night"
else
  read -r stamp archive <<<"${newest}"
  hours=$(( ($(date +%s) - ${stamp%.*}) / 3600 ))
  if (( $(date +%s) - ${stamp%.*} < 26 * 3600 )); then
    pass "the newest backup, ${archive}, is ${hours}h old"
  else
    bad "the newest backup, ${archive}, is ${hours}h old: none has been made since. systemctl status apps-backup.timer apps-backup.service"
  fi
fi
# Its copy off the VM, by the marker backup-push.sh writes beside each
# archive it sent, and that archive's age. The push starts at 03:30, up to
# twenty minutes late, and may take two hours and a quarter, so 28 hours, as
# the personal VM allows its own.
if [[ -z "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
  note "BACKUP_OFFBOX_REMOTE is empty: every archive stays on this host, and goes with it (docs/05-operations.md, The copy off the VM)"
elif [[ -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  bad "BACKUP_OFFBOX_REMOTE is set and BACKUP_AGE_RECIPIENT is not, so no push is installed and nothing leaves the VM: set it, then make reload"
else
  marker="$(find "${BACKUP_DEST}" -maxdepth 1 -type f -name "${APPS_ARCHIVE}.pushed" -printf '%f\n' 2>/dev/null | sort | tail -n 1)"
  if [[ -z "${marker}" ]]; then
    bad "no archive has been copied off the VM: sudo make backup-push"
  else
    made="$(stat -c %Y "${BACKUP_DEST}/${marker%.pushed}" 2>/dev/null || stat -c %Y "${BACKUP_DEST}/${marker}")"
    hours=$(( ($(date +%s) - made) / 3600 ))
    if (( $(date +%s) - made < 28 * 3600 )); then
      pass "the newest archive copied off the VM, ${marker%.pushed}, is ${hours}h old"
    else
      bad "the newest archive copied off the VM, ${marker%.pushed}, is ${hours}h old: the last push did not run, or failed. systemctl status apps-backup-push.timer apps-backup-push.service"
    fi
  fi
fi

# --- the operating system -----------------------------------------------------
# The system, security updates, sudo and SSH's policy, as
# tools/host-baseline.sh holds every host to them: Debian 13, sshd -T, the
# upgrades' last run, a reboot left waiting, and sudo-rs as sudo.
baseline="$(cd "${ROOT}/.." && pwd)/tools/host-baseline.sh"
if [[ -x "${baseline}" ]]; then
  checked=0
  while IFS= read -r line; do
    checked=1
    case "${line}" in
      "OK    "*) pass "${line#OK    }" ;;
      "FAIL  "*) bad "${line#FAIL  }" ;;
      "note  "*) note "${line#note  }" ;;
      *) bad "tools/host-baseline.sh --check: ${line}" ;;
    esac
  done < <("${baseline}" "${ROOT}" --check 2>&1)
  (( checked )) || bad "tools/host-baseline.sh --check printed nothing, so the host's baseline is unchecked"
  # The resources the timer checks, and that the timer runs.
  if [[ -x "${baseline%/*}/host-health.sh" ]]; then
    checked=0
    while IFS= read -r line; do
      checked=1
      case "${line}" in
        "OK    "*) pass "${line#OK    }" ;;
        "FAIL  "*) bad "${line#FAIL  }" ;;
        "note  "*) note "${line#note  }" ;;
        *) bad "tools/host-health.sh --check: ${line}" ;;
      esac
    done < <("${baseline%/*}/host-health.sh" "${ROOT}" --check 2>&1)
    (( checked )) || bad "tools/host-health.sh --check printed nothing, so the host's resources are unchecked"
  fi
  # The data disk's mounts, as setup's storage step left them.
  checked=0
  while IFS= read -r line; do
    checked=1
    case "${line}" in
      "OK    "*) pass "${line#OK    }" ;;
      "FAIL  "*) bad "${line#FAIL  }" ;;
      "note  "*) note "${line#note  }" ;;
      *) bad "tools/data-disk.sh --check: ${line}" ;;
    esac
  done < <("${baseline%/*}/data-disk.sh" "${ROOT}" --check 2>&1)
  (( checked )) || bad "tools/data-disk.sh --check printed nothing, so the data disk is unchecked"
else
  bad "tools/ is not checked out beside this directory, so the host's baseline is unchecked: git -C ${ROOT}/.. sparse-checkout add tools"
fi

# The packages under the stack, at ../tools/host-packages.txt's versions:
# Podman's and Debian's others at their floors, which unattended-upgrades
# keeps them above, and no Docker beside them.
pkgcheck="$(cd "${ROOT}/.." && pwd)/tools/host-packages.sh"
if [[ -x "${pkgcheck}" ]]; then
  checked=0
  while IFS= read -r line; do
    checked=1
    case "${line}" in
      "OK    "*) pass "${line#OK    }" ;;
      "FAIL  "*) bad "${line#FAIL  }" ;;
      *) bad "tools/host-packages.sh --check: ${line}" ;;
    esac
  done < <("${pkgcheck}" "${ROOT}" --check 2>&1)
  (( checked )) || bad "tools/host-packages.sh --check printed nothing, so the host's packages are unchecked"
fi

exit "${fail}"
