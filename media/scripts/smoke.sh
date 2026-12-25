#!/usr/bin/env bash
# Proves the running stack works and does not leak, from the VM itself.
#
# Each "must not reach" probe is paired with a "must reach" control run the
# same way: a probe container that could reach nothing at all would otherwise
# pass every negative test and prove nothing. A check that could not run says
# so and counts as a failure, never as a pass. One line is neither: with
# BACKUP_OFFBOX_REMOTE empty, a note says that every archive is on the
# Proxmox host's HDD, which is the operator's decision to make, not a fault.
#
# What it cannot see from here: that a LAN host other than the Pi is refused
# at the published ports. The VM is the destination, and its own connections
# never cross the forward chain. docs/04-security.md has that check, to run
# from a LAN client.
#
# The stack is root's Podman, run by systemd: each container's state is read
# from Podman and its unit's, and the probes run in root's Podman too, on the
# stack's own networks.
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

fail=0
pass() { printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }

# Named in no stack file, so check-tags.sh reads its pin from this line. A
# probe holds no capability, NET_RAW included.
PROBE=docker.io/library/alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e
# Cloudflare's trace echoes the caller's address as "ip=...". Reached by
# address, so no resolver is involved in the answer. Overridable only to test
# this script against a stand-in internet.
TRACE="${SMOKE_TRACE_URL:-https://1.1.1.1/cdn-cgi/trace}"
# media_apps' names, as every container there holds them: no network has a
# name service (scripts/lib.sh), so each probe is given gluetun's lines,
# which stacks/vpn.yaml explains and validate.sh holds every copy to.
mapfile -t apps_hosts < <(python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --profile '*' --format json 2>/dev/null |
  python3 -I -c 'import json, sys; [print("--add-host=%s:%s" % tuple(h.split("=", 1))) for h in json.load(sys.stdin)["services"]["gluetun"].get("extra_hosts") or []]')
(( ${#apps_hosts[@]} )) || bad "gluetun's hosts lines could not be read from the stacks: every probe by name below fails for want of them"
probe() { pm run --rm --cap-drop ALL --network "$1" "${apps_hosts[@]}" "${PROBE}" sh -c "$2" >/dev/null 2>&1; }
probe_out() { pm run --rm --cap-drop ALL --network "$1" "${apps_hosts[@]}" "${PROBE}" sh -c "$2" 2>/dev/null; }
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
# A connection from the VM itself: 0 when it opened, 124 when it timed out.
host_connect() { timeout 6 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null; echo $?; }

# --- containers -------------------------------------------------------------
# Each service COMPOSE_PROFILES enables, as the stacks' model gives them.
mapfile -t services < <(python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --format json 2>/dev/null |
  python3 -I -c 'import json, sys; print("\n".join(sorted(json.load(sys.stdin)["services"])))')
if (( ${#services[@]} == 0 )); then
  bad "the stacks' model lists no services: the checks below did not run"
  exit 1
fi
for svc in "${services[@]}"; do
  [[ "${svc}" == "config-render" ]] && continue
  state="$(pm inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "media-${svc}" 2>/dev/null)"
  # systemd restarts a unit whose container exits (Restart=always), each time
  # a container of its own, so a crash loop slow enough reads as running, and
  # mostly as healthy: Decluttarr waits thirty seconds before it exits.
  # NRestarts counts systemd's own restarts. Any other start, by hand, by
  # make up or at boot, sets it back to 0.
  restarts="$(pm_ctl show -p NRestarts --value "media-${svc}.service" 2>/dev/null)"
  started="$(pm inspect -f '{{.State.StartedAt.Unix}}' "media-${svc}" 2>/dev/null)"
  if [[ "${state}" == running* ]] && (( ${restarts:-0} > 0 )) && [[ "${started}" =~ ^[0-9]+$ ]] \
     && (( $(date +%s) - started < 300 )); then
    bad "media-${svc} exited and was restarted within five minutes (restart count ${restarts}): ../tools/stack.sh . logs ${svc}"
    continue
  fi
  case "${state}" in
    "running healthy") pass "media-${svc} is running and healthy" ;;
    "running none") pass "media-${svc} is running (no healthcheck)" ;;
    "running starting") bad "media-${svc} is running but not yet healthy: run this again once it has settled" ;;
    "") bad "media-${svc} does not exist: make up" ;;
    *) bad "media-${svc} is ${state}" ;;
  esac
done
# A oneshot: its container is gone once it has finished, and its unit stays
# active, with how it ended.
if profile_on unpack || profile_on declutter || profile_on janitorr; then
  render_state="$(stack_unit_show media-config-render.service ActiveState Result)"
  [[ "${render_state}" == "active success" ]] && pass "config-render completed" ||
    bad "config-render's unit is '${render_state:-absent}': ../tools/stack.sh . logs config-render"
fi

# --- the networks -------------------------------------------------------------
# Each as scripts/lib.sh declares it. host-prep.sh made it so, but a network
# recreated by hand since carries Podman's own podman<n>, which the firewall
# drops whole, a name service, or a route out where lib.sh declares none.
for entry in "${MEDIA_NETWORKS[@]}"; do
  IFS='|' read -r net subnet range internal bridge <<<"${entry}"
  wrong="$(stack_network_drift "${net}" "${subnet}" "${range}" "${internal}" "${bridge}" false)"
  case "${wrong}" in
    absent) bad "network ${net} does not exist: sudo ./scripts/host-prep.sh" ;;
    "") pass "${net} is on ${bridge}, $([[ "${internal}" == true ]] && echo "internal, with no route out" || echo routed), with no name service" ;;
    *) bad "${net} is not as scripts/lib.sh declares it: $(paste -sd ';' <<<"${wrong}"). sudo ./scripts/host-prep.sh says how to recreate it" ;;
  esac
done

# --- the namespace ------------------------------------------------------------
gluetun_pid="$(pm inspect -f '{{.State.Pid}}' media-gluetun 2>/dev/null)"
if [[ -n "${gluetun_pid}" && "${gluetun_pid}" != "0" ]]; then
  want="$(readlink "/proc/${gluetun_pid}/ns/net")"
  mapfile -t running < <(pm ps -q --filter name='^media-')
  while IFS=$'\t' read -r name mode pid; do
    svc="${name#media-}"
    if [[ "${mode}" != container:* ]]; then
      [[ " ${MEDIA_TUNNELLED[*]} " == *" ${svc} "* ]] \
        && bad "${name} is not in gluetun's namespace, so what it fetches leaves outside the tunnel: its stack must give it network_mode: service:gluetun"
      continue
    fi
    [[ -n "${pid}" && "${pid}" != "0" ]] || continue
    [[ "$(readlink "/proc/${pid}/ns/net")" == "${want}" ]] \
      && pass "${name} shares gluetun's namespace" \
      || bad "${name} is in a stale namespace: scripts/heal.sh repairs it"
  done < <((( ${#running[@]} )) && pm inspect -f '{{.Name}}{{"\t"}}{{.HostConfig.NetworkMode}}{{"\t"}}{{.State.Pid}}' "${running[@]}")

  for chain in INPUT OUTPUT FORWARD; do
    policy="$(pm exec media-gluetun iptables -S "${chain}" 2>/dev/null | head -n1)"
    [[ "${policy}" == "-P ${chain} DROP" ]] \
      && pass "gluetun's ${chain} policy is DROP: the first kill switch is armed" \
      || bad "gluetun's ${chain} policy is '${policy:-unreadable}', not DROP"
  done

  resolver="$(pm exec media-sonarr sh -c 'grep -m1 ^nameserver /etc/resolv.conf' 2>/dev/null)"
  [[ "${resolver}" == "nameserver 127.0.0.1" ]] \
    && pass "the namespace resolves through gluetun (127.0.0.1), inside the tunnel" \
    || bad "the namespace's resolver is '${resolver:-unreadable}', not gluetun's 127.0.0.1"
else
  bad "media-gluetun is not running: the namespace checks did not run"
fi

# --- the tunnel's key ---------------------------------------------------------
# Root's file, as host-prep.sh writes it, read by the gluetun running now, and
# in no container's environment, which inspect hands to whoever reads the API,
# the gateway's Dozzle through the agent among them.
key_file=/etc/selfhost-media/wireguard_private_key
key_state="$(stat -c '%U %a' "${key_file}" 2>/dev/null)"
if [[ "${key_state}" != "root 600" ]]; then
  bad "gluetun's key in ${key_file} is not root's, 0600 (${key_state:-missing}): make reload, whose host step writes it"
else
  # .env's key from the environment load_env exported, never an argument.
  # gluetun's image declares WIREGUARD_PRIVATE_KEY empty (its Dockerfile at
  # v3.41.3), so inspect always lists the name: a value is what travels.
  mapfile -t every < <(pm ps -aq --filter name='^media-')
  key_seen="$({ (( ${#every[@]} )) && pm inspect "${every[@]}"; } |
    python3 -I -c '
import json, os, sys
key = os.environ.get("WIREGUARD_PRIVATE_KEY", "").strip()
print("same" if key and open(sys.argv[1]).read() == key + "\n" else "differ")
data = sys.stdin.read()
print(", ".join("%s as %s" % (c["Name"].lstrip("/"), name)
                for c in (json.loads(data) if data.strip() else [])
                for name, _, value in (pair.partition("=") for pair in c["Config"]["Env"] or [])
                if (name == "WIREGUARD_PRIVATE_KEY" and value.strip()) or (key and value.strip() == key)))
' "${key_file}")"
  key_started="$(pm inspect -f '{{.State.StartedAt.Unix}}' media-gluetun 2>/dev/null)"
  if [[ "$(head -n1 <<<"${key_seen}")" != same ]]; then
    bad "${key_file} is not .env's WIREGUARD_PRIVATE_KEY: make reload writes it, and recreates gluetun on it"
  elif [[ -n "$(sed -n 2p <<<"${key_seen}")" ]]; then
    bad "the tunnel's key is in a container's environment, which inspect hands to whoever reads the API: $(sed -n 2p <<<"${key_seen}")"
  elif [[ "${key_started}" =~ ^[0-9]+$ ]] && (( key_started < $(stat -c %Y "${key_file}") )); then
    bad "media-gluetun started before its key last changed, so it holds the old one: make reload recreates it"
  else
    pass "gluetun reads .env's key from ${key_file}, root's and 0600, and no container's environment carries it"
  fi
fi
# Its preshared key the same way, empty while .env has none.
psk_file=/etc/selfhost-media/wireguard_preshared_key
psk_state="$(stat -c '%U %a' "${psk_file}" 2>/dev/null)"
psk_same="$(python3 -I -c '
import os, sys
key = os.environ.get("WIREGUARD_PRESHARED_KEY", "").strip()
try:
    held = open(sys.argv[1]).read()
except OSError:
    held = None
print("same" if held == (key + "\n" if key else "") else "differ")' "${psk_file}")"
psk_started="$(pm inspect -f '{{.State.StartedAt.Unix}}' media-gluetun 2>/dev/null)"
if [[ "${psk_state}" != "root 600" ]]; then
  bad "gluetun's preshared key in ${psk_file} is not root's, 0600 (${psk_state:-missing}): make reload, whose host step writes it"
elif [[ "${psk_same}" != same ]]; then
  bad "${psk_file} is not .env's WIREGUARD_PRESHARED_KEY: make reload writes it, and recreates gluetun on it"
elif [[ "${psk_started}" =~ ^[0-9]+$ ]] && (( psk_started < $(stat -c %Y "${psk_file}") )); then
  bad "media-gluetun started before its preshared key last changed, so it holds the old one: make reload recreates it"
elif [[ -n "${WIREGUARD_PRESHARED_KEY:-}" ]]; then
  pass "gluetun mixes .env's preshared key into every handshake, from ${psk_file}, root's and 0600"
else
  note "WIREGUARD_PRESHARED_KEY is empty, so the tunnel to the provider rests on Curve25519 alone: a provider that gives a preshared key with its configurations, AirVPN among them, adds one"
fi

# --- egress, bridge by bridge -------------------------------------------------
direct_ip="$(probe_out media_direct "wget -q -T 10 -O - ${TRACE}" | trace_ip)"
tunnel_ip="$(pm exec media-sonarr curl -fsS -m 15 "${TRACE}" 2>/dev/null | trace_ip)"
if [[ -z "${direct_ip}" ]]; then
  bad "a probe on media_direct could not reach ${TRACE}, so every egress test below lacks its control"
else
  pass "media_direct reaches the internet (${direct_ip}): the probes' control"
  if [[ -z "${tunnel_ip}" ]]; then
    bad "Sonarr cannot reach ${TRACE}: the tunnel is down or does not carry it. ../tools/stack.sh . logs gluetun"
  elif [[ "${tunnel_ip}" == "${direct_ip}" ]]; then
    bad "Sonarr's egress address is the home address ${direct_ip}: the namespace is leaking"
  else
    pass "the namespace egresses as ${tunnel_ip}, not the home address"
  fi
  no_egress media_vpn "a container on media_vpn beside gluetun reached the internet: the second kill switch is off" \
    "media_vpn carries the tunnel and nothing else: the second kill switch holds"
  no_egress media_ingress "media_ingress reached the internet" "media_ingress has no egress"
  no_egress media_apps "media_apps reached the internet" "media_apps has no egress"
  no_egress media_db "media_db reached the internet" "media_db has no egress"
fi
if probe media_direct "nslookup one.one.one.one"; then
  pass "media_direct resolves through DNS_SERVERS"
  probe media_direct "nc -z -w 5 ${PI_LAN_IP} 80" \
    && bad "media_direct opened a connection to ${PI_LAN_IP}:80, so direct egress reaches the LAN" \
    || pass "media_direct cannot open connections into the LAN"
else
  bad "media_direct cannot resolve through ${DNS_SERVERS}: the LAN check has no control"
fi

# --- published ports, from inside -------------------------------------------------
# A container that opens a port published at VM_MEDIA_HOST is DNAT'd like the
# Pi's connection, and netavark accepts it from any bridge: table inet media
# drops it, or the container reaches the app round the gateway's forward
# authentication. Each port is first opened from the VM itself, which never
# crosses the forward chain, so one with nothing behind it is not counted as
# refused. Every network with a way off its bridge is probed, and Podman's
# default, podman0, where a plain podman run lands. An internal one has no
# route to the VM's address at all.
mapfile -t published < <(pm ps --filter name='^media-' --format '{{.Ports}}' |
                         grep -oE "${VM_MEDIA_HOST//./\\.}:[0-9]+->" | sed -E 's/.*:([0-9]+)->$/\1/' | sort -un)
answering=()
for port in "${published[@]}"; do
  [[ "$(host_connect "${VM_MEDIA_HOST}" "${port}")" == 0 ]] && answering+=("${port}")
done
if (( ${#answering[@]} == 0 )); then
  bad "no port published at ${VM_MEDIA_HOST} answered this VM, so whether a container reaches one is unverified"
else
  for entry in "${MEDIA_NETWORKS[@]}" "podman||||podman0"; do
    IFS='|' read -r net _ _ internal _ <<<"${entry}"
    [[ "${internal}" == true ]] && continue
    # Every port at once, and a last line that says the probe ran.
    reached="$(probe_out "${net}" "for p in ${answering[*]}; do (nc -z -w 3 ${VM_MEDIA_HOST} \$p && echo \$p) & done; wait; echo ran")"
    if [[ "${reached}" != *ran ]]; then
      bad "no probe ran on ${net}, so whether a container there reaches a published port is unverified"
    elif [[ "${reached}" != ran ]]; then
      bad "a container on ${net} opened $(grep -v '^ran$' <<<"${reached}" | sort -n | paste -sd ' ' -) at ${VM_MEDIA_HOST}, reaching the app behind each round the gateway's forward authentication: the firewall's ct status dnat drop is not in force"
    else
      pass "a container on ${net} opens none of the ${#answering[@]} ports published at ${VM_MEDIA_HOST}"
    fi
  done
fi

# --- the control server and the service names ---------------------------------
if probe media_apps "wget -q -T 5 -O /dev/null http://sonarr:8989/ping"; then
  pass "media_apps reaches Sonarr in the namespace by name"
  probe media_apps "wget -q -T 5 -O /dev/null http://gluetun:8000/v1/version" \
    && bad "gluetun's control server answers on media_apps" \
    || pass "gluetun's control server is loopback only"
  if profile_on flaresolverr; then
    probe media_apps "nc -z -w 5 flaresolverr 8191" \
      && bad "FlareSolverr answers on media_apps: post-rules.txt does not refuse it, or gluetun did not apply the file" \
      || pass "FlareSolverr is loopback only"
  fi
  if profile_on soulseek; then
    probe media_apps "nc -z -w 5 slskd 50300" \
      && bad "slskd's Soulseek listener answers on media_apps: post-rules.txt does not refuse it, or gluetun did not apply the file" \
      || pass "slskd's Soulseek listener is refused on media_apps"
  fi
  if profile_on iptv; then
    # Every server post-rules.txt refuses for it: each listens on every
    # interface of the namespace (docker/uwsgi.modular.ini at Dispatcharr
    # v0.35.1, and the postgres and valkey images' own settings).
    for server in Postgres:5432 uWSGI:5656 Valkey:6379 Daphne:8001; do
      probe media_apps "nc -z -w 5 dispatcharr ${server#*:}" \
        && bad "Dispatcharr's ${server%:*} answers on media_apps (${server#*:}): post-rules.txt does not refuse it, or gluetun did not apply the file" \
        || pass "Dispatcharr's ${server%:*} is loopback only"
    done
  fi
else
  bad "media_apps cannot reach http://sonarr:8989: its hosts lines, gluetun's address there or the namespace is broken"
fi

# --- authentication -------------------------------------------------------------
# Each key reaches curl on stdin, as a header file (-H @-): an argument is in a
# /proc cmdline every local account can read, and curl leaves -H there
# (tool_getparam.c at curl-8_14_1 clears only ARG_CLEAR options).
check_arr() {
  local name="$1" port="$2" key="$3" version="$4"
  local url="http://${VM_MEDIA_HOST}:${port}/api/${version}/system/status"
  local anon keyed
  anon="$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${url}")"
  keyed="$(curl -s -o /dev/null -w '%{http_code}' -m 10 -H @- "${url}" <<<"X-Api-Key: ${key}")"
  if [[ "${anon}" == "401" && "${keyed}" == "200" ]]; then
    pass "${name} refuses anonymous API calls and takes the key from .env"
  else
    bad "${name}: anonymous ${anon}, with the .env key ${keyed} (want 401 and 200)"
  fi
}
check_arr Sonarr 8989 "${SONARR_API_KEY}" v3
check_arr Radarr 7878 "${RADARR_API_KEY}" v3
check_arr Prowlarr 9696 "${PROWLARR_API_KEY}" v1
profile_on music && check_arr Lidarr 8686 "${LIDARR_API_KEY}" v1
profile_on books && check_arr Bookshelf 8787 "${BOOKSHELF_API_KEY}" v1

# SABnzbd tells anyone its version, and nothing more without its key
# (sabnzbd/interface.py, check_apikey, at 5.2.0), and its page asks for the
# login. The key goes in the body, which curl reads from stdin.
if profile_on usenet; then
  sab="http://${VM_MEDIA_HOST}:8085"
  sab_anon="$(curl -s -m 10 -d 'mode=queue&output=json' "${sab}/api")"
  sab_keyed="$(curl -s -m 10 -d @- "${sab}/api" <<<"mode=queue&output=json&apikey=${SABNZBD_API_KEY}")"
  sab_page="$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${sab}/")"
  if [[ "${sab_anon}" == *'"queue"'* ]]; then
    bad "SABnzbd hands its queue to an anonymous API call"
  elif [[ "${sab_keyed}" != *'"queue"'* ]]; then
    bad "SABnzbd refuses the API key from .env: sudo ./scripts/seed.sh --check says why"
  elif [[ "${sab_page}" == 200 ]]; then
    bad "SABnzbd's page opens without a login: make downloads gives it ARR_USER's"
  else
    pass "SABnzbd refuses anonymous API calls, asks for a login, and takes the key from .env"
  fi
fi

# slskd answers its health to anyone, its API to its login or soularr's key
# alone, and soularr's key from soularr's address alone (the template).
# soularr's own web interface, which would hand out both keys, is off.
if profile_on soulseek; then
  slskd_url="http://${VM_MEDIA_HOST}:5030/api/v0"
  slskd_anon="$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${slskd_url}/application")"
  slskd_key="$(curl -s -o /dev/null -w '%{http_code}' -m 10 -H @- "${slskd_url}/application" <<<"X-API-Key: ${SLSKD_API_KEY}")"
  slskd_login="$(python3 -c 'import json, os; print(json.dumps({"username": os.environ["ARR_USER"], "password": os.environ["ARR_PASSWORD"]}))' |
    curl -s -o /dev/null -w '%{http_code}' -m 10 -H 'Content-Type: application/json' -d @- "${slskd_url}/session")"
  if [[ "${slskd_anon}" == 401 && "${slskd_key}" == 401 && "${slskd_login}" == 200 ]]; then
    pass "slskd refuses anonymous API calls, refuses soularr's key from this VM, and takes ARR_USER's login"
  else
    bad "slskd: anonymous ${slskd_anon}, soularr's key from this VM ${slskd_key}, ARR_USER's login ${slskd_login} (want 401, 401 and 200)"
  fi
  if ! pm exec media-soularr true 2>/dev/null; then
    bad "media-soularr is not running"
  elif pm exec media-soularr python -c 'import socket; socket.create_connection(("127.0.0.1", 8265), 3)' 2>/dev/null; then
    bad "soularr's web interface answers, which hands out its configuration and both keys: WEBUI_ENABLED must be false"
  else
    pass "soularr's web interface is off"
  fi
fi

# Dispatcharr's Postgres and Valkey share the namespace's loopback with every
# member, so each must ask there for the password that Dispatcharr holds.
# Postgres keeps its socket trusted, which only its own container has.
if profile_on iptv; then
  if ! dispatcharr_pg="$(pm exec media-dispatcharr-db psql -X -w -h 127.0.0.1 -U dispatch -d dispatcharr -tAc 'select 1' 2>&1)"; then
    case "${dispatcharr_pg}" in
      *"no password supplied"*) pass "Dispatcharr's Postgres asks for a password on the namespace's loopback" ;;
      *) bad "Dispatcharr's Postgres refused a loopback connection, but not for its password: ${dispatcharr_pg}" ;;
    esac
  else
    bad "Dispatcharr's Postgres takes a loopback connection without a password: its cluster was made without POSTGRES_INITDB_ARGS=--auth-host=scram-sha-256, or pg_hba.conf was changed"
  fi
  dispatcharr_kv="$(pm exec media-dispatcharr-cache env -u REDISCLI_AUTH valkey-cli ping 2>&1)"
  case "${dispatcharr_kv}" in
    *NOAUTH*) pass "Dispatcharr's Valkey asks for a password on the namespace's loopback" ;;
    PONG) bad "Dispatcharr's Valkey answers without a password: it started without --requirepass" ;;
    *) bad "Dispatcharr's Valkey did not answer: ${dispatcharr_kv}" ;;
  esac
fi

# Bazarr's API takes nothing but its key, yet Bazarr ships with no login, and
# with none it writes the key into the page it serves anyone. With Forms or
# Basic authentication, only into a signed-in session's (bazarr/app/ui.py at
# v1.6.3, catch_all). The key from .env is looked for as well as the name
# Bazarr gives it, in case either changes.
if profile_on subtitles; then
  bazarr_page="$(curl -s -m 10 -w '\n%{http_code}' "http://${VM_MEDIA_HOST}:6767/")"
  case "${bazarr_page##*$'\n'}" in
    401) pass "Bazarr asks for a login, and keeps its API key from anyone without one" ;;
    200)
      if [[ "${bazarr_page}" != *"window.Bazarr"* ]]; then
        bad "Bazarr's page at / is not one this check can read for its API key (no window.Bazarr)"
      elif [[ "${bazarr_page}" == *'"apiKey"'* || ( -n "${BAZARR_API_KEY:-}" && "${bazarr_page}" == *"${BAZARR_API_KEY}"* ) ]]; then
        bad "Bazarr has no login, so it hands its API key to anyone who opens it: make downloads gives it ARR_USER's"
      else
        pass "Bazarr asks for a login, and keeps its API key from anyone without one"
      fi ;;
    *) bad "Bazarr answered ${bazarr_page##*$'\n'} at / (want 200 or 401)" ;;
  esac
  # Its announcements come from GitHub, not jsDelivr (images/bazarr).
  bazarr_ann=/app/bazarr/bin/bazarr/app/announcements.py
  if ! pm exec media-bazarr test -s "${bazarr_ann}" 2>/dev/null; then
    bad "Bazarr has no ${bazarr_ann} to read: is it running?"
  elif pm exec media-bazarr grep -q 'cdn\.jsdelivr\.net' "${bazarr_ann}"; then
    bad "Bazarr asks jsDelivr for its announcements: it runs an image not built from images/bazarr: make build, then make up"
  else
    pass "Bazarr asks GitHub, not jsDelivr, for its announcements"
  fi
fi

# FlareSolverr's browser is Debian's, no older than the floor, and checks
# certificates (images/flaresolverr).
if profile_on flaresolverr; then
  chromium_floor="$(sed -n 's/^ARG CHROMIUM_FLOOR=//p' images/flaresolverr/Dockerfile)"
  chromium_have="$(pm exec media-flaresolverr dpkg-query -W -f='${Version}' chromium 2>/dev/null)"
  if [[ -z "${chromium_have}" ]]; then
    bad "FlareSolverr has no chromium package to read: is it running?"
  elif ! dpkg --compare-versions "${chromium_have}" ge "${chromium_floor}"; then
    bad "FlareSolverr runs Chromium ${chromium_have}, older than ${chromium_floor}, so it runs an image not built from images/flaresolverr: make build, then make up"
  elif pm exec media-flaresolverr grep -qE 'ignore-(certificate|ssl)-errors' /app/utils.py; then
    bad "FlareSolverr's browser ignores certificate errors: it runs an image not built from images/flaresolverr: make build, then make up"
  else
    pass "FlareSolverr runs Chromium ${chromium_have}, no older than images/flaresolverr's floor, and its browser checks certificates"
  fi
fi

qbt="http://${VM_MEDIA_HOST}:8080/api/v2/app/preferences"
qbt_anon="$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${qbt}")"
qbt_prefs="$(curl -fsS -m 10 -H @- "${qbt}" <<<"Authorization: Bearer ${QBITTORRENT_API_KEY}" 2>/dev/null)"
if [[ "${qbt_anon}" == "403" && -n "${qbt_prefs}" ]]; then
  pass "qBittorrent refuses anonymous API calls and takes the key from .env"
  iface="$(printf '%s' "${qbt_prefs}" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("current_network_interface",""))')"
  [[ "${iface}" == "wg0" ]] \
    && pass "qBittorrent is bound to wg0" \
    || bad "qBittorrent is bound to '${iface}', not wg0: scripts/seed.sh seeds it"
  # The refusal above is this VM's own connection's, which says nothing of
  # the addresses qBittorrent's bypasses let in: the namespace's loopback,
  # or a subnet it is told to trust, the Pi's among them. So both are read
  # from its preferences.
  bypass="$(printf '%s' "${qbt_prefs}" | python3 -c 'import json,sys; p=json.load(sys.stdin); print(" ".join(k for k in ("bypass_local_auth", "bypass_auth_subnet_whitelist_enabled") if p.get(k) is not False))' 2>/dev/null || echo "unreadable preferences")"
  [[ -z "${bypass}" ]] \
    && pass "qBittorrent asks every address to log in, localhost and the LAN included" \
    || bad "qBittorrent lets some addresses in without a login (${bypass}): stop it and run sudo ./scripts/seed.sh --converge"
  if seeding_out="$("${ROOT}/scripts/qbittorrent-seeding.sh" --check 2>&1)"; then
    while IFS= read -r line; do pass "${line#OK    }"; done < <(grep '^OK' <<<"${seeding_out}")
    printf '%s\n' "${seeding_out}" | grep '^note' | sed 's/^/      /'
  else
    bad "qBittorrent's seeding fails its check:"
    printf '%s\n' "${seeding_out}" | sed 's/^/      /'
  fi
else
  bad "qBittorrent: anonymous ${qbt_anon}, and the .env API key was $([[ -n "${qbt_prefs}" ]] || echo "not ")accepted"
fi

# The download side's wiring, as config/static/downloads/downloads.yaml
# declares it: each login, category, root folder, client, application and
# indexer, what reached each *arr from Prowlarr, Profilarr's quality and
# Bazarr's subtitles.
if downloads_out="$("${ROOT}/scripts/downloads.sh" --check 2>&1)"; then
  pass "the download side is as config/static/downloads/downloads.yaml declares it, $(grep -c '^OK' <<<"${downloads_out}") checks"
  grep '^note' <<<"${downloads_out}" | sed 's/^/      /' || true
else
  bad "the download side differs from config/static/downloads/downloads.yaml:"
  grep -v '^OK' <<<"${downloads_out}" | sed 's/^/      /'
fi

# Each setup that goes to whoever opens its app first is done, as the
# firstrun step leaves it: an open one hands the app to the first comer, and
# Seerr's makes them its owner (scripts/firstrun.sh). Each answers its state
# to anyone.
field() {
  curl -s -m 10 "$1" | python3 -c 'import json, sys; print(json.dumps(json.load(sys.stdin).get(sys.argv[1])))' "$2" 2>/dev/null
}
# Seerr sends each Jellyfin password typed at it to the address its settings
# hold, which whoever reached its setup first gave it.
seerr_jellyfin() {
  local at
  at="$(curl -s -m 10 -H @- "http://${VM_MEDIA_HOST}:5055/api/v1/settings/jellyfin" <<<"X-Api-Key: ${SEERR_API_KEY:-}" | python3 -c '
import json, sys
j = json.load(sys.stdin)
at = "http%s://%s:%s%s" % ("s" if j["useSsl"] else "", j["ip"], j["port"], j["urlBase"])
print("ours" if at in sys.argv[1:] else ascii(at)[:200])' "http://jellyfin:8096" "http://${VM_MEDIA_HOST}:8096" 2>/dev/null)"
  case "${at}" in
    ours) pass "Seerr signs people in at this VM's Jellyfin" ;;
    "") bad "Seerr did not show SEERR_API_KEY which Jellyfin it signs people in at: make firstrun" ;;
    *) bad "Seerr sends each Jellyfin password typed at it to ${at}, not this VM's Jellyfin: make firstrun says how to start it again" ;;
  esac
}
for app in requests stats iptv; do
  profile_on "${app}" || continue
  case "${app}" in
    requests) name=Seerr url="http://${VM_MEDIA_HOST}:5055/api/v1/settings/public" key=initialized want=true ;;
    stats) name=Jellystat url="http://${VM_MEDIA_HOST}:3000/auth/isConfigured" key=state want=2 ;;
    iptv) name=Dispatcharr url="http://${VM_MEDIA_HOST}:9191/api/accounts/initialize-superuser/" key=superuser_exists want=true ;;
  esac
  got="$(field "${url}" "${key}")"
  if [[ "${got}" == "${want}" ]]; then
    pass "${name}'s setup is done, and open to no one"
    [[ "${app}" != requests ]] || seerr_jellyfin
  elif [[ -z "${got}" ]]; then
    bad "${name} did not answer its setup's state at ${url}"
  else
    bad "${name}'s setup is open to whoever opens it first (${key} ${got}): make firstrun"
  fi
done

if profile_on tdarr; then
  tdarr_url="http://${VM_MEDIA_HOST}:8265/api/v2/cruddb"
  tdarr_body='{"data":{"collection":"NodeJSONDB","mode":"getAll"}}'
  tdarr_anon="$(curl -s -o /dev/null -w '%{http_code}' -m 10 -H 'Content-Type: application/json' -d "${tdarr_body}" "${tdarr_url}")"
  tdarr_keyed="$(curl -s -o /dev/null -w '%{http_code}' -m 10 -H 'Content-Type: application/json' -H @- -d "${tdarr_body}" \
                   "${tdarr_url}" <<<"x-api-key: ${TDARR_API_KEY}")"
  if [[ "${tdarr_anon}" == "401" && "${tdarr_keyed}" == "200" ]]; then
    pass "Tdarr refuses anonymous API calls and takes the key from .env"
    tdarr_libraries="$(curl -s -m 10 -H 'Content-Type: application/json' -H @- \
                         -d '{"data":{"collection":"LibrarySettingsJSONDB","mode":"getAll"}}' "${tdarr_url}" \
                         <<<"x-api-key: ${TDARR_API_KEY}" | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))' 2>/dev/null)"
    [[ "${tdarr_libraries:-0}" != 0 ]] || note "Tdarr holds no library, so it transcodes nothing: make firstrun adds Movies and Shows"
    # The key travels to every script here, and must not sign in as admin,
    # as it did on a server made before 3.12.00. The body comes on stdin.
    tdarr_admin="$(python3 -c 'import json, sys; print(json.dumps({"username": "admin", "password": sys.stdin.read().rstrip("\n")}))' \
                     <<<"${TDARR_API_KEY}" |
                   curl -s -o /dev/null -w '%{http_code}' -m 10 -H 'Content-Type: application/json' -d @- \
                     "http://${VM_MEDIA_HOST}:8265/api/v2/public/auth/login")"
    case "${tdarr_admin}" in
      401) pass "Tdarr's admin does not sign in with the API key" ;;
      200) bad "Tdarr's admin signs in with TDARR_API_KEY, so whoever holds the key is its administrator: make firstrun gives it TDARR_ADMIN_PASSWORD" ;;
      *) bad "Tdarr answered ${tdarr_admin} to admin's sign-in with the key (want 401)" ;;
    esac
  else
    bad "Tdarr: anonymous ${tdarr_anon}, with the .env key ${tdarr_keyed} (want 401 and 200)"
  fi
  # Monaco, the editor its plugin and flow pages open, comes from Tdarr
  # itself, not jsDelivr (images/tdarr): its page asks for /monaco/vs, whose
  # loader answers as JavaScript, as the gateway's nosniff requires.
  tdarr_ui="http://${VM_MEDIA_HOST}:8265"
  tdarr_js="$(curl -s -m 10 "${tdarr_ui}/" | grep -oE 'static/js/main\.[0-9a-f]+\.js' | head -1)"
  tdarr_loader="$(curl -s -o /dev/null -w '%{http_code} %{content_type}' -m 10 "${tdarr_ui}/monaco/vs/loader.js")"
  if [[ -z "${tdarr_js}" ]]; then
    bad "Tdarr's page at / names no static/js/main script for this check to read"
  elif grep -q 'cdn\.jsdelivr\.net' < <(curl -s -m 30 "${tdarr_ui}/${tdarr_js}"); then
    bad "Tdarr's page asks jsDelivr for Monaco: it runs an image not built from images/tdarr: make build, then make up"
  elif [[ "${tdarr_loader}" != "200 "*javascript* ]]; then
    bad "Tdarr answers Monaco's loader with ${tdarr_loader:-nothing}, not 200 and JavaScript"
  else
    pass "Tdarr serves Monaco itself, and its page names no jsDelivr"
  fi
fi

# autobrr's onboarding makes its one account for whoever opens it first
# (internal/http/auth.go at v1.94.0). autobrr-account.sh makes it first, and
# then the key, each scope of which a read here proves.
if profile_on autobrr; then
  autobrr_onboard="$(curl -s -m 10 -w ' %{http_code}' "http://${VM_MEDIA_HOST}:7474/api/auth/onboard")" || autobrr_onboard=""
  case "${autobrr_onboard}" in
    *"already registered"*" 503") pass "autobrr has its account, so its onboarding makes no other" ;;
    *" 204") bad "autobrr offers its onboarding, which makes the account for whoever opens it first: make up makes AUTOBRR_USER's before it starts autobrr" ;;
    *) bad "autobrr did not answer /api/auth/onboard at ${VM_MEDIA_HOST}:7474: ${autobrr_onboard:-no answer}" ;;
  esac
  if [[ -z "${AUTOBRR_API_KEY:-}" ]]; then
    bad "AUTOBRR_API_KEY is empty, so make seeding and Homarr cannot read autobrr: make reload makes it as AUTOBRR_USER"
  else
    autobrr_reads=""
    for path in filters indexer feeds release/stats; do
      # The key on curl's standard input, as a header file, never an argument.
      autobrr_reads+="$(curl -s -o /dev/null -w '%{http_code}' -m 10 -H @- \
        "http://${VM_MEDIA_HOST}:7474/api/${path}" <<<"X-API-Token: ${AUTOBRR_API_KEY}") "
    done
    case "${autobrr_reads}" in
      "200 200 200 200 ") pass "AUTOBRR_API_KEY reads autobrr's filters, indexers, feeds and release statistics" ;;
      *401*) bad "autobrr refuses AUTOBRR_API_KEY: make reload makes another as AUTOBRR_USER" ;;
      *403*) bad "AUTOBRR_API_KEY lacks a scope of filters:read, indexers:read, feeds:read and releases:read (${autobrr_reads% }): make reload replaces it" ;;
      *) bad "autobrr answered AUTOBRR_API_KEY's reads with ${autobrr_reads% }" ;;
    esac
  fi
fi

# Aurral's onboarding makes an administrator of whoever completes it first,
# and until then its folder browser answers anyone (backend/routes/
# onboarding.ts and filesystem.ts at v3.5.2). aurral.sh completes it on a
# one-off before Aurral serves. Its image has no cloudflared, so a share link
# opens no tunnel past the gateway, and limits wrong passwords at its Subsonic
# API (images/aurral). Its sources, security and Lidarr plugin are as aurral.sh
# gives them, each tested through Aurral.
if profile_on aurral; then
  aurral_boot="$(curl -s -m 10 "http://${VM_MEDIA_HOST}:3001/api/health/bootstrap")" || aurral_boot=""
  case "${aurral_boot}" in
    *'"onboardingRequired":false'*) pass "Aurral's onboarding is done, so it makes no other administrator" ;;
    *'"onboardingRequired":true'*) bad "Aurral offers its onboarding, which makes an administrator of whoever completes it first: make up completes it before Aurral serves" ;;
    *) bad "Aurral did not answer /api/health/bootstrap at ${VM_MEDIA_HOST}:3001: ${aurral_boot:-no answer}" ;;
  esac
  if ! pm container exists media-aurral; then
    bad "media-aurral does not exist, so its image is unchecked: make up"
  else
    if aurral_tunnel="$(pm exec media-aurral sh -c 'command -v cloudflared' 2>/dev/null)"; then
      bad "Aurral holds cloudflared at ${aurral_tunnel}, by which a share link opens a tunnel past the gateway: it runs an image not built from images/aurral: make build, then make up"
    else
      pass "Aurral has no cloudflared, so no share link opens a tunnel past the gateway"
    fi
    if pm exec media-aurral sh -c 'test -s /app/backend/dist/estate-subsonic-guard.mjs && grep -qF "from\"./estate-subsonic-guard.mjs\"" /app/backend/dist/*.mjs' >/dev/null 2>&1; then
      pass "Aurral's Subsonic API runs the estate's limit, 429 after ten wrong passwords from an address in a quarter hour"
    else
      bad "Aurral's Subsonic API runs without the estate's limit, so it takes 20,000 password guesses an hour from one address: it runs an image not built from images/aurral: make build, then make up"
    fi
  fi
  if aurral_out="$("${ROOT}/scripts/aurral.sh" --check 2>&1)"; then
    pass "Aurral's sources, security and Lidarr plugin are as aurral.sh gives them, $(grep -c '^OK' <<<"${aurral_out}") checks"
    while IFS= read -r line; do
      note "${line#note  }"
    done < <(grep '^note ' <<<"${aurral_out}")
  else
    bad "Aurral differs from what aurral.sh gives it:"
    grep -v '^OK' <<<"${aurral_out}" | sed 's/^/      /'
  fi
fi

# Audiobookshelf's /init makes a root account for whoever asks first while it
# has none (server/Server.js at v3.0.1). audiobookshelf.sh makes it on a
# one-off before Audiobookshelf serves, and the gateway refuses /init to
# everyone. Its web client serves at the root of its host, as its image is
# built (images/audiobookshelf). Its sign-in, its covers and its library are
# as audiobookshelf.sh gives them, its Authentik button followed to Authentik.
if profile_on audiobooks; then
  abs_status="$(curl -s -m 10 "http://${VM_MEDIA_HOST}:13378/status")" || abs_status=""
  case "${abs_status}" in
    *'"isInit":true'*) pass "Audiobookshelf has its root account, so /init makes no other" ;;
    *'"isInit":false'*) bad "Audiobookshelf has no root account, so /init makes one for whoever asks first: make up makes it before Audiobookshelf serves" ;;
    *) bad "Audiobookshelf did not answer /status at ${VM_MEDIA_HOST}:13378: ${abs_status:-no answer}" ;;
  esac
  abs_home="$(curl -s -m 10 -o /dev/null -w '%{redirect_url}' "http://${VM_MEDIA_HOST}:13378/")" || abs_home=""
  if [[ "${abs_home%%\?*}" == "http://${VM_MEDIA_HOST}:13378/login" ]]; then
    pass "Audiobookshelf's web client serves at the root of its host"
  else
    bad "Audiobookshelf's home leads to ${abs_home:-nowhere}, not /login: it runs an image not built from images/audiobookshelf: make build, then make up"
  fi
  if abs_out="$("${ROOT}/scripts/audiobookshelf.sh" --check 2>&1)"; then
    pass "Audiobookshelf's sign-in, covers and library are as audiobookshelf.sh gives them, $(grep -c '^OK' <<<"${abs_out}") checks"
    while IFS= read -r line; do
      note "${line#note  }"
    done < <(grep '^note ' <<<"${abs_out}")
  else
    bad "Audiobookshelf differs from what audiobookshelf.sh gives it:"
    grep -v '^OK' <<<"${abs_out}" | sed 's/^/      /'
  fi
fi

# qui's setup page makes its one account for whoever opens it first
# (internal/api/handlers/auth.go at v1.40.0). qui-account.sh makes it first.
if profile_on qui; then
  qui_setup="$(curl -s -m 10 "http://${VM_MEDIA_HOST}:7476/api/auth/check-setup")" || qui_setup=""
  case "${qui_setup}" in
    *'"setupRequired":false'*) pass "qui has its account, so its setup page makes no other" ;;
    *'"setupRequired":true'*) bad "qui serves its setup page, which makes the account for whoever opens it first: ./scripts/qui-account.sh makes QUI_USER's" ;;
    *) bad "qui did not answer /api/auth/check-setup at ${VM_MEDIA_HOST}:7476: ${qui_setup:-no answer}" ;;
  esac
  # Its session secret: root's file, its group's to read, as host-prep.sh
  # writes it from .env, read by the qui running now, and in no container's
  # environment, which inspect hands to whoever reads the API.
  qui_file=/etc/selfhost-media/qui_session_secret
  qui_state="$(stat -c '%U %g %a' "${qui_file}" 2>/dev/null)"
  if [[ "${qui_state}" != "root ${PGID} 440" ]]; then
    bad "qui's session secret in ${qui_file} is not root's, group ${PGID}, 0440 (${qui_state:-missing}): make reload, whose host step writes it"
  else
    # .env's secret from the environment load_env exported, never an argument.
    mapfile -t every < <(pm ps -aq --filter name='^media-')
    qui_seen="$({ (( ${#every[@]} )) && pm inspect "${every[@]}"; } |
      python3 -I -c '
import json, os, sys
secret = os.environ.get("QUI_SESSION_SECRET", "").strip()
print("same" if secret and open(sys.argv[1]).read() == secret + "\n" else "differ")
data = sys.stdin.read()
print(", ".join("%s as %s" % (c["Name"].lstrip("/"), name)
                for c in (json.loads(data) if data.strip() else [])
                for name, _, value in (pair.partition("=") for pair in c["Config"]["Env"] or [])
                if secret and value.strip() == secret))
' "${qui_file}")"
    qui_started="$(pm inspect -f '{{.State.StartedAt.Unix}}' media-qui 2>/dev/null)"
    if [[ "$(head -n1 <<<"${qui_seen}")" != same ]]; then
      bad "${qui_file} is not .env's QUI_SESSION_SECRET: make reload writes it, and recreates qui on it"
    elif [[ -n "$(sed -n 2p <<<"${qui_seen}")" ]]; then
      bad "qui's session secret is in a container's environment, which inspect hands to whoever reads the API: $(sed -n 2p <<<"${qui_seen}")"
    elif [[ "${qui_started}" =~ ^[0-9]+$ ]] && (( qui_started < $(stat -c %Y "${qui_file}") )); then
      bad "media-qui started before its session secret last changed, so it holds the old one: make reload recreates it"
    else
      pass "qui reads .env's session secret from ${qui_file}, root's and its group's to read, and no container's environment carries it"
    fi
  fi
fi

jf="$(curl -s -o /dev/null -w '%{http_code}' -m 10 "http://${VM_MEDIA_HOST}:8096/health")"
[[ "${jf}" == "200" ]] && pass "Jellyfin answers /health" || bad "Jellyfin /health answered ${jf}"

if plugins_out="$("${ROOT}/scripts/jellyfin-plugins.sh" --check 2>&1)"; then
  pass "Jellyfin's pinned plugins match .env, and no other is in its plugins directory: Intro Skipper $([[ "${JELLYFIN_INTRO_SKIPPER:-true}" == true ]] && echo installed || echo absent)"
  printf '%s\n' "${plugins_out}" | grep '^skip' | sed 's/^/      /'
else
  bad "Jellyfin's pinned plugins fail their check:"
  printf '%s\n' "${plugins_out}" | sed 's/^/      /'
fi

if [[ -n "${JELLYFIN_SSO_CLIENT_SECRET:-}" ]]; then
  if sso_out="$("${ROOT}/scripts/jellyfin-sso.sh" --check 2>&1)"; then
    pass "Jellyfin signs in through Authentik: the pinned plugin, the provider, its accounts, the button, Quick Connect, discovery and the frame its page after Authentik needs"
  else
    bad "Jellyfin's single sign-on fails its check:"
    printf '%s\n' "${sso_out}" | grep -v '^OK' | sed 's/^/      /'
  fi
fi

if profile_on homarr; then
  if dash_out="$("${ROOT}/scripts/homarr.sh" --check 2>&1)"; then
    pass "Homarr is as config/static/homarr/dashboard.yaml declares it, signs in through Authentik alone and reaches its discovery document"
    printf '%s\n' "${dash_out}" | grep '^skip' | sed 's/^/      /' || true
  else
    bad "Homarr fails its check:"
    printf '%s\n' "${dash_out}" | grep -v '^OK' | sed 's/^/      /'
  fi
  # The boards' icons come from Homarr itself, not jsDelivr (images/homarr):
  # its sign-in page names no jsDelivr, and every icon the declaration names
  # answers from its own origin.
  hm="http://${VM_MEDIA_HOST}:7575"
  mapfile -t icons < <(grep -oE '/icons/dashboard-icons/[a-z]+/[a-z0-9._-]+' config/static/homarr/dashboard.yaml | sort -u)
  unserved=()
  for icon in "${icons[@]}"; do
    [[ "$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${hm}${icon}")" == 200 ]] || unserved+=("${icon}")
  done
  login="$(curl -s -m 20 "${hm}/auth/login")"
  if (( ${#icons[@]} == 0 || ${#unserved[@]} )); then
    bad "Homarr does not serve ${unserved[*]:-the icons config/static/homarr/dashboard.yaml names}, so it runs an image not built from images/homarr: make build, then make up"
  elif [[ -z "${login}" ]] || grep -q 'cdn\.jsdelivr\.net' <<<"${login}"; then
    bad "Homarr's sign-in page ${login:+names jsDelivr}${login:-did not answer}, so it runs an image not built from images/homarr: make build, then make up"
  else
    pass "Homarr serves the boards' ${#icons[@]} icons itself, and its sign-in page names no jsDelivr"
  fi
  # Each negative probe's control: the same probe reaches Homarr by name on
  # the same network.
  if probe media_ingress "wget -q -T 5 -O /dev/null http://homarr:7575/api/health/live"; then
    probe media_ingress "nc -z -w 5 ${PI_LAN_IP} 443" \
      && bad "a container on media_ingress opened ${PI_LAN_IP}:443: the exception for Homarr is wider than its address" \
      || pass "media_ingress reaches the Pi's 443 from Homarr's address alone"
  else
    bad "a probe on media_ingress cannot reach Homarr, so the Pi's 443 check has no control"
  fi
  if probe media_apps "wget -q -T 5 -O /dev/null http://homarr:7575/api/health/live"; then
    # Valkey's protected mode answers DENIED, never PONG, off loopback.
    probe media_apps "printf 'PING\r\n' | nc -w 3 homarr 6379 | grep -q PONG" \
      && bad "Homarr's Valkey answers on media_apps" \
      || pass "Homarr's Valkey refuses media_apps"
  else
    bad "a probe on media_apps cannot reach Homarr, so the Valkey check has no control"
  fi
fi

# The Dozzle agent.
# The agent does what any hub holding the pair asks, writes included, so what
# keeps it a reader is its socket proxy's policy: each read it makes answers,
# and every write and every other read is refused, asked here through the
# proxy's own socket. The proxy renders its policy into /tmp/haproxy.cfg at
# each start, so one changed since the last start passes every probe while it
# sits unread. Then the agent itself: it must serve this .env's pair and
# refuse a client that holds none, which Dozzle's image would otherwise
# accept with the pair built into every copy of it.
if profile_on logs; then
  agent_cfg="$(timeout 20 podman exec media-dozzle-socket-proxy cat /tmp/haproxy.cfg </dev/null 2>/dev/null)"
  if [[ -z "${agent_cfg}" ]]; then
    bad "whether the agent's socket proxy runs this checkout's policy is unverified: /tmp/haproxy.cfg could not be read in media-dozzle-socket-proxy"
  elif [[ "${agent_cfg}" != "$(cat config/static/socket-proxy/dozzle-agent.cfg)" ]]; then
    bad "media-dozzle-socket-proxy started from another policy than config/static/socket-proxy/dozzle-agent.cfg: sudo ../tools/stack.sh . restart dozzle-socket-proxy"
  else
    pass "the agent's socket proxy runs config/static/socket-proxy/dozzle-agent.cfg as it stands"
  fi
  agent_sock="$(pm volume inspect -f '{{.Mountpoint}}' media_dozzle_socket 2>/dev/null)/docker.sock"
  some="$(pm ps -q --filter name='^media-dozzle-agent$' 2>/dev/null)"
  if [[ ! -S "${agent_sock}" || -z "${some}" ]]; then
    bad "the agent's socket proxy was not probed: no socket at ${agent_sock}, or no media-dozzle-agent to probe with"
  else
    # Each request through the socket, its status printed. 000 when none came.
    policy="$(python3 -I - "${agent_sock}" "${some}" <<'POLICY'
import http.client, socket, sys
path, cid = sys.argv[1:3]
class Unix(http.client.HTTPConnection):
    def __init__(self): super().__init__("docker", timeout=10)
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX); self.sock.settimeout(10); self.sock.connect(path)
def ask(method, target):
    c = Unix()
    try:
        c.putrequest(method, target, skip_host=True, skip_accept_encoding=True)
        c.putheader("Host", "docker")
        c.endheaders()
        r = c.getresponse()
        return r.status, r.getheader("Api-Version")
    except OSError:
        return 0, None
    finally:
        c.close()
# At the version the API says it serves, as Dozzle's client negotiates it:
# 1.41 from Podman 5.4.2, which serves a newer path as well (observed).
v = "v" + (ask("HEAD", "/_ping")[1] or "1.41")
allowed = ["HEAD /_ping", "GET /%s/version", "GET /%s/info", "GET /%s/containers/json",
           "GET /%s/containers/{agent}/json", "GET /%s/containers/{agent}/logs?stdout=1&tail=1",
           "GET /%s/containers/{agent}/stats?stream=0", "GET /%s/events?since=0&until=1"]
refused = ["POST /%s/containers/{agent}/stop", "POST /%s/containers/{agent}/exec",
           "POST /%s/containers/{agent}/attach", "DELETE /%s/containers/{agent}",
           "GET /%s/containers/{agent}/archive?path=/etc/hostname", "GET /%s/containers/{agent}/export",
           "POST /%s/images/create?fromImage=alpine", "POST /%s/images/prune", "GET /%s/images/json",
           "GET /%s/system/df", "GET /%s/networks", "GET /%s/volumes",
           "GET /%s/containers/{agent}%%2fjson"]
for want, lines in (("allowed", allowed), ("refused", refused)):
    for line in lines:
        method, target = line.split(" ", 1)
        target = (target % v if "%s" in target else target).replace("{agent}", cid)
        print(want, ask(method, target)[0], line.replace("%s", v))
POLICY
)"
    wrong="$(awk '($1 == "allowed" && $2 != 200) || ($1 == "refused" && $2 != 403)' <<<"${policy}")"
    if [[ -z "${policy}" ]]; then
      bad "the agent's socket proxy was not probed: python3 printed nothing"
    elif [[ -n "${wrong}" ]]; then
      bad "the agent's socket proxy answers otherwise than its policy:"
      printf '%s\n' "${wrong}" | sed 's/^/      /'
    else
      pass "the agent's socket proxy serves the list, a container's json, logs and stats, events, ping, version and info, and refuses stop, exec, attach, delete, archive, export, pull, prune, images, disk usage, networks and volumes"
    fi
  fi
  # The pair as host-prep.sh wrote it, then as the agent serves it.
  pair_dir=/etc/selfhost-media/dozzle-pair
  pair_state="$(stat -c '%U %a' "${pair_dir}" "${pair_dir}/cert.pem" "${pair_dir}/key.pem" 2>/dev/null | tr '\n' ' ')"
  if [[ "${pair_state}" != "root 700 root 644 root 600 " ]]; then
    bad "the agent's pair in ${pair_dir} is not root's, 0700 with the key 0600 (${pair_state:-missing}): make reload, whose host step writes it"
  fi
  # The pair from the environment load_env exported, never an argument, which
  # every local account can read in /proc.
  tls="$(python3 -I - "${VM_MEDIA_HOST}" "${pair_dir}" <<'TLS'
import base64, os, socket, ssl, sys, tempfile
host, folder = sys.argv[1:3]
cert, key = os.environ.get("DOZZLE_AGENT_CERT", ""), os.environ.get("DOZZLE_AGENT_KEY", "")
def pem(value, kind):
    body = base64.b64encode(base64.b64decode(value)).decode()
    return "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (kind, "\n".join(body[i:i + 64] for i in range(0, len(body), 64)), kind)
try:
    files = [open(os.path.join(folder, n)).read() for n in ("cert.pem", "key.pem")]
except OSError:
    files = None
print("files", "same" if files == [pem(cert, "CERTIFICATE"), pem(key, "PRIVATE KEY")] else "differ")
with tempfile.TemporaryDirectory() as tmp:
    cpath, kpath = os.path.join(tmp, "c.pem"), os.path.join(tmp, "k.pem")
    open(cpath, "w").write(pem(cert, "CERTIFICATE"))
    with os.fdopen(os.open(kpath, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
        f.write(pem(key, "PRIVATE KEY"))
    for who in ("bare", "paired"):
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.check_hostname = False
        ctx.load_verify_locations(cpath)
        ctx.set_alpn_protocols(["h2"])
        if who == "paired":
            ctx.load_cert_chain(cpath, kpath)
        try:
            with socket.create_connection((host, 7007), timeout=10) as raw, ctx.wrap_socket(raw) as s:
                s.sendall(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n")
                s.settimeout(5)
                print(who, "answered" if s.recv(9) else "closed")
        except ssl.SSLCertVerificationError as e:
            print(who, "foreign", e.verify_message)
        except ssl.SSLError as e:
            print(who, "refused", e.reason)
        except OSError as e:
            print(who, "unreachable", e)
TLS
)"
  if [[ "${tls}" != *"files same"* ]]; then
    bad "the agent's pair in ${pair_dir} is not .env's DOZZLE_AGENT_CERT and DOZZLE_AGENT_KEY: make reload"
  fi
  case "${tls}" in
    *"bare refused"*"paired answered"*) pass "the Dozzle agent on ${VM_MEDIA_HOST}:7007 serves .env's pair, answers a client holding it, and refuses one holding none" ;;
    *"bare answered"*) bad "the Dozzle agent on ${VM_MEDIA_HOST}:7007 answered a client holding no certificate" ;;
    *foreign*) bad "the Dozzle agent on ${VM_MEDIA_HOST}:7007 serves another pair than .env's. It started before the pair changed, or without its files: make reload" ;;
    *) bad "the Dozzle agent on ${VM_MEDIA_HOST}:7007 did not answer as it should: $(tr '\n' ';' <<<"${tls}")" ;;
  esac
fi

# Daily, because a kernel or driver update can take the card from under
# Jellyfin, and it would then fail every transcode it was told to give it.
if [[ "${COMPOSE_FILE:-}" == *compose.gpu-nvidia.yaml* ]]; then
  if gpu_out="$("${ROOT}/scripts/jellyfin-transcode.sh" --check 2>&1)"; then
    pass "Jellyfin's card, $(sed -n 's/^OK    the card is //p' <<<"${gpu_out}"), does every codec .env gives it that could be tried on it"
    printf '%s\n' "${gpu_out}" | grep -E '^(skip|note)' | sed 's/^/      /'
  else
    bad "Jellyfin's transcoding on the NVIDIA card fails its check:"
    printf '%s\n' "${gpu_out}" | grep -Ev '^(OK|note)' | sed 's/^/      /'
  fi
fi

# Daily, as for Jellyfin: the model Inbox Zero asks for, still the one pinned,
# answering whole from the card, which an update or a transcode holding its
# memory can take from it.
if profile_on ollama; then
  if llm_out="$("${ROOT}/scripts/ollama.sh" --check 2>&1)"; then
    pass "Ollama's $(sed -n 's/^OK    \(inbox-zero answered on the card.*\)/\1/p' <<<"${llm_out}")"
  else
    bad "Ollama's model for Inbox Zero fails its check:"
    printf '%s\n' "${llm_out}" | grep -v '^OK' | sed 's/^/      /'
  fi
fi

# --- Proxmox's firewall around the VM -------------------------------------------
# Nothing on this VM filters what the host itself sends, and the Pi answers
# every LAN host on 80, so the Pi's 80 is refused this VM by Proxmox alone:
# it must time out, while the Pi's 443, which the same file grants, answers.
# The file also passes no IPv6 and no DHCP (docs/01-proxmox.md, section 6).
held="$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null | grep -F " ${VM_MEDIA_HOST}/")"
if [[ -z "${held}" ]]; then
  bad "${LAN_IF} does not hold ${VM_MEDIA_HOST}, the address Proxmox's firewall lets this VM send from"
elif grep -qw dynamic <<<"${held}"; then
  bad "${VM_MEDIA_HOST} is a DHCP lease on ${LAN_IF}: Proxmox's firewall for this VM passes no DHCP, so it will not renew. Fix the address (docs/01-proxmox.md, section 1)"
else
  pass "${VM_MEDIA_HOST} is fixed on ${LAN_IF}, as Proxmox's firewall for this VM requires"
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
own6="$(ip -6 -o addr show dev "${LAN_IF}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1)"
# An interface that is not there has no address either, and proves nothing.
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
    *)   bad "${tool}.${DOMAIN} answered this VM ${code}, not the gateway's 418: its recovery-refused does not name ${VM_MEDIA_HOST}, or the Pi has not run make reload since it was pulled (gateway/AGENTS.md section 8)" ;;
  esac
done
[[ ${#refused[@]} -eq 3 ]] && pass "the gateway refuses this VM its recovery tools: ${refused[*]} answer 418"

# --- the host -----------------------------------------------------------------
# Rootful Podman publishes a port by netavark's DNAT, which keeps the Pi's
# address, and relays nothing itself: a rootlessport, which would, means the
# stack runs where it should not.
if pgrep -x rootlessport >/dev/null; then
  bad "rootlessport is running: a published port is relayed, and inbound connections lose the Pi's address"
elif ! grep -qF "${VM_MEDIA_HOST}" < <(nft list table inet netavark 2>/dev/null); then
  bad "table inet netavark names no port at ${VM_MEDIA_HOST}: netavark publishes none of the stack's"
else
  pass "netavark DNATs the ports published at ${VM_MEDIA_HOST}, and no proxy relays them: they keep the source address"
fi
if nft list table inet media >/dev/null 2>&1; then
  if fw_out="$("${ROOT}/scripts/firewall.sh" --check 2>&1)"; then
    pass "table inet media is loaded and matches .env, as does /etc/nftables.conf, which nftables.service loads at boot"
  else
    bad "the firewall, as loaded or as persisted, is not what .env renders: sudo ./scripts/firewall.sh:"
    printf '%s\n' "${fw_out}" | sed 's/^/      /'
  fi
else
  bad "table inet media is not loaded: every published port is open to the LAN"
fi
[[ "$(stat -c %d "${DATA_ROOT}/torrents")" == "$(stat -c %d "${DATA_ROOT}/media")" ]] \
  && pass "torrents/ and media/ share a filesystem: imports are hardlinks" \
  || bad "torrents/ and media/ are on different filesystems: every import is a copy"
# CONFIG_ROOT and each folder above an app's are root's, and no app's folder
# is a link, so no container can redirect another's mount (host-prep.sh, the
# trees).
if loose="$(media_dirs | CONFIG_ROOT="${CONFIG_ROOT}" PGID="${PGID}" python3 -I -c '
import os, stat, sys
root, gid = os.path.normpath(os.environ["CONFIG_ROOT"]), int(os.environ["PGID"])
apps = {os.path.normpath(p) for p in sys.stdin.read().splitlines() if p.startswith(root + "/")}
apps.add(root + "/.empty")
above = {root}
for d in apps:
    while (d := os.path.dirname(d)) != root:
        above.add(d)
for path in sorted(above | apps):
    try:
        st = os.stat(path) if path == root else os.lstat(path)
    except FileNotFoundError:
        print(f"{path} is missing")
        continue
    if stat.S_ISLNK(st.st_mode):
        print(f"{path} is a link")
    elif not stat.S_ISDIR(st.st_mode):
        print(f"{path} is not a folder")
    elif path in above and (st.st_uid, st.st_gid, stat.S_IMODE(st.st_mode)) != (0, gid, 0o750):
        print(f"{path} is {st.st_uid}:{st.st_gid} at {stat.S_IMODE(st.st_mode):o}, not 0:{gid} at 750")
')" && [[ -z "${loose}" ]]; then
  pass "CONFIG_ROOT and each folder above an app's are root's, and no app's folder is a link: no container can redirect another's mount"
else
  bad "the config tree is not as host-prep.sh leaves it, so a container may redirect another's mount: make reload"
  [[ -z "${loose}" ]] || printf '%s\n' "${loose}" | sed 's/^/      /'
fi
# DATA_ROOT, each folder below it that holds another and each folder below
# those are root's, and none host-prep.sh makes is a link. A container's start
# that gave one of them to PUID would let a container rename what is in it.
if loose="$(media_dirs | DATA_ROOT="${DATA_ROOT}" PGID="${PGID}" python3 -I -c '
import os, stat, sys
root, gid = os.path.normpath(os.environ["DATA_ROOT"]), int(os.environ["PGID"])
made = {os.path.normpath(p) for p in sys.stdin.read().splitlines() if p.startswith(root + "/")}
holding = set()
for d in made:
    while (d := os.path.dirname(d)) != root:
        holding.add(d)
want = {d: 0o2775 for d in made if os.path.dirname(d) != root}
want.update({d: 0o3775 for d in holding})
want[root] = 0o2755
for path in sorted(want.keys() | made):
    try:
        st = os.stat(path) if path == root else os.lstat(path)
    except FileNotFoundError:
        print(f"{path} is missing")
        continue
    if stat.S_ISLNK(st.st_mode):
        print(f"{path} is a link")
    elif not stat.S_ISDIR(st.st_mode):
        print(f"{path} is not a folder")
    elif path in want and (st.st_uid, st.st_gid, stat.S_IMODE(st.st_mode)) != (0, gid, want[path]):
        print(f"{path} is {st.st_uid}:{st.st_gid} at {stat.S_IMODE(st.st_mode):o}, not 0:{gid} at {want[path]:o}")
')" && [[ -z "${loose}" ]]; then
  pass "DATA_ROOT and each folder in it that holds another are root's, and no folder host-prep.sh makes is a link: no container can redirect another's mount"
else
  bad "the data tree is not as host-prep.sh leaves it, so a container may redirect another's mount: make reload"
  [[ -z "${loose}" ]] || printf '%s\n' "${loose}" | sed 's/^/      /'
fi

# --- backups ------------------------------------------------------------------
# A restore that stopped part-way leaves CONFIG_ROOT half restored, and
# backup.sh refuses every night until it is finished (MEDIA_RESTORE_STATE in
# lib.sh).
if [[ -e "${MEDIA_RESTORE_STATE}" ]]; then
  bad "a restore has not finished, and backup.sh refuses until it has: $(head -n1 "${MEDIA_RESTORE_STATE}"). Run it again (docs/05-operations.md, Backups)"
else
  pass "no restore is left unfinished"
fi
# The newest of backup.sh's finished archives, by the name it gives one only
# once it is whole (MEDIA_ARCHIVE in lib.sh). Within 27 hours: the timer
# fires at 03:15, up to twenty minutes late, and a run may take two hours and
# a quarter, so one still running when this test starts, by 05:50, leaves
# the last archive up to 26 and a half hours old. A backup that fails alerts
# by itself. One that stopped running (a timer disabled, a unit removed)
# alerts nothing, and this is where it shows.
newest="$(find "${BACKUP_DEST}" -maxdepth 1 -type f -name "${MEDIA_ARCHIVE}" -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n 1)"
if [[ -z "${newest}" ]]; then
  bad "no backup in ${BACKUP_DEST}: sudo make backup makes one, and media-backup.timer one each night"
else
  read -r stamp archive <<<"${newest}"
  hours=$(( ($(date +%s) - ${stamp%.*}) / 3600 ))
  if (( $(date +%s) - ${stamp%.*} < 27 * 3600 )); then
    pass "the newest backup, ${archive}, is ${hours}h old"
  else
    bad "the newest backup, ${archive}, is ${hours}h old: none has been made since. systemctl status media-backup.timer media-backup.service"
  fi
fi
# Its copy off the VM, by the marker backup-push.sh writes beside each
# archive it sent, and that archive's age. The push starts at 04:15, up to
# twenty minutes late, and may take two hours and a quarter, so 28 hours, as
# the personal VM allows its own.
if [[ -z "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
  note "BACKUP_OFFBOX_REMOTE is empty: every archive is on the Proxmox host's HDD, and goes with the host (docs/01-proxmox.md, section 4)"
elif [[ -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  bad "BACKUP_OFFBOX_REMOTE is set and BACKUP_AGE_RECIPIENT is not, so no push is installed and nothing leaves the VM: set it, then make reload"
else
  marker="$(find "${BACKUP_DEST}" -maxdepth 1 -type f -name "${MEDIA_ARCHIVE}.pushed" -printf '%f\n' 2>/dev/null | sort | tail -n 1)"
  if [[ -z "${marker}" ]]; then
    bad "no archive has been copied off the VM: sudo make backup-push"
  else
    made="$(stat -c %Y "${BACKUP_DEST}/${marker%.pushed}" 2>/dev/null || stat -c %Y "${BACKUP_DEST}/${marker}")"
    hours=$(( ($(date +%s) - made) / 3600 ))
    if (( $(date +%s) - made < 28 * 3600 )); then
      pass "the newest archive copied off the VM, ${marker%.pushed}, is ${hours}h old"
    else
      bad "the newest archive copied off the VM, ${marker%.pushed}, is ${hours}h old: the last push did not run, or failed. systemctl status media-backup-push.timer media-backup-push.service"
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

# The library disk's mounts and the card's driver, as setup's storage and
# gpu steps left them.
for step in storage gpu; do
  checked=0
  while IFS= read -r line; do
    checked=1
    case "${line}" in
      "OK    "*) pass "${line#OK    }" ;;
      "FAIL  "*) bad "${line#FAIL  }" ;;
      "note  "*) note "${line#note  }" ;;
      *) bad "scripts/${step}.sh --check: ${line}" ;;
    esac
  done < <("${ROOT}/scripts/${step}.sh" --check 2>&1)
  (( checked )) || bad "scripts/${step}.sh --check printed nothing, so its step is unchecked"
done

exit "${fail}"
