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
# never cross the forward chain. docs/04-security.md has that check, to run
# from a LAN client. Nor what stands in front on the Pi: the forward
# authentication bound to the personal group, which the gateway's make
# validate holds to its blueprint.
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

PROBE=docker.io/library/alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e
# Cloudflare's trace echoes the caller's address as "ip=...". Reached by
# address, so no resolver is involved in the answer. Overridable only to test
# this script against a stand-in internet.
TRACE="${SMOKE_TRACE_URL:-https://1.1.1.1/cdn-cgi/trace}"
trace_host="${TRACE#*://}"
trace_host="${trace_host%%/*}"
case "${trace_host}" in
  *:*) trace_port="${trace_host##*:}"; trace_host="${trace_host%:*}" ;;
  *) trace_port=443; [[ "${TRACE}" == http://* ]] && trace_port=80 ;;
esac
probe_out() { pm run --rm --cap-drop ALL --network "$1" "${PROBE}" sh -c "$2" 2>/dev/null; }
# Runs every LABEL=COMMAND at once in one probe container on NET and prints
# "LABEL STATUS" for each as it ends. The status is read inside the
# container, so a probe that never started (a missing network, say) prints
# nothing, which no caller reads as a block. Labels hold no space.
#   probe_each NET LABEL=COMMAND...
probe_each() {
  local net="$1" script="" pair
  shift
  for pair in "$@"; do
    script+="( ${pair#*=} >/dev/null 2>&1; echo \"${pair%%=*} \$?\" ) & "
  done
  pm run --rm --cap-drop ALL --network "${net}" "${PROBE}" sh -c "${script}wait" 2>/dev/null
}
trace_ip() { sed -n 's/^ip=//p'; }
# 0 when this VM opens ADDRESS:PORT, 1 when it is refused, 124 when nothing
# answers within six seconds.
host_connect() { timeout 6 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null; echo $?; }
# The same, from inside the account's network namespace, where the stack's
# bridges are, so a container's own address answers there as it would not on
# the VM.
netns_connect() {
  pm unshare --rootless-netns timeout 6 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null
  echo $?
}
running() { [[ "$(pm inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == true ]]; }
# Its arguments as one comma-separated list.
listed() { printf '%s, ' "$@" | sed 's/, $//'; }
# The base URL at which VM_PERSONAL_HOST serves a running container's PORT,
# as Podman publishes it now. Nothing, and a failure, when it does not.
#   app_url CONTAINER PORT
app_url() {
  local published
  published="$(pm inspect -f "{{if .State.Running}}{{range (index .HostConfig.PortBindings \"$2/tcp\")}}{{.HostPort}}{{end}}{{end}}" "$1" 2>/dev/null)"
  [[ -n "${published}" ]] && printf 'http://%s:%s' "${VM_PERSONAL_HOST}" "${published}"
}

# --- containers -------------------------------------------------------------
# Every service COMPOSE_PROFILES enables, but the run-only ones: the household
# job is never started by up, so it has no container to find, and its timer's
# last run, at the end, is its check. Read from the resolved model on stdin,
# which carries .env's secrets, so they reach no command line.
mapfile -t services < <(python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --format json 2>/dev/null |
  RUN_ONLY="${RUN_ONLY_PROFILES}" python3 -c '
import json, os, sys
run_only = set(os.environ["RUN_ONLY"].split())
for name, service in sorted(json.load(sys.stdin)["services"].items()):
    profiles = set(service.get("profiles") or ())
    if not profiles or not profiles <= run_only:
        print(name)
' 2>/dev/null)
if (( ${#services[@]} == 0 )); then
  bad "the stacks' model lists no services: the checks below did not run"
  exit 1
fi
for svc in "${services[@]}"; do
  state="$(pm inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "personal-${svc}" 2>/dev/null)"
  # systemd restarts a unit whose container exits (Restart=always), each time
  # a container of its own, so a crash loop slow enough reads as running, and
  # mostly as healthy. NRestarts counts systemd's own restarts. Any other
  # start, by hand, by make up or at boot, sets it back to 0.
  restarts="$(pm_ctl show -p NRestarts --value "personal-${svc}.service" 2>/dev/null)"
  started="$(pm inspect -f '{{.State.StartedAt.Unix}}' "personal-${svc}" 2>/dev/null)"
  if [[ "${state}" == running* ]] && (( ${restarts:-0} > 0 )) && [[ "${started}" =~ ^[0-9]+$ ]] \
     && (( $(date +%s) - started < 300 )); then
    bad "personal-${svc} exited and was restarted within five minutes (restart count ${restarts}): ../tools/stack.sh . logs ${svc}"
    continue
  fi
  case "${state}" in
    "running healthy") pass "personal-${svc} is running and healthy" ;;
    "running none") pass "personal-${svc} is running (no healthcheck)" ;;
    "running starting") bad "personal-${svc} is running but not yet healthy: run this again once it has settled" ;;
    "") bad "personal-${svc} does not exist: make up" ;;
    *) bad "personal-${svc} is ${state}" ;;
  esac
done

# --- egress, network by network ---------------------------------------------
# Every network PERSONAL_NETWORKS declares is probed for its class from a
# container with a dynamic address. personal_direct reaches the internet and
# DNS_SERVERS, and no other host at home. Every other network reaches nothing
# beyond its own bridge: the exceptions table inet personal_netns makes on
# personal_ingress are keyed to fixed addresses, and are proven from the
# containers holding them, further down. A network added to PERSONAL_NETWORKS
# is held to the second class until it is named here.
INTERNET=personal_direct

# The ports the stack publishes, as its running containers have them. The Pi
# is the one source table inet personal admits to them from the LAN. A
# container that reached one at the VM's own address would be inside an app
# without passing the gateway's forward authentication, so none may: it asks
# at the namespace's own copy of the VM's address, where nothing listens, and
# the VM's table refuses the account every private address besides.
mapfile -t published < <(for c in $(pm ps -q --filter 'name=^personal-'); do
    pm inspect -f '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostPort}}{{"\n"}}{{end}}{{end}}' "${c}"
  done 2>/dev/null | grep -E '^[0-9]+$' | sort -nu)
published_open=()
for port in "${published[@]}"; do
  if [[ "$(host_connect "${VM_PERSONAL_HOST}" "${port}")" == 0 ]]; then
    published_open+=("${port}")
  else
    bad "${VM_PERSONAL_HOST}:${port} is published but does not answer this VM, so whether a container reaches it is unverified"
  fi
done

# What a neighbour must not reach on a network with icc off: each port the
# fixed-address apps there publish, at the app's own address, and Wallos's
# php-fpm, published nowhere, whose FastCGI on 9000 runs code for whoever
# can send it, and which is why icc is off. Each target's control is that it
# answers inside the account's namespace, which reaches a container's
# address directly.
icc_targets=()
for row in "${PERSONAL_FIXED[@]}"; do
  IFS='|' read -r svc net address <<<"${row}"
  read -r up ports < <(pm inspect -f '{{.State.Running}} {{range $p, $b := .HostConfig.PortBindings}}{{$p}} {{end}}' "personal-${svc}" 2>/dev/null)
  [[ "${up:-}" == true ]] || continue
  [[ "${svc}" == wallos ]] && ports+=" 9000/tcp"
  for port in ${ports}; do
    port="${port%/tcp}"
    if [[ "$(netns_connect "${address}" "${port}")" == 0 ]]; then
      icc_targets+=("${net}|${address}:${port}")
    else
      bad "${svc} does not answer the account's namespace at ${address}:${port}, so whether a neighbour on ${net} reaches it is unverified"
    fi
  done
done

# The servers that hold an app's data, or its cache, and answer that app
# alone: container | port | network=address... Each must sit on internal
# networks only and publish nothing. Its own network reaches it, every other
# reaches none of its addresses.
backends=()
# A backend that publishes a port has failed for it here, and its pass below,
# for what reaches it, must not then say it publishes nothing.
declare -A backend_bound=()
for row in "${PERSONAL_DATABASES[@]}" "personal-ghostfolio-cache|valkey" "personal-inbox-zero-cache|valkey" \
           "personal-inbox-zero-kv|kv"; do
  IFS='|' read -r container engine _ <<<"${row}"
  case "${engine}" in
    postgres) port=5432 ;;
    valkey) port=6379 ;;
    kv) port=8079 ;;
    *) bad "smoke.sh knows no port for ${container}'s engine, ${engine}, so it was not checked"; continue ;;
  esac
  running "${container}" || continue
  nets="$(pm inspect -f '{{range $n, $v := .NetworkSettings.Networks}}{{$n}}={{$v.IPAddress}} {{end}}' "${container}" 2>/dev/null)"
  bindings="$(pm inspect -f '{{range $p, $b := .HostConfig.PortBindings}}{{$p}} {{end}}' "${container}" 2>/dev/null)"
  if [[ -n "${bindings// /}" ]]; then
    bad "${container} publishes ${bindings% } on the VM: a server that holds data answers its own app alone"
    backend_bound["${container}"]=1
  fi
  if [[ "${nets}" != *=[0-9]* ]]; then
    bad "${container} has no address on any network, so what reaches it was not checked"
    continue
  fi
  for pair in ${nets}; do
    internal=""
    for entry in "${PERSONAL_NETWORKS[@]}"; do
      IFS='|' read -r name _ _ flag _ <<<"${entry}"
      [[ "${name}" == "${pair%%=*}" ]] && internal="${flag}"
    done
    [[ "${internal}" == true ]] ||
      bad "${container} is on ${pair%%=*}, which is not an internal network of PERSONAL_NETWORKS"
  done
  backends+=("${container}|${port}|${nets}")
done

declare -A answers backend_own backend_far backend_lost
# One line for the probes LABEL... of the last probe_each: OK when every one
# was refused or timed out, FAIL naming each that connected, or that left no
# status and so proved nothing.
#   all_closed PASS-TEXT LEAK-TEXT LABEL...
all_closed() {
  local ok="$1" leak="$2" label shown
  local -a open=() lost=()
  shift 2
  for label in "$@"; do
    case "${label}" in
      internet) shown="the internet (${TRACE})" ;;
      dns) shown="DNS (one.one.one.one)" ;;
      *) shown="${label}" ;;
    esac
    case "${answers[${label}]:-}" in
      0) open+=("${shown}") ;;
      [1-9]*) ;;
      *) lost+=("${shown}") ;;
    esac
  done
  if (( ${#open[@]} )); then
    bad "${leak}: $(listed "${open[@]}")"
  elif (( ${#lost[@]} )); then
    bad "no status came back for $(listed "${lost[@]}") on ${net}, so whether it is closed is unverified"
  else
    pass "${ok}"
  fi
}

direct_ip="$(probe_out "${INTERNET}" "wget -q -T 10 -O - ${TRACE}" | trace_ip)"
if [[ -z "${direct_ip}" ]]; then
  bad "a probe on ${INTERNET} could not reach ${TRACE}, so every egress test below lacks its control"
else
  pass "${INTERNET} reaches the internet (${direct_ip}): the probes' control"
  home=("${PI_LAN_IP}:443" "${PI_LAN_IP}:3128" "${PI_LAN_IP}:80")
  for entry in "${PERSONAL_NETWORKS[@]}"; do
    IFS='|' read -r net _ _ _ _ icc <<<"${entry}"
    checks=("internet=wget -q -T 8 -O /dev/null ${TRACE}"
            "dns=timeout 8 nslookup one.one.one.one"
            "${PI_LAN_IP}:443=nc -z -w 5 ${PI_LAN_IP} 443"
            "${PI_LAN_IP}:3128=nc -z -w 5 ${PI_LAN_IP} 3128"
            "${PI_LAN_IP}:80=nc -z -w 5 ${PI_LAN_IP} 80")
    vm=()
    for port in "${published_open[@]}"; do
      vm+=("${VM_PERSONAL_HOST}:${port}")
      checks+=("${VM_PERSONAL_HOST}:${port}=nc -z -w 5 ${VM_PERSONAL_HOST} ${port}")
    done
    neighbours=()
    if [[ "${icc}" == false ]]; then
      for target in "${icc_targets[@]}"; do
        [[ "${target%%|*}" == "${net}" ]] || continue
        target="${target#*|}"
        neighbours+=("${target}")
        checks+=("${target}=nc -z -w 5 ${target/:/ }")
      done
    fi
    # Each backend from its own network by its address there, and from any
    # other at its first address: it listens on every one.
    for row in "${backends[@]}"; do
      IFS='|' read -r container port nets <<<"${row}"
      own=""
      for pair in ${nets}; do [[ "${pair%%=*}" == "${net}" ]] && own="${pair#*=}"; done
      far="${nets%% *}"
      far="${far#*=}"
      target="${own:-${far}}:${port}"
      checks+=("${target}=nc -z -w 5 ${target/:/ }")
    done

    answers=()
    while read -r label status; do
      answers["${label}"]="${status}"
    done < <(probe_each "${net}" "${checks[@]}")
    if (( ${#answers[@]} == 0 )); then
      bad "no probe ran on ${net}, so nothing about what it reaches is verified: podman network inspect ${net}, as the account"
      continue
    fi

    if [[ "${net}" == "${INTERNET}" ]]; then
      if [[ "${answers[dns]:-}" == 0 ]]; then
        pass "${net} resolves through DNS_SERVERS"
        # Proxmox lets this VM open the Pi's 443 and 3128, so table inet
        # personal alone refuses them to a dynamic address. The 80 both do,
        # and the Pi answers it to every other LAN host.
        all_closed "${net} reaches no host at home from a dynamic address: not the Pi's 443, 3128 or 80" \
          "${net} opened, from a dynamic address, a connection into the LAN" "${home[@]}"
      else
        bad "${net} cannot resolve through ${DNS_SERVERS}: the LAN check has no control"
      fi
    else
      all_closed "${net} has no way out: not the internet, not DNS, not the Pi" \
        "${net} reached beyond its bridge" internet dns "${home[@]}"
    fi
    (( ${#vm[@]} == 0 )) ||
      all_closed "${net} opens none of the stack's published ports at ${VM_PERSONAL_HOST}" \
        "a container on ${net} opened published ports at the VM's own address, reaching the app behind each without the gateway's forward authentication" "${vm[@]}"
    (( ${#neighbours[@]} == 0 )) ||
      all_closed "no container on ${net} reaches another: a probe there opens none of $(listed "${neighbours[@]}"), each of which answers this VM" \
        "a container on ${net} reached its neighbour" "${neighbours[@]}"

    for row in "${backends[@]}"; do
      IFS='|' read -r container port nets <<<"${row}"
      own=""
      for pair in ${nets}; do [[ "${pair%%=*}" == "${net}" ]] && own="${pair#*=}"; done
      far="${nets%% *}"
      far="${far#*=}"
      target="${own:-${far}}:${port}"
      case "${own:+own}:${answers[${target}]:-}" in
        own:0) backend_own["${container}"]+="${net} " ;;
        own:*) backend_lost["${container}"]+="${net} (its own network, by ${target}) " ;;
        :0) backend_far["${container}"]+="${net} " ;;
        :[1-9]*) ;;
        *) backend_lost["${container}"]+="${net} " ;;
      esac
    done
  done

  for row in "${backends[@]}"; do
    IFS='|' read -r container port _ <<<"${row}"
    if [[ -n "${backend_far[${container}]:-}" ]]; then
      # shellcheck disable=SC2086  # one network name per word
      bad "${container} answers ${port} on $(listed ${backend_far[${container}]}), beyond its own network"
    elif [[ -n "${backend_lost[${container}]:-}" ]]; then
      bad "${container}: no answer from ${backend_lost[${container}]% }, so whether its own network alone reaches its ${port} is unverified"
    elif [[ -z "${backend_own[${container}]:-}" ]]; then
      bad "${container} was reached from none of its own networks, so what reaches its ${port} is unverified"
    else
      # shellcheck disable=SC2086  # one network name per word
      pass "${container} answers ${port} on $(listed ${backend_own[${container}]}) alone$([[ -n "${backend_bound[${container}]:-}" ]] || echo ", and publishes nothing")"
    fi
  done
fi

# Valkey's password, asked from Ghostfolio's own network: every client there
# is Ghostfolio, and still a cache that answers anyone is a way to rewrite
# what Ghostfolio believes.
for row in "${backends[@]}"; do
  IFS='|' read -r container port nets <<<"${row}"
  [[ "${container}" == personal-ghostfolio-cache ]] || continue
  pair="${nets%% *}"
  reply="$(probe_out "${pair%%=*}" "printf 'PING\r\n' | nc -w 3 ${pair#*=} ${port}")"
  case "${reply}" in
    *PONG*) bad "${container} answers PING without its password on ${pair%%=*}" ;;
    *NOAUTH*) pass "${container} asks every client for its password" ;;
    *) bad "${container} gave no answer to PING on ${pair%%=*}, so whether it asks for its password is unverified" ;;
  esac
done

# --- the exceptions, from the addresses they are keyed to -------------------
# Each exception table inet personal_netns makes names a fixed address, which
# a probe cannot take, so each is proven from inside the container holding it,
# with the tools its image has. What the container prints is read, not the
# status of podman exec: a container that is not running prints nothing, which
# is not a block.
#
# Each client of Authentik asks it for its own provider's discovery document,
# by the name extra_hosts pins to the Pi, with the certificate checked, as the
# app itself does when someone signs in: the firewall's exception, Proxmox's
# grant of the Pi's 443, Traefik and the gateway's blueprint, in one request.
for svc in actual linkding wallos ghostfolio inbox-zero; do
  running "personal-${svc}" || continue
  issuer="https://auth.${DOMAIN}/application/o/${svc}/"
  if [[ "${svc}" == actual || "${svc}" == inbox-zero ]]; then
    # Actual's image, and Inbox Zero's, have node and nothing else to make a
    # request with.
    got="$(pm exec "personal-${svc}" node -e '
      const [url, want] = process.argv.slice(1);
      fetch(url, { signal: AbortSignal.timeout(10000) })
        .then(r => r.text().then(t => console.log(r.ok && t.includes(want) ? "reached" : `answered ${r.status}`)))
        .catch(e => console.log(`failed ${e.cause?.code ?? e.name}`));
    ' "${issuer}.well-known/openid-configuration" "${issuer}" 2>/dev/null)"
  else
    got="$(pm exec "personal-${svc}" sh -c '
      body="$(curl -sS -m 10 "$1" 2>&1)" || { echo "failed ${body##*) }"; exit 0; }
      case "${body}" in *"$2"*) echo reached ;; *) echo "answered without its issuer" ;; esac
    ' _ "${issuer}.well-known/openid-configuration" "${issuer}" 2>/dev/null)"
  fi
  # curl follows a certificate failure with several lines of advice. Its
  # first line says what failed, and keeping that line alone keeps the
  # result to one tagged line.
  got="${got%%$'\n'*}"
  case "${got}" in
    reached)
      pass "${svc} reaches Authentik's discovery for its own client from its fixed address"
      [[ "${svc}" == actual ]] && actual_reached=1 ;;
    "") bad "${svc} ran no request, so whether it reaches Authentik is unverified" ;;
    *) bad "${svc} cannot sign anyone in: from its fixed address, ${issuer}.well-known/openid-configuration ${got}" ;;
  esac
done

# Actual's address may open the Pi's 443 and nothing else beyond its bridge.
# Its reaching Authentik, above, is the control.
if [[ -z "${actual_reached:-}" ]]; then
  running personal-actual &&
    bad "Actual's address reached nothing, so whether the internet is closed to it is unverified"
else
  got="$(pm exec personal-actual node -e '
    fetch(process.argv[1], { signal: AbortSignal.timeout(8000) })
      .then(() => console.log("reached"), () => console.log("blocked"));
  ' "${TRACE}" 2>/dev/null)"
  case "${got}" in
    blocked) pass "Actual's address reaches the Pi's 443 and not the internet" ;;
    reached) bad "Actual reached ${TRACE} from its fixed address: its exception is wider than the Pi's 443" ;;
    *) bad "Actual ran no request, so whether its address reaches the internet is unverified" ;;
  esac
fi

# Nametag's address may ask DNS_SERVERS and open SMTP submission on the
# internet, beside the Pi's 443 for its sign-in, and nothing else: not the
# internet's 443. The lookup is the control. No network here has a name
# service, so Nametag asks DNS_SERVERS itself, from its own address, and its
# lookup fails without its exception. A network made with one, aardvark-dns,
# would ask from its own address instead, where the namespace's table cannot
# tell Nametag's lookups from anyone's: every lookup then succeeds, the
# dynamic probe's on personal_ingress included, which the egress checks above
# fail. With a mail server set, it is opened too. Its image has node and
# nothing else to make a request with.
if profile_on circle && running personal-nametag; then
  got="$(pm exec personal-nametag node -e '
    const net = require("net"), dns = require("dns").promises;
    const open = (host, port, ms) => new Promise(done => {
      const s = net.connect({ host, port: Number(port) });
      const end = ok => { s.destroy(); done(ok); };
      s.setTimeout(ms, () => end(false));
      s.on("connect", () => end(true));
      s.on("error", () => end(false));
    });
    (async () => {
      const named = await dns.lookup("one.one.one.one").then(() => true, () => false);
      const out = await open(process.argv[1], process.argv[2], 5000);
      const host = process.env.SMTP_HOST, port = process.env.SMTP_PORT;
      const mail = host ? ((await open(host, port, 10000)) ? "mail" : "nomail") : "off";
      console.log([named ? "named" : "unnamed", out ? "out" : "in", mail].join(" "));
    })();
  ' "${trace_host}" "${trace_port}" 2>/dev/null)"
  read -r named out mail <<<"${got}"
  if [[ -z "${got}" ]]; then
    bad "personal-nametag ran no probe, so what its address reaches is unverified"
  elif [[ "${named}" != named ]]; then
    bad "Nametag cannot resolve one.one.one.one from its fixed address, so its mail server cannot be found by name, and the check of what it cannot reach lacks its control"
  elif [[ "${out}" == out ]]; then
    bad "Nametag opened ${trace_host}:${trace_port} from its fixed address: its exception is wider than DNS, SMTP submission and the Pi's 443"
  elif [[ "${mail}" == nomail ]]; then
    bad "Nametag cannot open its mail server, NAMETAG_MAIL_HOST on NAMETAG_MAIL_PORT, from its fixed address"
  else
    pass "Nametag's address resolves through DNS_SERVERS$([[ "${mail}" == mail ]] && echo " and opens its mail server"), and does not open ${trace_host}:${trace_port}"
  fi
fi

# openNutrition's fixed address on personal_gym may open openGym's server's
# port there and nothing else: not openGym's web container, which shares the
# bridge. Nothing there may open openNutrition. On personal_direct it reaches
# the internet and not the Pi's 443, which no fixed address of its own
# claims. The server's port and the internet are the controls.
if profile_on nutrition && profile_on gym && running personal-opennutrition && running personal-opengym; then
  web="$(pm inspect -f '{{with index .NetworkSettings.Networks "personal_gym"}}{{.IPAddress}}{{end}}' personal-opengym 2>/dev/null)"
  got="$(pm exec personal-opennutrition node -e '
    const net = require("net");
    const open = (host, port) => new Promise(done => {
      const s = net.connect({ host, port: Number(port) });
      const end = ok => { s.destroy(); done(ok); };
      s.setTimeout(5000, () => end(false));
      s.on("connect", () => end(true));
      s.on("error", () => end(false));
    });
    (async () => {
      const a = process.argv;
      const r = await Promise.all([open("172.29.6.10", 3000), open(a[1], 8080), open(a[2], 443), open(a[3], a[4])]);
      console.log(r.map(ok => ok ? "open" : "shut").join(" "));
    })();
  ' "${web:-172.29.6.254}" "${PI_LAN_IP}" "${trace_host}" "${trace_port}" 2>/dev/null)"
  read -r server neighbour pi internet <<<"${got}"
  back="$(pm exec personal-opengym wget -q -T 5 -O /dev/null http://172.29.6.11:3000/api/v1/health 2>&1 && echo open || echo shut)"
  if [[ -z "${got}" || -z "${web}" ]]; then
    bad "personal-opennutrition ran no probe, or personal-opengym has no address on personal_gym, so what openNutrition's addresses reach is unverified"
  elif [[ "${server}" != open ]]; then
    bad "openNutrition cannot open openGym's server, 172.29.6.10:3000, from its fixed address: no partner can link the two, and the checks of what it cannot reach lack their control"
  elif [[ "${internet}" != open ]]; then
    bad "openNutrition cannot open ${trace_host}:${trace_port} on personal_direct: its barcode lookups and searches fail"
  elif [[ "${neighbour}" == open ]]; then
    bad "openNutrition opened openGym's web container, ${web}:8080, from its fixed address: its exception on personal_gym is wider than the server's port"
  elif [[ "${pi}" == open ]]; then
    bad "openNutrition opened the Pi's 443 from personal_direct, where no fixed address of its own claims it"
  elif [[ "${back}" == *open ]]; then
    bad "openGym's web container opened openNutrition on personal_gym, which nothing there may"
  else
    pass "openNutrition's address opens openGym's server's port alone on personal_gym, which opens nothing of it, and it reaches the internet and not the Pi"
  fi
fi

# --- the apps -----------------------------------------------------------------
# Each is asked at its published port, as the Pi asks it. Anything sent with
# a key or a token goes to curl on stdin, as a header file (-H @-): an
# argument is in a /proc cmdline every local account can read, and curl
# leaves -H there (tool_getparam.c at curl-8_14_1 clears only ARG_CLEAR
# options).
if url="$(app_url personal-actual 5006)"; then
  health="$(curl -s -m 10 "${url}/health")"
  [[ "${health}" == *'"status":"UP"'* ]] && pass "Actual answers /health" || bad "Actual's /health answered '${health:0:80}'"
  # The server can still be bootstrapped while its account database holds no
  # sign-in method: when Authentik did not answer its first start, which
  # leaves /account/bootstrap open to whoever comes first with a password,
  # and makes them its administrator (docs/02-install.md). With
  # ACTUAL_OPENID_ENFORCE on, the answer lists OpenID alone even beside a
  # password, so the database is read as well, through the server's own
  # library, as its own account: a password row means the server ran with
  # one once, and a session that password made outlives the switch. A
  # database with no tables at all is account.sqlite removed and .migrate
  # kept: Actual made an empty one and ran no migration on it, so every
  # account request fails while /health answers.
  boot="$(curl -s -m 10 "${url}/account/needs-bootstrap")"
  verdict="$(python3 -c '
import json, sys
try:
    d = json.loads(sys.argv[1])["data"]
except (ValueError, KeyError, TypeError):
    print("an answer that is not the bootstrap state"); sys.exit()
methods = [m.get("method") for m in d.get("availableLoginMethods") or []]
first, multiuser = d.get("loginMethod"), d.get("multiuser")
if not d.get("bootstrapped"):
    print("not bootstrapped")
elif methods != ["openid"] or first != "openid" or multiuser is not True:
    print(f"sign-in by {methods}, {first} first, multiuser {multiuser}")
else:
    print("openid")
' "${boot}")"
  methods="$(pm exec -w /app personal-actual node -e '
    const Database = require("better-sqlite3");
    const dir = process.env.ACTUAL_SERVER_FILES || "/data/server-files";
    const db = new Database(`${dir}/account.sqlite`, { readonly: true, fileMustExist: true });
    if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = ? AND name = ?").get("table", "auth")) {
      console.log("no tables");
    } else {
      console.log("methods:" + db.prepare("SELECT method FROM auth ORDER BY method").all().map(r => r.method).join(","));
    }
  ' 2>/dev/null)"
  if [[ "${methods}" == "no tables" ]]; then
    bad "Actual's account database has no tables, so its /account/needs-bootstrap and every sign-in fail while /health answers: account.sqlite was removed and CONFIG_ROOT/actual/.migrate kept. Start it afresh with both removed (docs/02-install.md, section 4, step 1)"
  else
    case "${verdict}" in
      openid) pass "Actual is bootstrapped, with OpenID its only sign-in and every user its own" ;;
      "not bootstrapped") bad "Actual is not bootstrapped: whoever reaches /account/bootstrap first sets a password and becomes its administrator. It could not reach Authentik at its first start (docs/02-install.md)" ;;
      *) bad "Actual's /account/needs-bootstrap reports ${verdict}, not OpenID alone" ;;
    esac
    case "${methods}" in
      methods:openid) pass "Actual's account database holds OpenID alone, and no password" ;;
      methods:) bad "Actual's account database holds no sign-in method: it is not bootstrapped (docs/02-install.md)" ;;
      methods:*) bad "Actual's account database holds ${methods#methods:}: a password beside OpenID means it ran with one, and sessions that password made still sign in (docs/02-install.md)" ;;
      *) bad "Actual's account database could not be read, so whether it holds a password is unverified" ;;
    esac
  fi
  # The household job's token: refused without it, an ordinary user's with
  # it. The job is no administrator, and a partner's own token in its place
  # would make it one, able to see every budget on the server.
  if [[ -n "${HOUSEHOLD_TOKEN:-}" ]]; then
    anon="$(curl -s -o /dev/null -w '%{http_code}' -m 10 "${url}/account/validate")"
    role="$(curl -s -m 10 -H @- "${url}/account/validate" <<<"X-Actual-Token: ${HOUSEHOLD_TOKEN}" |
      python3 -c 'import json, sys
try:
    d = json.load(sys.stdin)
    print(d["data"]["permission"] if d.get("status") == "ok" else "refused")
except (ValueError, KeyError, TypeError):
    print("unreadable")' 2>/dev/null)"
    if [[ "${anon}" == 401 && "${role}" == BASIC ]]; then
      pass "Actual refuses an anonymous session check and takes HOUSEHOLD_TOKEN as an ordinary user's"
    elif [[ "${anon}" != 401 ]]; then
      bad "Actual answered an anonymous session check ${anon} (want 401)"
    elif [[ "${role}" == ADMIN ]]; then
      bad "HOUSEHOLD_TOKEN is an administrator's session, and the household job's own account, actual-bot, is an ordinary user: empty it in .env, and make household makes the job's own (docs/06-household.md, section 3)"
    elif [[ "${role}" == refused ]]; then
      bad "Actual refuses HOUSEHOLD_TOKEN, so the household job cannot sign in: make household makes its session again (docs/06-household.md, section 3)"
    else
      bad "Actual's answer to HOUSEHOLD_TOKEN was ${role:-empty}, so whether the household job can sign in is unverified"
    fi
  fi
else
  bad "personal-actual is not running, so Actual's checks did not run"
fi

if url="$(app_url personal-ghostfolio 3333)"; then
  code="$(curl -s -o /dev/null -w '%{http_code}' -m 15 "${url}/api/v1/health")"
  [[ "${code}" == 200 ]] && pass "Ghostfolio answers /api/v1/health: its database and cache answer it" \
    || bad "Ghostfolio's /api/v1/health answered ${code}"
  # Sign-up stays on: Ghostfolio's sign-in through Authentik makes a
  # partner's account only while it is, and the gateway refuses the anonymous
  # sign-up and the routes that issue a token, so that sign-in is the one way
  # to an account (scripts/wealth.sh, which turns it back on).
  verdict="$(curl -s -m 15 "${url}/api/v1/info" | python3 -c '
import json, sys
try:
    p = json.load(sys.stdin)["globalPermissions"]
except (ValueError, KeyError, TypeError):
    print("an answer with no permissions in it"); sys.exit()
wrong = [w for w, bad in (("OpenID Connect is off", "enableAuthOidc" not in p),
                          ("the security-token sign-in is on", "enableAuthToken" in p),
                          ("sign-up is off, so a first sign-in through Authentik makes no account: sudo ./scripts/wealth.sh turns it on", "createUserAccount" not in p)) if bad]
print("; ".join(wrong) or "ok")' 2>/dev/null)"
  [[ "${verdict}" == ok ]] && pass "Ghostfolio signs in through Authentik alone, its sign-up on for that sign-in" \
    || bad "Ghostfolio's /api/v1/info: ${verdict:-no answer} (docs/02-install.md)"
  # ENABLE_FEATURE_AUTH_TOKEN hides the security-token sign-in, but POST
  # /api/v1/auth/anonymous still takes one from any account that holds one
  # (validateAnonymousLogin, apps/api/src/app/endpoints/auth/auth.service.ts
  # at 3.108.0). An account made through Authentik holds none until one is
  # made in its settings, which docs/02-install.md says never to do.
  tokens="$(pm exec personal-ghostfolio-db psql -U ghostfolio -d ghostfolio -At -c \
    'SELECT count(*) FILTER (WHERE "accessToken" IS NOT NULL) || $$ of $$ || count(*) FROM "User"' 2>/dev/null)"
  if [[ "${tokens}" =~ ^0\ of\ [0-9]+$ ]]; then
    pass "none of Ghostfolio's ${tokens#0 of } accounts holds a security token, which would sign in around Authentik"
  elif [[ "${tokens}" =~ ^[0-9]+\ of\ [0-9]+$ ]]; then
    bad "Ghostfolio's accounts holding a security token: ${tokens}, and POST /api/v1/auth/anonymous signs in with one around Authentik (docs/05-operations.md)"
  else
    bad "whether a Ghostfolio account holds a security token was NOT checked: personal-ghostfolio-db did not answer"
  fi
else
  bad "personal-ghostfolio is not running, so Ghostfolio's checks did not run"
fi

# Wallos's sign-in page, as a stranger opens it. With no account yet it sends
# them to register one, and the first registration is the account both
# partners share. With Disable Login on in its admin page it signs them in as
# that account. Otherwise it offers what it accepts: Authentik alone shows as
# no password field and a link to the gateway's authorize endpoint. A
# password posted without the form proves nothing on its own here, since it
# is refused for want of an account's password either way. From 5.8.2, and
# at 6.2.0, the setting that drops the field is the one that refuses a posted
# password (login.php, password_login_disabled), so the field's absence is
# the proof. From 6.0.0 the API signs in by password too, and answers that
# setting with a code of its own before it reads a name, so its refusal is
# asked for outright.
if url="$(app_url personal-wallos 80)"; then
  page="$(curl -s -m 15 -D - "${url}/login.php" | tr -d '\r')"
  location="$(sed -n 's/^[Ll]ocation: *//p' <<<"${page}" | head -n1)"
  case "$(sed -n '1s/^HTTP\/[0-9.]* \([0-9]*\).*/\1/p' <<<"${page}"):${location}" in
    30?:*registration.php*)
      bad "Wallos has no account yet, and whoever reaches it first registers the one you both share: sudo ./scripts/wallos.sh makes it now, as setup's stack step does" ;;
    30?:*) bad "Wallos sent a stranger on to '${location}' rather than asking them to sign in: Disable Login is on in its admin page" ;;
    200:)
      if [[ "${page}" == *'name="password"'* ]]; then
        bad "Wallos's sign-in page asks for a password: OIDC_DISABLE_PASSWORD_LOGIN did not take"
      elif [[ "${page}" != *"https://auth.${DOMAIN}/application/o/authorize/?"* ]]; then
        bad "Wallos's sign-in page has no link to Authentik: its OIDC settings did not take"
      else
        pass "Wallos offers Authentik alone: no password field, and from 5.8.2 the setting that drops it refuses a posted password"
      fi ;;
    *) bad "Wallos's sign-in page answered '$(head -n1 <<<"${page}")'" ;;
  esac
  answer="$(curl -s -m 15 -H 'Content-Type: application/json' -d '{"username":"smoke","password":"smoke"}' "${url}/api/users/login.php")"
  case "${answer}" in
    *'"password_login_disabled"'*) pass "Wallos's API refuses a password, as its sign-in page does (api/users/login.php)" ;;
    *'"code":'*) bad "Wallos's API sign-in answered '${answer:0:160}' rather than refusing a password: OIDC_DISABLE_PASSWORD_LOGIN did not take" ;;
    *) bad "Wallos has no API sign-in to ask (api/users/login.php answered '${answer:0:80}'): it runs an image older than 6.0.0, not built from tools/wallos: make build, then make up" ;;
  esac
  # From 6.2.0 the API registers an account too, with no key, on the same
  # setting: refused while password sign-in is off, the first account
  # included (api/users/register.php). Its answer is asked for before any
  # field is read, so nothing is made.
  answer="$(curl -s -m 15 -H 'Content-Type: application/json' -d '{}' "${url}/api/users/register.php")"
  case "${answer}" in
    *'"password_login_disabled"'*) pass "Wallos's API refuses a registration, as its sign-in page refuses a password (api/users/register.php)" ;;
    *'"code":'*) bad "Wallos's API registration answered '${answer:0:160}' rather than refusing: OIDC_DISABLE_PASSWORD_LOGIN did not take" ;;
    *) bad "Wallos has no API registration to ask (api/users/register.php answered '${answer:0:80}'): it runs an image older than 6.2.0, not built from tools/wallos: make build, then make up" ;;
  esac
  # Each partner's sign-in finds the one account by the claim alone
  # (scripts/wallos.sh), so a second account, or none keyed, is a partner
  # signed in to the wrong one or to none.
  keyed="$(pm exec -u www-data personal-wallos php -r '
$db = new SQLite3("/var/www/html/db/wallos.db", SQLITE3_OPEN_READONLY);
$q = $db->prepare("SELECT COUNT(*) FROM user WHERE oidc_sub = :claim");
$q->bindValue(":claim", "household", SQLITE3_TEXT);
echo $db->querySingle("SELECT COUNT(*) FROM user"), " ", $q->execute()->fetchArray()[0], "\n";' 2>/dev/null)" || keyed=""
  case "${keyed}" in
    "1 1") pass "Wallos holds one account, the couple's, keyed to the claim wallos_account: household" ;;
    "0 0") ;;
    "") bad "Wallos's database could not be read inside personal-wallos" ;;
    *) bad "Wallos holds ${keyed%% *} account(s), ${keyed##* } of them keyed to wallos_account: household, not one of each: sudo ./scripts/wallos.sh says what is wrong (docs/03-services.md, Wallos)" ;;
  esac
  [[ "$(host_connect "${VM_PERSONAL_HOST}" 9000)" != 0 ]] \
    && pass "Wallos's php-fpm (9000) is not published" \
    || bad "${VM_PERSONAL_HOST}:9000 answers: Wallos's php-fpm, or something in its place, is published"
  # Its logo search asks GitHub, not jsDelivr (tools/wallos).
  wallos_search=/var/www/html/endpoints/logos/icon_search.php
  if ! pm exec personal-wallos test -s "${wallos_search}" 2>/dev/null; then
    bad "Wallos has no ${wallos_search} to read"
  elif pm exec personal-wallos grep -q 'cdn\.jsdelivr\.net' "${wallos_search}"; then
    bad "Wallos's logo search asks jsDelivr: it runs an image not built from tools/wallos: make build, then make up"
  else
    pass "Wallos's logo search asks GitHub, not jsDelivr"
  fi
else
  bad "personal-wallos is not running, so Wallos's checks did not run"
fi

# linkding's sign-in form is hidden, not gone: a posted password still signs
# in, around Authentik and its second factor. What closes that is that no
# account has a usable password, which is read from its database, as uWSGI's
# own account so nothing it writes there is root's. Counts only: the
# usernames are the household's.
if url="$(app_url personal-linkding 9090)"; then
  health="$(curl -s -m 10 "${url}/health")"
  [[ "${health}" == *'"status": "healthy"'* || "${health}" == *'"status":"healthy"'* ]] \
    && pass "linkding answers /health" || bad "linkding's /health answered '${health:0:80}'"
  counts="$(pm exec -u 33:33 personal-linkding python3 manage.py shell -c '
from django.contrib.auth import get_user_model
users = get_user_model().objects.all()
print("accounts", sum(u.has_usable_password() for u in users), len(users))' 2>/dev/null | sed -n 's/^accounts //p')"
  read -r usable total <<<"${counts}"
  if [[ ! "${usable:-}" =~ ^[0-9]+$ || ! "${total:-}" =~ ^[0-9]+$ ]]; then
    bad "linkding's accounts could not be read, so whether one has a password is unverified"
  elif (( usable > 0 )); then
    bad "${usable} of linkding's ${total} accounts have a usable password, which signs in around Authentik (docs/02-install.md)"
  else
    pass "none of linkding's ${total} accounts has a usable password: Authentik is the only way in"
  fi
else
  bad "personal-linkding is not running, so linkding's checks did not run"
fi

# openGym: its health, asked through nginx, which proves the two containers
# together, then its sign-in. /api/config is what its sign-in screen reads:
# Authentik alone, no guest mode, and a code for any other sign-up.
# /api/oidc/start asks Authentik's discovery from the server's fixed address,
# then sends the browser to the gateway's client (api/server.js and
# api/oidc/routes.js at 1.4.7). That reach is the control for the last
# check: the address opens nothing else.
if profile_on gym; then
  if url="$(app_url personal-opengym 8080)"; then
    health="$(curl -s -m 10 "${url}/api/health")"
    if [[ "${health}" == *'"ok":true'* ]]; then
      pass "openGym answers /api/health through its web container, its data writable"
    else
      bad "openGym's /api/health answered '${health:0:80}'"
    fi
    verdict="$(python3 -c '
import json, sys
try:
    config = json.loads(sys.argv[1])
except ValueError:
    print("unread"); sys.exit()
if config.get("allow_guest") is not False:
    print("guests")
elif (config.get("oidc") or {}).get("only") is not True:
    print("passkeys")
elif config.get("invite_only") is not True:
    print("open")
else:
    print("closed")
' "$(curl -s -m 10 "${url}/api/config")")"
    case "${verdict}" in
      closed) pass "openGym offers sign-in through Authentik alone, with no guest mode, and any other sign-up needs a code" ;;
      passkeys) bad "openGym does not offer Authentik alone: its OpenID settings did not take, or OIDC_ONLY is off" ;;
      open) bad "openGym takes a profile from whoever reaches it: INVITE_ONLY did not take" ;;
      guests) bad "openGym offers its guest mode, whose workouts stay in one browser: ALLOW_GUEST did not take" ;;
      *) bad "openGym's /api/config could not be read, so its sign-in is unverified" ;;
    esac
    location="$(curl -s -o /dev/null -m 20 -w '%{redirect_url}' "${url}/api/oidc/start")"
    case "${location}" in
      "https://auth.${DOMAIN}/application/o/authorize/?"*"client_id=opengym&"*)
        gym_reached=1
        pass "openGym's server reaches Authentik's discovery from its fixed address, and sends each sign-in to the client opengym" ;;
      *oidc-error=provider*)
        bad "openGym's server cannot reach Authentik's discovery from its fixed address, so nobody can sign in" ;;
      *)
        bad "openGym's /api/oidc/start sent the browser to '${location:0:100}', not Authentik's authorize endpoint for the client opengym" ;;
    esac
  else
    bad "personal-opengym is not running, so openGym's checks did not run"
  fi
  if [[ -n "${gym_reached:-}" ]]; then
    got="$(pm exec personal-opengym-api node -e '
      fetch(process.argv[1], { signal: AbortSignal.timeout(8000) })
        .then(() => console.log("reached"), () => console.log("blocked"));
    ' "${TRACE}" 2>/dev/null)"
    case "${got}" in
      blocked) pass "openGym's server reaches the Pi's 443 and not the internet" ;;
      reached) bad "openGym's server reached ${TRACE} from its fixed address: its exception is wider than the Pi's 443" ;;
      *) bad "openGym's server ran no request, so whether its address reaches the internet is unverified" ;;
    esac
  fi
fi

# Inbox Zero: its health with its database, its cache through the bridge,
# what the bridge and the app refuse, the relay's last pull from Google, its
# migrations, and each mailbox's Gmail watch, which ends after seven days
# unless the relay's scheduled call renews it. A token reaches a container on
# stdin, never on a command line.
if profile_on inbox; then
  if url="$(app_url personal-inbox-zero 3000)"; then
    health="$(curl -s -m 15 -H 'x-health-api-key: deep' "${url}/api/health")"
    if [[ "${health}" == *'"database":{"status":"healthy"}'* ]]; then
      pass "Inbox Zero answers /api/health with its database"
    else
      bad "Inbox Zero's /api/health answered '${health:0:100}'"
    fi
    for path in /api/cron/scheduled-actions /api/watch/all; do
      code="$(curl -s -o /dev/null -w '%{http_code}' -m 15 "${url}${path}")"
      [[ "${code}" == 401 ]] && pass "Inbox Zero refuses ${path} without the cron secret" ||
        bad "Inbox Zero answered ${path} without the cron secret ${code}, not 401"
    done
    code="$(curl -s -o /dev/null -w '%{http_code}' -m 15 -H 'content-type: application/json' \
      -d '{"message":{"data":"e30="}}' "${url}/api/google/webhook?token=smoke")"
    [[ "${code}" == 403 ]] && pass "Inbox Zero's Gmail webhook refuses a notification without its token" ||
      bad "Inbox Zero's Gmail webhook answered a wrong token ${code}, not 403: anything that reaches it could post notifications"
    code="$(curl -s -o /dev/null -m 15 -w '%{http_code} %{redirect_url}' "${url}/login")"
    [[ "${code}" == "307 ${url}/estate/sign-in.html" ]] &&
      pass "Inbox Zero's /login leads to the household's sign-in through Authentik" ||
      bad "Inbox Zero's /login answered '${code}', not 307 to /estate/sign-in.html: it runs an image from before it, so make build, then make up"
    # The bridge, from the one container that uses it: a write read back,
    # and the token and Valkey's administration refused.
    verdict="$(printf '%s' "${INBOX_ZERO_KV_TOKEN}" | pm exec -i personal-inbox-zero node -e '
let token = ""
process.stdin.on("data", (d) => { token += d })
process.stdin.on("end", async () => {
  const ask = (body, auth = token) => fetch("http://inbox-zero-kv:8079/pipeline", { method: "POST",
    headers: { authorization: "Bearer " + auth, "content-type": "application/json", "upstash-encoding": "base64" },
    body: JSON.stringify(body), signal: AbortSignal.timeout(10000) })
  const out = []
  try {
    const r = await ask([["SET", "smoke:probe", "ok", "EX", 60], ["GET", "smoke:probe"], ["DEL", "smoke:probe"]])
    const j = await r.json()
    out.push(r.ok && Buffer.from(j[1].result, "base64").toString() === "ok" ? "roundtrip" : "noroundtrip")
    out.push((await ask([["GET", "x"]], "wrong")).status === 401 ? "tokenheld" : "tokenopen")
    out.push((await ask([["CONFIG", "GET", "dir"]])).status === 400 ? "adminheld" : "adminopen")
  } catch (e) { out.push("unreached") }
  console.log(out.join(" "))
})' 2>/dev/null)"
    case "${verdict}" in
      "roundtrip tokenheld adminheld")
        pass "Inbox Zero's cache answers through the bridge, which refuses a wrong token and Valkey's administration" ;;
      *) bad "Inbox Zero's bridge to its cache: ${verdict:-no answer} (roundtrip tokenheld adminheld expected)" ;;
    esac
    applied="$(pm exec personal-inbox-zero-db psql -U inboxzero -d inboxzero -tAc \
      'select count(*) from _prisma_migrations where finished_at is not null and rolled_back_at is null' 2>/dev/null)"
    shipped="$(pm exec personal-inbox-zero sh -c 'ls -d /app/apps/web/prisma/migrations/*/ | wc -l' 2>/dev/null)"
    if [[ "${applied}" =~ ^[0-9]+$ && "${applied}" == "${shipped// /}" ]]; then
      pass "Inbox Zero's database has every one of its ${applied} migrations applied"
    else
      bad "Inbox Zero's database has ${applied:-unknown} migrations applied of the image's ${shipped:-unknown}"
    fi
    # The client its start writes, and each account it has yet to link to
    # Authentik: one Google's own sign-in made since then.
    client="$(pm exec personal-inbox-zero-db psql -U inboxzero -d inboxzero -tAc \
      "select issuer || ' ' || coalesce(\"oidcConfig\"::json->>'clientId', '') from \"ssoProvider\" where \"providerId\" = 'authentik'" 2>/dev/null)"
    if [[ "${client}" == "https://auth.${DOMAIN}/application/o/inbox-zero/ inbox_zero" ]]; then
      pass "Inbox Zero holds the gateway's client inbox_zero, which its start writes"
    else
      bad "Inbox Zero holds no client to sign in through Authentik with ('${client:0:100}'): ../tools/stack.sh . logs inbox-zero names why, in a line starting [sso]"
    fi
    unlinked="$(pm exec personal-inbox-zero-db psql -U inboxzero -d inboxzero -tAc \
      "select count(*) from \"User\" u where not exists (select 1 from \"Account\" a where a.\"userId\" = u.id and a.provider = 'authentik')" 2>/dev/null)"
    [[ "${unlinked}" =~ ^[1-9][0-9]*$ ]] &&
      note "${unlinked} of Inbox Zero's accounts cannot sign in through Authentik until its next start links them: ../tools/stack.sh . restart inbox-zero"
    lapsed="$(pm exec personal-inbox-zero-db psql -U inboxzero -d inboxzero -tAc \
      "select count(*) from \"EmailAccount\" where \"watchEmailsExpirationDate\" is null or \"watchEmailsExpirationDate\" < now()" 2>/dev/null)"
    mailboxes="$(pm exec personal-inbox-zero-db psql -U inboxzero -d inboxzero -tAc 'select count(*) from "EmailAccount"' 2>/dev/null)"
    if [[ "${mailboxes}" == 0 ]]; then
      note "Inbox Zero has no mailbox linked yet (docs/02-install.md, section 7)"
    elif [[ "${lapsed}" == 0 ]]; then
      pass "each of Inbox Zero's ${mailboxes} mailbox(es) has a Gmail watch that has not ended"
    else
      bad "${lapsed:-some} of Inbox Zero's ${mailboxes:-unknown} mailbox(es) have no Gmail watch, or one that has ended: Gmail tells it of no new mail there. The relay renews each every six hours: ../tools/stack.sh . logs inbox-zero-relay"
    fi
  else
    bad "personal-inbox-zero is not running, so Inbox Zero's checks did not run"
  fi
  status="$(pm exec personal-inbox-zero-relay cat /tmp/relay.status 2>/dev/null)"
  verdict="$(python3 -c '
import datetime, json, sys
try:
    s = json.loads(sys.argv[1])
except ValueError:
    print("unread"); sys.exit()
at = s.get("pulledAt")
age = (datetime.datetime.now(datetime.timezone.utc) - datetime.datetime.fromisoformat(at.replace("Z", "+00:00"))).total_seconds() if at else None
if s.get("lastError"):
    print("stale " + str(s["lastError"]))
elif age is None:
    print("stale Google has answered no pull since it started")
elif age >= 600:
    print("stale Google last answered a pull %d minutes ago, at %s" % (age // 60, at))
else:
    print("fresh")
' "${status}")"
  case "${verdict}" in
    fresh) pass "the relay pulled from Pub/Sub within ten minutes, and delivered what it pulled" ;;
    unread) bad "the relay has written no state yet, so whether it pulls Gmail's notifications is unverified" ;;
    *) bad "the relay: ${verdict#stale }" ;;
  esac
fi

# Nametag: its health with its database, sign-in offered through Authentik
# alone, the password routes and the scheduled calls refused, its migrations,
# and its timer's last run. The calls' secret stays in its container.
if profile_on circle; then
  if url="$(app_url personal-nametag 3000)"; then
    health="$(curl -s -m 15 "${url}/api/health")"
    if [[ "${health}" == *'"database":{"status":"connected"'* ]]; then
      pass "Nametag answers /api/health with its database"
    else
      bad "Nametag's /api/health answered '${health:0:100}'"
    fi
    providers="$(curl -s -m 15 "${url}/api/auth/providers" | python3 -c '
import json, sys
try:
    print(" ".join(sorted(json.load(sys.stdin))))
except ValueError:
    print("unread")' 2>/dev/null)"
    [[ "${providers}" == oidc ]] && pass "Nametag offers sign-in through Authentik alone" ||
      bad "Nametag offers sign-in by ${providers:-nothing}, not Authentik alone: DISABLE_PASSWORD_LOGIN did not take, or its OpenID values are incomplete"
    code="$(curl -s -o /dev/null -w '%{http_code}' -m 15 -H 'content-type: application/json' \
      -d '{"email":"smoke@invalid.test","password":"x","name":"x"}' "${url}/api/auth/register")"
    [[ "${code}" == 403 ]] && pass "Nametag refuses a password sign-up" ||
      bad "Nametag answered a password sign-up ${code}, not 403: an account could be made round Authentik"
    code="$(curl -s -o /dev/null -w '%{http_code}' -m 15 "${url}/api/cron/send-reminders")"
    [[ "${code}" == 401 ]] && pass "Nametag refuses its scheduled calls without the cron secret" ||
      bad "Nametag answered /api/cron/send-reminders without the cron secret ${code}, not 401"
    applied="$(pm exec personal-nametag-db psql -U nametag -d nametag -tAc \
      'select count(*) from _prisma_migrations where finished_at is not null and rolled_back_at is null' 2>/dev/null)"
    shipped="$(pm exec personal-nametag sh -c 'ls -d /app/prisma/migrations/*/ | wc -l' 2>/dev/null)"
    if [[ "${applied}" =~ ^[0-9]+$ && "${applied}" == "${shipped// /}" ]]; then
      pass "Nametag's database has every one of its ${applied} migrations applied"
    else
      bad "Nametag's database has ${applied:-unknown} migrations applied of the image's ${shipped:-unknown}"
    fi
  else
    bad "personal-nametag is not running, so Nametag's checks did not run"
  fi
  result="$(systemctl show -p Result --value personal-circle.service 2>/dev/null)"
  ran="$(systemctl show --timestamp=unix -p ExecMainExitTimestamp --value personal-circle.service 2>/dev/null)"
  if [[ -z "${ran}" || "${ran}" == n/a ]]; then
    note "Nametag's daily calls have not run since boot: systemctl list-timers personal-circle.timer"
  elif [[ "${result}" == success ]]; then
    pass "Nametag's daily calls last ran cleanly"
  else
    bad "Nametag's daily calls last ended ${result:-unknown}: journalctl -u personal-circle.service"
  fi
fi

# openNutrition: its health with its database, sign-up by invite alone once
# its first account is made, the two routes openGym's web app calls refusing
# a caller without a token or code and answering openGym's origin alone, its
# migrations, and the bundled food data.
if profile_on nutrition; then
  if url="$(app_url personal-opennutrition 3000)"; then
    health="$(curl -s -m 15 "${url}/api/v1/health")"
    [[ "${health}" == *'"ok":true'* ]] && pass "openNutrition answers /api/v1/health with its database" ||
      bad "openNutrition's /api/v1/health answered '${health:0:100}'"
    mode="$(curl -s -m 15 "${url}/api/v1/auth/config" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print(d["registration"], "first" if d.get("first") else "made", "login" if d.get("login") else "nologin")
except (ValueError, KeyError):
    print("unread")' 2>/dev/null)"
    case "${mode}" in
      "invite made login") pass "openNutrition makes an account by invite alone" ;;
      "open first login") note "openNutrition has no account yet: the first made is its admin, so make yours now (docs/02-install.md, section 9)" ;;
      *) bad "openNutrition's sign-up reads '${mode:-nothing}', not invite alone with sign-in on: REGISTRATION_OPEN or LOGIN_REQUIRED did not take" ;;
    esac
    gym="https://gym.${DOMAIN}"
    code="$(curl -s -o /dev/null -w '%{http_code}' -m 15 "${url}/api/v1/integration/summary")"
    [[ "${code}" == 401 ]] && pass "openNutrition refuses its summary without a token" ||
      bad "openNutrition answered /api/v1/integration/summary without a token ${code}, not 401"
    allowed="$(curl -s -o /dev/null -D - -m 15 -H "Origin: ${gym}" -H 'content-type: application/json' \
      -d '{"code":"SMOKE000","app":"opengym","scopes":["summary:read"]}' "${url}/api/v1/integration/pair/redeem" |
      tr -d '\r' | awk 'NR == 1 {print $2} tolower($1) == "access-control-allow-origin:" {print $2}' | paste -sd ' ')"
    other="$(curl -s -o /dev/null -D - -m 15 -X OPTIONS -H 'Origin: https://elsewhere.invalid' \
      -H 'Access-Control-Request-Method: POST' "${url}/api/v1/integration/pair/redeem" |
      tr -d '\r' | awk 'tolower($1) == "access-control-allow-origin:" {print $2}')"
    if [[ "${allowed}" != "401 ${gym}" ]]; then
      bad "openNutrition answered a wrong pairing code from ${gym} '${allowed:-nothing}', not 401 with that origin allowed: INTEGRATION_ORIGINS did not take"
    elif [[ -n "${other}" ]]; then
      bad "openNutrition allows ${other} to call its pairing route: only openGym's origin may"
    else
      pass "openNutrition refuses a wrong pairing code, and answers openGym's origin and no other"
    fi
    applied="$(pm exec personal-opennutrition-db psql -U opennutrition -d opennutrition -tAc \
      'select count(*) from drizzle.__drizzle_migrations' 2>/dev/null)"
    shipped="$(pm exec personal-opennutrition sh -c 'ls /app/drizzle/*.sql | wc -l' 2>/dev/null)"
    if [[ "${applied}" =~ ^[0-9]+$ && "${applied}" == "${shipped// /}" ]]; then
      pass "openNutrition's database has every one of its ${applied} migrations applied"
    else
      bad "openNutrition's database has ${applied:-unknown} migrations applied of the image's ${shipped:-unknown}"
    fi
    seeded="$(pm exec personal-opennutrition-db psql -U opennutrition -d opennutrition -tAc \
      "select count(*) from import_runs where source = 'usda' and status = 'done'" 2>/dev/null)"
    [[ "${seeded}" =~ ^[1-9][0-9]*$ ]] && pass "openNutrition's database holds the bundled food data" ||
      bad "openNutrition's database lacks the bundled food data: sudo ./scripts/nutrition.sh --seed"
  else
    bad "personal-opennutrition is not running, so openNutrition's checks did not run"
  fi
fi

# --- Proxmox's firewall around the VM -----------------------------------------
# Nothing on this VM filters what the host itself sends, and the Pi answers
# every LAN host on 80, so the Pi's 80 is refused this VM by Proxmox alone:
# it must time out, while the Pi's 443, which the same file grants, answers.
# The file also passes no IPv6 and no DHCP (docs/01-proxmox.md, section 6).
held="$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null | grep -F " ${VM_PERSONAL_HOST}/")"
if [[ -z "${held}" ]]; then
  bad "${LAN_IF} does not hold ${VM_PERSONAL_HOST}, the address Proxmox's firewall lets this VM send from"
elif grep -qw dynamic <<<"${held}"; then
  bad "${VM_PERSONAL_HOST} is a DHCP lease on ${LAN_IF}: Proxmox's firewall for this VM passes no DHCP, so it will not renew. Fix the address (docs/01-proxmox.md, section 1)"
else
  pass "${VM_PERSONAL_HOST} is fixed on ${LAN_IF}, as Proxmox's firewall for this VM requires"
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
    *)   bad "${tool}.${DOMAIN} answered this VM ${code}, not the gateway's 418: its recovery-refused does not name ${VM_PERSONAL_HOST}, or the Pi has not run make reload since it was pulled (gateway/AGENTS.md section 8)" ;;
  esac
done
[[ ${#refused[@]} -eq 3 ]] && pass "the gateway refuses this VM its recovery tools: ${refused[*]} answer 418"

# --- the host -----------------------------------------------------------------
# Each published port is the account's own relay, rootlessport, on
# VM_PERSONAL_HOST alone, which the input chain admits the Pi to: anything
# else holding one would answer in the container's place.
listeners="$(ss -Hltnp 2>/dev/null)"
held=() wrong=()
for port in "${published[@]}"; do
  line="$(awk -v a="${VM_PERSONAL_HOST}:${port}" '$4 == a' <<<"${listeners}")"
  if [[ "${line}" == *'"rootlessport"'* ]]; then held+=("${port}"); else wrong+=("${port}"); fi
done
if (( ${#wrong[@]} )); then
  bad "VM_PERSONAL_HOST's ports ${wrong[*]} are not the account's relay's: make up, then ss -ltnp names what holds them"
elif (( ${#held[@]} )); then
  pass "every published port, ${held[*]}, is the account's own relay on ${VM_PERSONAL_HOST}"
fi
if nft list table inet personal >/dev/null 2>&1; then
  if fw_out="$("${ROOT}/scripts/firewall.sh" --check 2>&1)"; then
    pass "table inet personal is loaded and matches .env, as does /etc/nftables.conf, which nftables.service loads at boot"
  else
    bad "the firewall, as loaded or as persisted, is not what .env renders: sudo ./scripts/firewall.sh:"
    printf '%s\n' "${fw_out}" | sed 's/^/      /'
  fi
else
  bad "table inet personal is not loaded: every published port is open to the LAN"
fi

# --- backups and timers ---------------------------------------------------------
# restore.sh leaves this while CONFIG_ROOT is half a restore, and backup.sh
# refuses every night until it is gone: the archive's age would say so only a
# day later.
if [[ -e /var/lib/selfhost-personal/restore-unfinished ]]; then
  bad "a restore has not finished, and backup.sh refuses until it has: $(head -n1 /var/lib/selfhost-personal/restore-unfinished). Run it again (docs/05-operations.md, Backups)"
else
  pass "no restore is left unfinished"
fi
# The nightly archive must be from last night: 26 hours allows for the
# timer's randomised delay and a long run, and still catches one night
# missed. Its copy off the VM starts an hour and fifty minutes behind it,
# each with up to twenty minutes' random delay, so the newest pushed archive
# may be some two hours older before a night is missing.
newest="$(find "${BACKUP_DEST}" -maxdepth 1 -type f -name 'personal-*.tar.gz' -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n1)"
if [[ -z "${newest}" ]]; then
  bad "${BACKUP_DEST} holds no archive: nothing here has ever been backed up. sudo make backup"
else
  hours=$(( ($(date +%s) - ${newest%%.*}) / 3600 ))
  if (( hours < 26 )); then
    pass "the newest archive, ${newest#* }, is ${hours}h old"
  else
    bad "the newest archive, ${newest#* }, is ${hours}h old: last night's backup did not run, or failed. systemctl status personal-backup.service"
  fi
fi
if [[ -z "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
  note "BACKUP_OFFBOX_REMOTE is empty: every archive stays on this host and goes with it. The operator's decision (docs/05-operations.md, Backups)"
else
  marker="$(find "${BACKUP_DEST}" -maxdepth 1 -type f -name 'personal-*.tar.gz.pushed' -printf '%f\n' 2>/dev/null | sort | tail -n1)"
  if [[ -z "${marker}" ]]; then
    bad "no archive has been copied off the VM: sudo make backup-push"
  else
    made="$(stat -c %Y "${BACKUP_DEST}/${marker%.pushed}" 2>/dev/null || stat -c %Y "${BACKUP_DEST}/${marker}")"
    hours=$(( ($(date +%s) - made) / 3600 ))
    if (( hours < 28 )); then
      pass "the newest archive copied off the VM, ${marker%.pushed}, is ${hours}h old"
    else
      bad "the newest archive copied off the VM, ${marker%.pushed}, is ${hours}h old: the last push did not run, or failed. systemctl status personal-backup-push.service"
    fi
  fi
fi

# The timers .env asks for, enabled and waiting, and none it does not: a
# household timer left behind writes to a budget after .env turned it off,
# and a push timer with nowhere to push fails every night.
want=(personal-backup personal-drill personal-smoke)
unwanted=()
if [[ -n "${BACKUP_OFFBOX_REMOTE:-}" && -n "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  want+=(personal-backup-push)
else
  unwanted+=(personal-backup-push)
fi
if [[ "${HOUSEHOLD_MIRROR:-false}" == true ]]; then
  want+=(personal-household)
else
  unwanted+=(personal-household)
fi
if [[ "${HOUSEHOLD_RENT:-false}" == true ]]; then
  want+=(personal-rent)
else
  unwanted+=(personal-rent)
fi
if [[ "${HOUSEHOLD_BILLS:-false}" == true ]]; then
  want+=(personal-bills)
else
  unwanted+=(personal-bills)
fi
if profile_on circle; then
  want+=(personal-circle)
else
  unwanted+=(personal-circle)
fi
idle=()
for t in "${want[@]}"; do
  [[ "$(systemctl is-active "${t}.timer" 2>/dev/null)" == active && "$(systemctl is-enabled "${t}.timer" 2>/dev/null)" == enabled ]] \
    || idle+=("${t}.timer")
done
stray=()
for t in "${unwanted[@]}"; do
  [[ "$(systemctl is-active "${t}.timer" 2>/dev/null)" == active ]] && stray+=("${t}.timer")
done
(( ${#idle[@]} )) && bad "timers .env asks for are not enabled and waiting: $(listed "${idle[@]}"): sudo ./scripts/schedule.sh"
(( ${#stray[@]} )) && bad "timers .env does not ask for are active: $(listed "${stray[@]}"): sudo ./scripts/schedule.sh"
(( ${#idle[@]} + ${#stray[@]} )) || pass "the timers .env asks for are enabled and waiting, and no other: $(listed "${want[@]}")"

# The household mirror's last run. A run in progress is waited for, up to its
# unit's own ten minutes, as the timer starts one at once when schedule.sh
# enables it. Its success means both IOU accounts agreed: the job exits
# non-zero when they do not.
if [[ "${HOUSEHOLD_MIRROR:-false}" == true ]]; then
  unit=personal-household.service
  for (( waited = 0; waited < 660; waited += 5 )); do
    [[ "$(systemctl show -p ActiveState --value "${unit}" 2>/dev/null)" == activating ]] || break
    sleep 5
  done
  declare -A last=()
  while IFS='=' read -r key value; do
    last["${key}"]="${value}"
  done < <(systemctl show --timestamp=unix -p ActiveState -p Result -p ExecMainStatus \
             -p ExecMainStartTimestamp -p ExecMainExitTimestamp "${unit}" 2>/dev/null)
  ended="${last[ExecMainExitTimestamp]:-}"
  ended="${ended#@}"
  if [[ ! "${last[ExecMainStartTimestamp]:-}" =~ ^@[0-9]+$ ]]; then
    bad "${unit} has not run since boot, so whether the household mirror works is unverified: systemctl list-timers personal-household.timer"
  elif [[ "${last[ActiveState]:-}" == activating ]]; then
    bad "${unit} is still running after eleven minutes: journalctl -u ${unit}"
  elif [[ "${last[Result]:-}" != success ]]; then
    bad "the household mirror's last run ended '${last[Result]:-unknown}' (status ${last[ExecMainStatus]:-unknown}): journalctl -u ${unit}, and docs/06-household.md, section 8"
  elif [[ ! "${ended}" =~ ^[0-9]+$ ]]; then
    bad "${unit} records no end to its last run, so whether the household mirror works is unverified: journalctl -u ${unit}"
  elif (( $(date +%s) - ended > 3600 )); then
    bad "the household mirror last ran $(( ($(date +%s) - ended) / 60 )) minutes ago, though its timer runs it every fifteen: systemctl list-timers personal-household.timer"
  else
    pass "the household mirror's last run, $(( ($(date +%s) - ended) / 60 )) minutes ago, succeeded, and both IOU accounts agreed"
  fi
  # The model the mirror copies through. It copies whatever the rules split,
  # so a rule changed in Actual (a percentage, the settlement text) leaves
  # both IOU accounts agreeing on the wrong shares, and every run above a
  # success. The check changes nothing. What it prints carries no amount.
  model_rc=0
  model="$(./scripts/household.sh check 2>&1)" || model_rc=$?
  case "${model_rc}" in
    0) pass "both budgets hold the household's model: the IOU accounts, the Shared group and rules S, G and T" ;;
    75) bad "a mirror run held the household job's lock throughout, so whether both budgets hold its model is unverified: journalctl -u ${unit}" ;;
    *) bad "the budgets differ from the household's model, or could not be read: make household puts back what is the job's, and reports the rest (docs/06-household.md, section 3, step 6):"
       grep -E '^(FAIL|note) ' <<<"${model}" | sed 's/^/      /' ;;
  esac
fi

# Up's feed (docs/06-household.md, section 11), which the mirror's timer
# fetches and imports before every run. Each fed partner's last successful
# fetch, from the state file up-fetch writes, and no feed file waiting more
# than a day: the job deletes each one it has imported, so one left behind
# is an import that keeps failing.
if [[ "${HOUSEHOLD_UP:-false}" == true && "${HOUSEHOLD_MIRROR:-false}" != true ]]; then
  note "Up's feed runs by hand alone while HOUSEHOLD_MIRROR is false (make feeds), so how recent it is goes unchecked"
elif [[ "${HOUSEHOLD_UP:-false}" == true ]]; then
  feeds="${CONFIG_ROOT}/household/feeds"
  for p in A B; do
    token="HOUSEHOLD_${p}_UP_TOKEN" name="HOUSEHOLD_${p}_NAME"
    [[ -n "${!token:-}" ]] || continue
    # up-fetch writes the feeds as the stack's account, which could put a
    # link or a FIFO where root reads: the state is read as
    # ../tools/nofollow.py reads a container's file.
    age="$(python3 -I -B - "${ROOT}/../tools" "${CONFIG_ROOT}" household feeds "${p}" .state.json 2>/dev/null <<'AGE'
import datetime, json, sys
sys.path.insert(0, sys.argv[1])
import nofollow
try:
    last = json.loads(nofollow.read(*sys.argv[2:]))["lastOk"]
    then = datetime.datetime.fromisoformat(last.replace("Z", "+00:00"))
    print(int((datetime.datetime.now(datetime.timezone.utc) - then).total_seconds() // 60))
except Exception:
    print("")
AGE
)"
    if [[ -z "${age}" ]]; then
      bad "${!name:-partner ${p}}'s Up feed has never fetched: make feeds, and journalctl -u personal-household.service"
    elif (( age > 360 )); then
      bad "${!name:-partner ${p}}'s Up feed last fetched $(( age / 60 )) hours ago: journalctl -u personal-household.service"
    else
      pass "${!name:-partner ${p}}'s Up feed last fetched ${age} minutes ago"
    fi
  done
  waiting="$(find "${feeds}" -name 'up-*.json' -mmin +1440 2>/dev/null | wc -l)"
  if (( waiting )); then
    bad "${waiting} Up feed file(s) have waited more than a day to be imported: journalctl -u personal-household.service"
  else
    pass "no Up feed file has waited more than a day to be imported"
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
