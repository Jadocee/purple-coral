#!/usr/bin/env bash
# Post-deployment smoke test. Run it on the Pi, after the stack is up.
#
# validate.sh proves the configuration is coherent. This proves the deployment
# is alive: that the containers stayed up rather than crash-looping, that DNS
# resolves and rewrites, that DNS_VIP, when failover is on, is held by a
# healthy node with a standby ready to take it and the sync keeping it current,
# that Traefik holds one wildcard rather than a certificate per hostname, that
# Squid denies private destinations, that a ban reaches the host bouncer and
# drops a packet, that wg-easy's database still agrees with .env, its setup
# wizard is closed and no admin account opens with its password alone, that
# Authentik holds what its blueprints declare and its outpost refuses a
# request without a session, that Uptime Kuma holds the monitors declared for
# it, that the router offers the Pi nothing to manage it or open a port with,
# and that the one public record points where it should while DOMAIN publishes
# none.
# It exists because every other check here is static.
#
# Read-only apart from one cached fetch through Squid, throwaway containers:
# one on gw_socket, which asks the socket proxy what it serves, one on
# gw_logs, which asks Dozzle whether its setup window is shut, and a few on
# gw_edge and gw_socket, which must not reach Dozzle at all. A two-minute
# CrowdSec decision for a documentation address, deleted before the run ends
# though its alert stays in CrowdSec's history, two datagrams forged onto
# loopback, and, under --strict, the time it listed the containers.
# Safe to re-run.
#
# Every check must be able to fail. This repository has shipped three checks
# that could not: a `nft list set` naming a table that never existed, a
# certificate check blind to Compose labels, and. In the first version of this
# very file. `curl -w '%{http_code}' ... || echo 000`, which captures "000000"
# because curl writes its own "000" AND exits non-zero, leaving every
# `== "000"` branch unreachable and a dead Traefik reported as healthy. A check
# that cannot detect its own failure is worse than no check, because it is
# quoted as evidence. Anything that could not be run is counted and named at the
# end rather than passing quietly.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
skipped=()
# Unattended, a check that could not run is a failure: scheduled on a host
# without dig or openssl, a lenient run would succeed forever while checking a
# fraction of what it claims. By hand, a skip is just a skip.
STRICT=0
[[ "${1:-}" == "--strict" ]] && STRICT=1

# What .env leaves out is not a check that did not run: said, and never failing
# --strict, which runs every morning.
note() { printf 'NOTE  %s\n' "$1"; }

# A check that did not run is not a check that passed.
skip() {
  printf 'SKIP  %s\n' "$1"
  skipped+=("$1")
  [[ "${STRICT}" -eq 1 ]] && fail=1
  return 0
}

# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/smoke-lib.sh
source "${STACK_TOOLS}/smoke-lib.sh"
# shellcheck source=scripts/pg-lib.sh
source "${ROOT}/scripts/pg-lib.sh"
# shellcheck source=../tools/keepalived-log.sh
source "${STACK_TOOLS}/keepalived-log.sh"
require_root
load_env "${ROOT}/.env"
# timeout runs a program, never a shell function, so under it this names
# podman itself: the stacks here are root's Podman, which pm runs for root
# (../tools/podman.sh). timeout pm found no command, and each probe it ran
# was skipped (observed).

# Failover is optional. With DNS_VIP and STANDBY_LAN_IP empty there is no
# keepalived, no floating address and no standby, and that is a choice, not a
# fault. validate.sh refuses one without the other.
FAILOVER=0
[[ -n "${DNS_VIP:-}" && -n "${STANDBY_LAN_IP:-}" ]] && FAILOVER=1

need() { command -v "$1" >/dev/null 2>&1; }

# curl writes the status itself, including "000" on a failed transfer, so there
# must be no `|| echo` fallback here: that was the defect described above.
http() { curl -sS -o /dev/null -w '%{http_code}' --max-time "$1" "${@:2}" 2>/dev/null; }

# Asks HOST, pinned to the Pi, each "METHOD PATH" after the first five
# arguments, and passes when Traefik answered every one itself, 418 from the
# refusal ROUTER on chain-internal, ahead of APP's own route. WHAT names what
# is refused, and SIGNED_IN what a signed-in session would reach without it.
#   refused_probes HOST ROUTER APP WHAT SIGNED_IN "METHOD PATH"...
refused_probes() {
  local host="$1" router="$2" app="$3" what="$4" signed_in="$5" probe method path code why asked=0
  local -a pin=(--resolve "${host}:443:${PI_LAN_IP}") args unrefused=()
  shift 5
  for probe in "$@"; do
    read -r method path <<<"${probe}"
    args=(-X "${method}")
    [[ "${method}" == POST ]] && args+=(-H 'Content-Type: application/json' -d '{}')
    code="$(http 8 -k "${pin[@]}" "${args[@]}" "https://${host}${path}")"
    asked=$((asked + 1))
    [[ "${code}" == 418 ]] || unrefused+=("${method} ${path} -> ${code}")
  done
  if (( ${#unrefused[@]} == 0 )); then
    pass "Traefik refuses ${what} at ${host} (418, ${asked} asked from ${PI_LAN_IP})"
    return 0
  fi
  case "${unrefused[0]##* }" in
    000) why="nothing answered on ${PI_LAN_IP}:443" ;;
    404) why="no router matched, neither ${router} nor ${app}'s route is loaded" ;;
    403) why="chain-internal refused the Pi's own address: lan-only no longer admits ${PI_LAN_IP}" ;;
    302) why="forward auth answered instead: ${router} is not loaded, so ${signed_in}" ;;
    *)   why="not Traefik's 418: ${router} is not loaded, or not ahead of ${app}'s route" ;;
  esac
  bad "${host} answered ${unrefused[*]}: ${why}"
}

need podman || { echo "podman is not installed: run this on the Pi, after 'make up'." >&2; exit 1; }

# A probe's hosts lines on a network, one for each service the stacks fix an
# address for there: no network has a name service (scripts/host-prep.sh), so
# a container finds a neighbour by the line its stack gives it, and a probe by
# the same.
probe_hosts() {
  python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --profile '*' --format json 2>/dev/null |
    python3 -I -c '
import json, sys
model = json.load(sys.stdin)
key = next((k for k, n in (model.get("networks") or {}).items() if n.get("name") == sys.argv[1]), None)
for name, svc in sorted(model["services"].items()):
    addr = ((svc.get("networks") or {}).get(key) or {}).get("ipv4_address")
    if addr:
        print("--add-host=%s:%s" % (name, addr))' "$1"
}
mapfile -t edge_hosts < <(probe_hosts gw_edge)
mapfile -t socket_hosts < <(probe_hosts gw_socket)
mapfile -t logs_hosts < <(probe_hosts gw_logs)

# ---------------------------------------------------------------------------
# The containers are up and stayed up. A crash loop presents as a running
# container to anything that only asks "is it there", both bring-up failures
# this repository has found (Squid's /dev/stdout, Unbound's root-hints) look
# healthy between restarts. Squid now runs under Pebble, which restarts it
# inside a container Podman still reports as running, so a Squid failure never
# shows here at all. The :3128 check below is what catches it.
#
# systemd restarts a unit whose container exits, each time with a container of
# its own, and the unit's NRestarts counts those restarts. It survives a
# daemon-reload, and falls back to 0 only when the unit is started by other
# means: by hand, by make up for a change, or at boot (observed on systemd
# 257). An unchanged unit keeps its count through make up, so the count of a
# restart that healed itself, such as Traefik's after a power cut (AGENTS.md
# §5), stays above 0 for good. The daily run therefore records when it listed
# the containers, and a count above 0 is reported only when the container last
# started after that: once per restart, and at every run for a crash loop,
# which starts again after each one. Health is read as well, because a unit
# `make up` has just restarted starts at 0, so `make up && make smoke` is the
# window in which a slow crash loop shows the lowest count.
# ---------------------------------------------------------------------------
listed_file=/var/lib/gateway-smoke/containers-listed
listed_prev="$(cat "${listed_file}" 2>/dev/null)"
listed_now="$(date +%s)"
# systemd's counts start again at boot, so a listing from before this boot
# covers nothing. That also keeps a restart made while the clock was still
# stale after a power cut from dating itself before the listing: neither board
# has a real-time clock.
boot="$(awk '/^btime /{print $2}' /proc/stat 2>/dev/null)"
[[ "${listed_prev}" =~ ^[0-9]+$ && "${boot}" =~ ^[0-9]+$ &&
   "${listed_prev}" -ge "${boot}" && "${listed_prev}" -le "${listed_now}" ]] || listed_prev=0
# Each service COMPOSE_PROFILES enables, as the stacks' model gives them, with
# its container's name. The standby sync is under a profile of its own, which
# no .env enables: its timer runs it, and its unit's result is checked below.
mapfile -t enabled < <(python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --format json 2>/dev/null |
  python3 -I -c 'import json, sys
for name, svc in sorted(json.load(sys.stdin)["services"].items()):
    print(name, svc.get("container_name") or name)')
if (( ${#enabled[@]} == 0 )); then
  bad "the stacks' model lists no services, so none of their containers can be checked"
  echo; echo "Nothing else can be checked."; exit 1
fi

restarting=""; reported=""; notrunning=""; unhealthy=""; missing=""; total=0
for entry in "${enabled[@]}"; do
  read -r svc name <<<"${entry}"
  # config-render runs once at each start of the stacks and exits. Its unit
  # stays active, with how it ended.
  if [[ "${svc}" == config-render ]]; then
    render="$(stack_unit_show "${name}.service" ActiveState Result)"
    [[ "${render}" == "active success" ]] || notrunning+="${name}(its unit ${render// //}) "
    continue
  fi
  total=$((total + 1))
  count="$(pm_ctl show -p NRestarts --value "${name}.service" 2>/dev/null)"
  [[ "${count}" =~ ^[0-9]+$ ]] || count=0
  state="$(pm inspect -f '{{.State.Status}}' "${name}" 2>/dev/null)"
  health="$(pm inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "${name}" 2>/dev/null)"
  # Unreadable counts as just now, so a restart is never passed for want of a
  # date.
  started="$(pm inspect -f '{{.State.StartedAt.Unix}}' "${name}" 2>/dev/null)"
  [[ "${started}" =~ ^[0-9]+$ ]] || started="${listed_now}"
  case "${state}" in
    running)
      # Started again within the hour is a loop in progress, whatever an
      # earlier listing saw. That matters to a run by hand soon after one.
      if [[ "${count}" -gt 0 ]] &&
         [[ "${started}" -gt "${listed_prev}" || $((listed_now - started)) -lt 3600 ]]; then
        up=$(( (listed_now - started) / 60 ))
        [[ ${up} -lt 120 ]] && up="${up} min" || up="$((up / 60)) h"
        restarting+="${name}(${count}, up ${up}) "
      elif [[ "${count}" -gt 0 ]]; then
        reported+="${name}(${count}) "
      fi
      [[ "${health}" == "unhealthy" ]] && unhealthy+="${name} "
      # A startup check holds a container at starting until it first passes,
      # so one that never passes reads starting, never unhealthy. Fifteen
      # minutes is past every service's start period and retries.
      [[ "${health}" == "starting" && $((listed_now - started)) -gt 900 ]] &&
        unhealthy+="${name}(starting for $(( (listed_now - started) / 60 )) min) "
      ;;
    # Each unit removes its container as it stops, so one stopped, failed or
    # never started has none: removed by hand, or never started by an 'up'
    # that stopped part way.
    "") missing+="${name}(its unit $(stack_unit_show "${name}.service" ActiveState SubState | tr ' ' /)) " ;;
    *) notrunning+="${name}(${state}) " ;;
  esac
done

since_text=""
[[ "${listed_prev}" -gt 0 ]] &&
  since_text=" since the daily run at $(date -d "@${listed_prev}" '+%F %H:%M')"
# Only the unattended run records its listing, so a run by hand never keeps
# the next daily one from reporting a restart.
if [[ ${STRICT} -eq 1 ]]; then
  { mkdir -p "${listed_file%/*}" && echo "${listed_now}" >"${listed_file}"; } 2>/dev/null ||
    note "could not record this listing in ${listed_file}, so the next run reports these restarts again"
fi

[[ -z "${missing}" ]] || bad "services with no container at all: ${missing}. make up starts them"
if [[ -n "${notrunning}" ]]; then
  bad "containers not running: ${notrunning}"
elif [[ -n "${unhealthy}" ]]; then
  bad "containers running but unhealthy: ${unhealthy}"
elif [[ -n "${restarting}" ]]; then
  bad "containers have restarted, which reads as running: ${restarting}"
  printf '      a crash loop is the failure this catches: check their logs. One that has healed is\n'
  printf '      not reported again by the next daily run. ../tools/stack.sh . restart <service> clears its count now\n'
elif [[ -z "${missing}" ]]; then
  pass "every service has its container: ${total} up, none restarted${since_text}, none unhealthy"
fi
[[ -n "${reported}" ]] &&
  note "restarted before the daily run at $(date -d "@${listed_prev}" '+%F %H:%M'), which saw them: ${reported}. ../tools/stack.sh . restart <service> clears the count"

# ---------------------------------------------------------------------------
# DNS end to end. Resolving proves AdGuard answered. The rewrite proves the
# wizard step nothing here renders was actually done. Six rows of
# docs/02-networking.md's coverage matrix depend on that rewrite, and without it
# a fresh install resolves every internal name publicly and looks healthy.
#
# Until its setup wizard is done AdGuard runs no DNS server at all (v1.0.3
# internal/home/home.go L912-L921), so every lookup here would fail for that one
# reason, each with a different wrong diagnosis. Its install API answers 200 in
# exactly that state, so it is asked first. dig prints its own errors on stdout,
# so only address lines count as answers (ask, above).
# ---------------------------------------------------------------------------
agh_ip="$(stack_fixed_address adguardhome gw_dns 2>/dev/null)"
[[ "${agh_ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || agh_ip=""
agh_wizard=0
if [[ -n "${agh_ip}" ]] && need curl &&
   [[ "$(http 5 "http://${agh_ip}:3000/control/install/get_addresses")" == 200 ]]; then
  agh_wizard=1
fi

if [[ ${agh_wizard} -eq 1 ]]; then
  bad "AdGuard's setup wizard is still open, so it serves no DNS and whoever posts it first owns it: nothing"
  printf '      answers on %s:53 until make adguard completes it from this host with .env'"'"'s account\n' "${PI_LAN_IP}"
  printf '      (docs/01-install.md, Post-install). The DNS checks below wait for it.\n'
elif need dig; then
  # The rewrite is the answer AdGuard gives on its own, so it alone says
  # whether anything answers on 53. A public name waits on Unbound's
  # recursion, which a WAN outage stops, and AdGuard's wait for its upstream
  # outlasts dig's, so a public name unanswered is Unbound's, not AdGuard's.
  ask "media.${DOMAIN}" "${PI_LAN_IP}"; rc=$?; rewrite="${dns_addr}"
  if [[ ${rc} -eq 9 ]]; then
    bad "nothing answers on ${PI_LAN_IP}:53. gw-adguardhome is down, or is not publishing 53 there"
  else
    if [[ "${rewrite}" == "${PI_LAN_IP}" ]]; then
      pass "split horizon: *.${DOMAIN} resolves to ${PI_LAN_IP}"
    elif [[ -z "${rewrite}" ]]; then
      bad "media.${DOMAIN} does not resolve: the *.${DOMAIN} rewrite is missing from AdGuard"
    else
      bad "media.${DOMAIN} resolves to ${rewrite}, not ${PI_LAN_IP}: internal names are going"
      printf '      out to the public record. Add the rewrite in AdGuard (docs/01-install.md)\n'
    fi

    # A public answer can come out of AdGuard's cache for minutes after Unbound
    # has died. This is Unbound's own TTL-0 record, which no cache keeps while
    # AdGuard's cache_ttl_min is 0 (asserted below), so only a live Unbound
    # behind AdGuard can produce it.
    ask alive.gw-health "${PI_LAN_IP}"; alive="${dns_addr}"
    if [[ "${alive}" == 127.0.0.53 ]]; then
      pass "Unbound answers behind AdGuard on ${PI_LAN_IP} (alive.gw-health, TTL 0, never cached)"
    else
      bad "alive.gw-health came back as ${alive:-no address} through ${PI_LAN_IP}, not 127.0.0.53: Unbound"
      printf '      is down, or AdGuard'"'"'s upstream is not 172.28.1.53:53 (docs/01-install.md, Post-install)\n'
    fi

    ask example.com "${PI_LAN_IP}"; public="${dns_addr}"
    if [[ -n "${public}" ]]; then
      pass "AdGuard answers a public name on ${PI_LAN_IP}:53"
    else
      bad "AdGuard answers on ${PI_LAN_IP}:53 but has no address for example.com (${dns_status}). Unbound"
      printf '      cannot recurse (the WAN is down, or the clock is too stale for DNSSEC)\n'
    fi

    # That public name can come out of Unbound's cache for an hour after
    # recursion stops. A name no cache holds cannot (scripts/recursion.sh).
    if said="$("${ROOT}/scripts/recursion.sh" 2>&1)"; then
      pass "${said}"
    else
      bad "${said}"
    fi
  fi
else
  skip "DNS checks: dig is not installed (apt install dnsutils)"
fi

clock_kept

# ---------------------------------------------------------------------------
# DNS_VIP and the standby, when failover is on. DHCP then advertises DNS_VIP
# alone, so this is the path every LAN client takes. PI_LAN_IP above is the
# static consumers' path, and with failover off it is everyone's.
# keepalived is not taken at its word: once it has dropped a script it thinks
# insecure it runs on, active and healthy-looking, with no health check at all.
# So its journal is read, and where the VIP sits is compared with this Pi's
# health as keepalived's own probe script measures it.
# ---------------------------------------------------------------------------
if ! need ip; then
  skip "LAN addressing: the ip command is not available"
else
  # ip_nonlocal_bind lets a publish on a mistyped PI_LAN_IP succeed and listen
  # on nothing, so a wrong address no longer fails loudly anywhere else.
  lan_addrs="$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1)"
  if grep -Fqx "${PI_LAN_IP}" <<<"${lan_addrs}"; then
    pass "${PI_LAN_IP} is assigned to ${LAN_IF}"
  else
    bad "${PI_LAN_IP} is not assigned to ${LAN_IF} (it holds: ${lan_addrs//$'\n'/ }). Under"
    printf '      ip_nonlocal_bind every publish on it succeeds and listens on nothing\n'
  fi
  # DNS_VIP is added inside the LAN prefix so that it stays a secondary. As this
  # Pi's source address, replies would go to whichever node holds it.
  src="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n1)"
  if [[ "${src}" == "${PI_LAN_IP}" ]]; then
    pass "this Pi's own traffic leaves from ${PI_LAN_IP}"
  else
    bad "this Pi's traffic to the internet leaves from ${src:-nowhere (no route)}, not ${PI_LAN_IP}"
  fi
  if [[ "${LAN_IF}" == wl* ]]; then
    note "Wi-Fi: LAN_IF is ${LAN_IF}, so the radio stays on"
  elif ! ip -o link show wlan0 >/dev/null 2>&1; then
    pass "wlan0 is absent (the radio is disabled)"
  elif grep -qE '<([^>]*,)?UP(,[^>]*)?>' < <(ip -o link show wlan0 2>/dev/null); then
    bad "wlan0 is up: host-prep.sh disables the radio (dtoverlay=disable-wifi). Reboot if it has run"
  else
    pass "wlan0 exists but is down"
  fi
fi

# IPv6 is off end to end, and nothing here filters or resolves it (AGENTS.md
# §5). This Pi routes none, and whether a router offers the LAN any is asked
# below, with what the LAN's DHCP hands out. The kernel forwards on any
# non-zero value (ip6_forward, Linux 6.12).
v6fwd="$(cat /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null)"
if [[ ! -d /proc/sys/net/ipv6 ]]; then
  pass "this kernel has no IPv6, so the Pi forwards none"
else
  case "${v6fwd}" in
    0) pass "the kernel forwards no IPv6" ;;
    ''|*[!0-9-]*) skip "whether the kernel forwards IPv6: net.ipv6.conf.all.forwarding is unreadable" ;;
    *) bad "the kernel forwards IPv6 (net.ipv6.conf.all.forwarding is ${v6fwd}), through rules written for IPv4:"
       printf '      make reload runs scripts/host-prep.sh, which turns it off\n' ;;
  esac
fi

standby_ok=0
if [[ ${FAILOVER} -eq 1 ]]; then
  if need dig; then
    ask "media.${DOMAIN}" "${DNS_VIP}"; vip_rc=$?; vip_rw="${dns_addr}"
    ask alive.gw-health "${DNS_VIP}"; vip_alive="${dns_addr}"
    if [[ ${agh_wizard} -eq 1 && ${vip_rc} -eq 9 ]]; then
      note "DNS via DNS_VIP: nothing answers there while this Pi holds it and AdGuard's wizard is pending (above)"
    elif [[ "${vip_rw}" == "${PI_LAN_IP}" && "${vip_alive}" == 127.0.0.53 ]]; then
      pass "DNS_VIP ${DNS_VIP} answers the rewrite and Unbound's TTL-0 probe: the DHCP clients' path works"
    elif [[ ${vip_rc} -eq 9 ]]; then
      bad "nothing answers on DNS_VIP ${DNS_VIP}:53. Every DHCP client on the LAN is without DNS"
    else
      bad "DNS_VIP answers media.${DOMAIN} with '${vip_rw:-nothing}' and alive.gw-health with"
      printf "      '%s' (want %s and 127.0.0.53): the node holding it is broken\n" \
        "${vip_alive:-nothing}" "${PI_LAN_IP}"
    fi

    ask "media.${DOMAIN}" "${STANDBY_LAN_IP}"; sb_rc=$?; sb_rw="${dns_addr}"
    ask alive.gw-health "${STANDBY_LAN_IP}"; sb_alive="${dns_addr}"
    if [[ "${sb_rw}" == "${PI_LAN_IP}" && "${sb_alive}" == 127.0.0.53 ]]; then
      standby_ok=1
      pass "the standby at ${STANDBY_LAN_IP} answers the rewrite and Unbound's probe: DNS_VIP has somewhere to go"
    elif [[ ${sb_rc} -eq 9 ]]; then
      bad "no standby: the Pi has nowhere to hand DNS to. Nothing answers on ${STANDBY_LAN_IP}:53"
    else
      bad "no standby: the Pi has nowhere to hand DNS to. ${STANDBY_LAN_IP} answers media.${DOMAIN}"
      printf "      with '%s' and alive.gw-health with '%s' (want %s and 127.0.0.53)\n" \
        "${sb_rw:-nothing}" "${sb_alive:-nothing}" "${PI_LAN_IP}"
    fi
  else
    skip "DNS via DNS_VIP and the standby: dig is not installed (apt install bind9-dnsutils)"
  fi
fi

if [[ ${FAILOVER} -eq 0 ]]; then
  if [[ -n "${DNS_VIP:-}${STANDBY_LAN_IP:-}" ]]; then
    bad "only one of DNS_VIP and STANDBY_LAN_IP is set: failover needs both, or neither (make validate)"
  elif need systemctl && systemctl is-active --quiet keepalived 2>/dev/null &&
       grep -qs '^# Rendered by scripts/failover-setup.sh' /etc/keepalived/keepalived.conf; then
    bad "failover is off, yet keepalived runs this repository's configuration: make failover removes it"
  else
    note "failover is off: the LAN resolves through ${PI_LAN_IP} alone, and nothing covers DNS while its AdGuard is down"
  fi
elif ! need systemctl; then
  skip "keepalived: systemctl is not available"
elif ! systemctl cat keepalived.service >/dev/null 2>&1; then
  bad "failover not installed: make failover. keepalived is absent, so this Pi never holds DNS_VIP"
elif ! systemctl is-active --quiet keepalived; then
  bad "keepalived is installed but not active: this Pi cannot hold DNS_VIP. make failover"
else
  # A git pull, or a value changed in .env, reaches keepalived only through the
  # step that installs it.
  if installed="$("${ROOT}/scripts/failover-setup.sh" --check 2>&1)"; then
    pass "${installed}"
  else
    bad "what keepalived runs is not as .env and this checkout give it. make failover applies it:"
    sed 's/^/      /' <<<"${installed}"
  fi
  keepalived_log
  # PID 1's lines are readable only with the whole system journal. On a long
  # run the journal's size cap rotates away keepalived's start-up lines, and
  # the checks on them could not run. That is not an unreadable journal.
  sys_journal="$(journalctl -q -o cat --no-pager -n 1 _PID=1 2>/dev/null)"
  ka_start="$(systemctl show -p ActiveEnterTimestamp --value --timestamp=unix keepalived 2>/dev/null | tr -d '@')"
  covered=""
  # -r matters: without it, -n 1 with nothing before --until prints the first
  # entry after it, so a rotated journal would read as covering the start.
  [[ "${ka_start}" =~ ^[0-9]+$ ]] &&
    covered="$(journalctl -q -o short-unix --no-pager --system -r --until "@${ka_start}" -n 1 2>/dev/null)"
  if [[ -z "${sys_journal}" ]]; then
    skip "keepalived's journal: the system journal is not readable here (needs root or the systemd-journal group)"
  elif [[ -n "${covered}" && -z "${ka_log}" ]]; then
    skip "keepalived's journal: nothing readable for its current run, although the journal reaches back to its start"
  else
    # After rotation a complaint that survived is still a complaint, but the
    # absence of one proves nothing: the lines that would carry it are gone.
    # A reload line that survived means everything after it did too.
    dropped="$(grep -E "${KA_DROPPED}" <<<"${ka_loaded}" | sort -u | head -n 5)"
    if [[ -n "${dropped}" ]]; then
      bad "keepalived is active but dropped part of its configuration, and runs on without it:"
      printf '%s\n' "${dropped}" | sed 's/^/      /'
    elif [[ -z "${covered}" && ${ka_reloaded} -eq 0 ]]; then
      note "keepalived's start-up lines have rotated out of the journal, so its dropped-script check was not re-read: make failover reloads it and re-checks them"
    else
      pass "keepalived is active and its journal shows no dropped script, track file or VIP$( ((ka_reloaded)) && printf ' since its last reload')"
    fi
    refused="$(grep -E "${KA_REFUSED}" <<<"${ka_loaded}" | sort -u)"
    if [[ -n "${refused}" ]]; then
      bad "keepalived refused a reload, and runs on with the configuration it read before the change:"
      printf '%s\n' "${refused}" | sed 's/^/      /'
      printf '      sudo systemctl restart keepalived applies it, releasing DNS_VIP for a few seconds\n'
    fi
    ka_state="$(grep -oE 'Entering (MASTER|BACKUP|FAULT) STATE' <<<"${ka_log}" | tail -n1 | awk '{print $2}')"
    if [[ -z "${ka_state}" && -z "${covered}" ]] && need ip; then
      if grep -Fqx "${DNS_VIP}" < <(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1); then
        note "keepalived's state, inferred from DNS_VIP on ${LAN_IF} since its transition has rotated out of the journal: MASTER"
      else
        note "keepalived's state, inferred from DNS_VIP's absence from ${LAN_IF} since its transition has rotated out of the journal: BACKUP, or a FAULT that looks the same"
      fi
    else
      case "${ka_state}" in
        FAULT) bad "keepalived is in FAULT: ${LAN_IF} is down or the instance cannot run, so this Pi cannot hold DNS_VIP" ;;
        MASTER|BACKUP) pass "keepalived's instance is ${ka_state}, not FAULT" ;;
        *) skip "keepalived's state: its journal has no 'Entering ... STATE' line for this run" ;;
      esac
    fi
  fi

  if ! need ip || ! need dig; then
    skip "where DNS_VIP sits: ip and dig are both needed"
  else
    holds=0
    here="$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1)"
    grep -Fqx "${DNS_VIP}" <<<"${here}" && holds=1
    handover="$(tr -d '[:space:]' 2>/dev/null </etc/keepalived/handover)"
    # The probes keepalived itself runs, from the same script, so "healthy"
    # here means what it means to keepalived.
    health="${ROOT}/config/static/keepalived/dns-health.sh"
    failing=""
    sh "${health}" adguard "${PI_LAN_IP}" "vrrp-probe.${DOMAIN}" "${PI_LAN_IP}" || failing+="adguard "
    sh "${health}" unbound 172.28.1.53 || failing+="unbound "
    sh "${health}" clock || failing+="clock "
    if [[ -n "${failing}" ]]; then
      bad "keepalived's probes fail on this Pi: ${failing}. It runs below a healthy standby and yields DNS_VIP"
    else
      pass "keepalived's three probes pass on this Pi (adguard, unbound, clock)"
    fi

    if [[ ${holds} -eq 1 && "${handover}" == 1 && ${standby_ok} -eq 1 ]]; then
      bad "handed over, and the standby answers, yet this Pi still holds DNS_VIP: the standby's"
      printf '      keepalived is not taking it: stopped, or its adverts do not reach this Pi\n'
    elif [[ ${holds} -eq 1 && "${handover}" == 1 ]]; then
      note "handed over, but with no healthy standby this Pi keeps DNS_VIP, as designed"
    elif [[ ${holds} -eq 1 ]]; then
      pass "this Pi holds DNS_VIP ${DNS_VIP}"
    elif [[ "${handover}" == 1 ]]; then
      note "handed over: /etc/keepalived/handover is 1, so the standby holds DNS_VIP. Make reclaim when done"
    elif [[ -z "${failing}" ]]; then
      bad "this Pi is healthy but does not hold DNS_VIP: the standby advertises more than 150, or"
      printf '      this Pi recovered under preempt_delay (30 s) ago. Compare both nodes'"'"' keepalived journals\n'
    else
      note "the standby holds DNS_VIP while this Pi's probes fail: the failover is doing its job"
    fi

    # Two MASTERs each answer ARP for the VIP, and clients follow whichever
    # gratuitous ARP they saw last. iputils arping's -D exits 1 on any reply.
    # Other arping implementations give -D a different meaning.
    if [[ ${holds} -eq 1 ]]; then
      if ! need arping; then
        skip "a second holder of DNS_VIP: arping is not installed (make reload installs iputils-arping)"
      elif ! grep -qi iputils < <(arping -V 2>&1); then
        skip "a second holder of DNS_VIP: this arping is not iputils', and its -D means something else"
      else
        dad="$(arping -D -c 2 -I "${LAN_IF}" "${DNS_VIP}" 2>&1)"
        case $? in
          0) pass "no other host answers ARP for DNS_VIP: there is one MASTER" ;;
          1) bad "another host also answers ARP for DNS_VIP: $(grep -oE '\[[0-9A-Fa-f:]{17}\]' <<<"${dad}" | sort -u | tr '\n' ' ')"
             printf '      both nodes are MASTER, and each client uses whichever it heard from last\n' ;;
          *) skip "a second holder of DNS_VIP: arping could not run (it needs CAP_NET_RAW, re-run with sudo)" ;;
        esac
      fi
    fi
  fi
fi

# ---------------------------------------------------------------------------
# What the LAN's DHCP hands each device, asked from the Pi with a DISCOVER
# that no server leases on (../tools/dhcp-offers.py). A resolver beside
# AdGuard's address, or a second server handing out its own, sends some of a
# device's lookups past AdGuard's rewrite, and every name under DOMAIN then
# fails on that device alone (docs/05-router.md §2). client-check.sh sees the
# same from a device.
# ---------------------------------------------------------------------------
dhcp_want="${DNS_VIP:-${PI_LAN_IP}}"
if [[ "${EUID}" -ne 0 ]]; then
  skip "what the LAN's DHCP hands devices: a DISCOVER needs root, as make smoke has"
elif ! offers="$(python3 -I "${ROOT}/../tools/dhcp-offers.py" "${LAN_IF}" 4 2>&1)"; then
  skip "what the LAN's DHCP hands devices: ${offers}"
elif [[ -z "${offers}" ]]; then
  note "no DHCP server answered a DISCOVER on ${LAN_IF} in 4 s, so what devices are handed is unchecked here: ./scripts/client-check.sh checks it from one"
else
  while read -r dhcp_server dhcp_mac dhcp_dns; do
    dhcp_server="${dhcp_server#server=}" dhcp_mac="${dhcp_mac#mac=}" dhcp_dns="${dhcp_dns#dns=}"
    if [[ -n "${ROUTER_IP:-}" && "${dhcp_server}" != "${ROUTER_IP}" ]]; then
      bad "${dhcp_server} (${dhcp_mac}) answers the LAN's DHCP as well as the router, handing out DNS ${dhcp_dns:-none}:"
      printf '      turn its DHCP server off, as an access point'"'"'s must be (docs/05-router.md §2)\n'
    elif [[ "${dhcp_dns}" == "${dhcp_want}" ]]; then
      pass "the router hands devices ${dhcp_want} alone as their DNS server"
    else
      bad "the router hands devices DNS ${dhcp_dns:-none}, not ${dhcp_want} alone: a device asks whichever it likes,"
      printf '      and the names under %s fail on it whenever that is not AdGuard. Leave the secondary empty\n' "${DOMAIN}"
      printf '      (docs/05-router.md §2), then renew each device'"'"'s lease\n'
    fi
  done <<<"${offers}"
fi

# Whether a router offers the LAN IPv6, asked from the Pi with a solicitation
# that no router keeps (../tools/router-adverts.py). The Pi itself takes
# nothing from an advertisement: networkd and the kernel ignore it, and
# gateway.nft drops it. A device takes a way out and often a resolver that
# nothing here filters, while everything at home keeps working
# (docs/05-router.md §1). A Thread border router, such as a smart speaker,
# advertises a private prefix for its own mesh and no more.
if [[ "${EUID}" -ne 0 ]]; then
  skip "whether a router offers the LAN IPv6: a solicitation needs root, as make smoke has"
elif ! adverts="$(python3 -I "${ROOT}/../tools/router-adverts.py" "${LAN_IF}" 4 2>&1)"; then
  skip "whether a router offers the LAN IPv6: ${adverts}"
elif [[ -z "${adverts}" ]]; then
  pass "no router offers the LAN IPv6"
else
  while read -r ra_from ra_mac ra_life ra_nets ra_dns; do
    ra_from="${ra_from#router=} (${ra_mac#mac=})" ra_offer=""
    [[ "${ra_life}" == lifetime=0 ]] || ra_offer+=", a way out"
    ra_nets="$(tr ',' '\n' <<<"${ra_nets#prefixes=}" | grep -vE '^(f[cd]..:.*)?$' | paste -sd,)"
    [[ -z "${ra_nets}" ]] || ra_offer+=", addresses in ${ra_nets}"
    [[ "${ra_dns}" == dns= ]] || ra_offer+=", DNS ${ra_dns#dns=}"
    if [[ -z "${ra_offer}" ]]; then
      note "${ra_from} advertises IPv6 on the LAN for a private network alone, with no way out and no DNS server"
    else
      bad "${ra_from} offers the LAN IPv6: ${ra_offer#, }."
      printf '      Nothing here filters or resolves it: turn it off on that device (docs/05-router.md §1)\n'
    fi
  done <<<"${adverts}"
fi

# Each VM's address held by that VM alone. A device leased one answers ARP for
# it too, so the Pi reaches whichever answered last, and the device itself is
# refused traefik., dns., vpn. and the Pi's sshd, as a VM is
# (docs/05-router.md §1). Proxmox makes its guests' MACs in its own block,
# BC:24:11, while datacenter.cfg names no other. iputils arping prints a line
# for every reply, so two holders show as two MACs.
vm_addrs=""
for vm in media apps personal Renovate; do
  vm_var="VM_${vm^^}_HOST"
  [[ -n "${!vm_var:-}" ]] && vm_addrs+="${vm} ${!vm_var}"$'\n'
done
if [[ -n "${vm_addrs}" ]] && ! need arping; then
  skip "who holds the VMs' addresses: arping is not installed (make reload installs iputils-arping)"
elif [[ -n "${vm_addrs}" ]] && ! grep -qi iputils < <(arping -V 2>&1); then
  skip "who holds the VMs' addresses: this arping is not iputils', whose replies this reads"
elif [[ -n "${vm_addrs}" ]]; then
  while read -r vm vm_ip; do
    [[ -n "${vm}" ]] || continue
    vm_arp="$(arping -c 2 -I "${LAN_IF}" "${vm_ip}" 2>&1)"
    if (( $? > 1 )); then
      skip "who holds ${vm_ip}, the ${vm} VM's address: arping could not run (it needs CAP_NET_RAW, re-run with sudo)"
      continue
    fi
    vm_macs="$(grep -oE '\[[0-9A-Fa-f:]{17}\]' <<<"${vm_arp}" | tr -d '[]' | tr '[:lower:]' '[:upper:]' | sort -u)"
    vm_n="$(grep -c . <<<"${vm_macs}")"
    if (( vm_n == 0 )); then
      note "nothing answers ARP for ${vm_ip}, the ${vm} VM's address: the VM is off, or Proxmox asleep"
    elif (( vm_n > 1 )); then
      bad "${vm_n} devices answer ARP for ${vm_ip}, the ${vm} VM's address: ${vm_macs//$'\n'/, }. Reserve it for the"
      printf '      VM'"'"'s MAC outside the DHCP pool, then renew the other'"'"'s lease (docs/05-router.md §1)\n'
    elif [[ "${vm_macs}" != BC:24:11:* ]]; then
      bad "${vm_ip}, the ${vm} VM's address, is held by ${vm_macs}, not a Proxmox guest: that device is refused traefik.,"
      printf '      dns. and vpn. as the VM would be. Reserve the address for the VM'"'"'s MAC outside the DHCP\n'
      printf '      pool, then renew the device'"'"'s lease (docs/05-router.md §1)\n'
    else
      pass "${vm_ip}, the ${vm} VM's address, is held by one Proxmox guest, ${vm_macs}"
    fi
  done <<<"${vm_addrs}"
fi

# Root's password is typed at whatever answers as the Proxmox host. Once make
# proxmox-host has stored the host's own CA and Traefik has read it, Traefik
# takes no certificate there but one it signed for that address, asked for here
# as Traefik does.
if [[ -n "${PROXMOX_HOST:-}" && -z "${PROXMOX_CA:-}" ]]; then
  note "PROXMOX_CA is empty, so Traefik takes any certificate as the Proxmox host's: make proxmox-host stores the host's CA, then make reload"
elif [[ -n "${PROXMOX_HOST:-}" ]]; then
  if [[ "$(pm exec gw-traefik grep -c 'serversTransport: proxmox' /etc/traefik/dynamic/proxmox.yaml 2>/dev/null)" == 0 ]]; then
    bad "Traefik has not read PROXMOX_CA, so it takes any certificate as the Proxmox host's: make reload"
  elif ! need openssl; then
    skip "the Proxmox host's certificate: openssl is not installed"
  elif ! timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/8006"' _ "${PROXMOX_HOST}" 2>/dev/null; then
    note "nothing answers on ${PROXMOX_HOST}:8006, so the Proxmox host's certificate was not checked: it is off or asleep"
  elif pve_tls="$(timeout 10 openssl s_client -connect "${PROXMOX_HOST}:8006" -verify_ip "${PROXMOX_HOST}" -verify_return_error \
                    -CAfile <(printf -- '-----BEGIN CERTIFICATE-----\n%s\n-----END CERTIFICATE-----\n' "${PROXMOX_CA}") \
                    </dev/null 2>&1)"; then
    pass "the Proxmox host shows a certificate PROXMOX_CA signed for ${PROXMOX_HOST}, and Traefik takes no other there"
  else
    pve_tls="$(sed -n 's/^verify error:num=[0-9]*://p' <<<"${pve_tls}" | head -n 1)"
    bad "${PROXMOX_HOST}:8006 shows no certificate PROXMOX_CA signed for it${pve_tls:+ (${pve_tls})}, so Traefik refuses it:"
    printf '      it was reinstalled or has a new address, or another device answers in its place (docs/failure-modes.md)\n'
  fi
fi

# ---------------------------------------------------------------------------
# The standby sync. The tool it runs exits 0 whatever happened, so the unit's
# result means something only because standby-sync.sh judges the run itself.
# ---------------------------------------------------------------------------
if [[ ${FAILOVER} -eq 0 ]]; then
  # No standby, so nothing to mirror: the failover note above says it once.
  # validate.sh refuses the standby's account without STANDBY_LAN_IP.
  :
elif [[ -z "${STANDBY_ADGUARD_USER:-}" || -z "${STANDBY_ADGUARD_PASSWORD:-}" ]]; then
  # Unconfigured is a state the operator chose, not a check that could not run,
  # so it must not fail the daily --strict run of a Pi whose standby is not yet
  # built.
  note "standby sync: STANDBY_ADGUARD_USER/PASSWORD unset, so nothing mirrors this Pi's rewrites and rules to the standby"
elif ! need systemctl; then
  skip "standby sync: systemctl is not available"
elif ! systemctl is-active --quiet gateway-standby-sync.timer; then
  bad "gateway-standby-sync.timer is not active: run 'make schedule'. The standby is not being mirrored"
else
  sync_result="$(systemctl show -p Result --value gateway-standby-sync.service 2>/dev/null)"
  # Monotonic, like the uptime it is compared with. A run in progress has no
  # exit time yet, so its start stands in.
  sync_at="$(systemctl show -p ExecMainExitTimestampMonotonic --value gateway-standby-sync.service 2>/dev/null)"
  [[ "${sync_at}" =~ ^[1-9][0-9]*$ ]] ||
    sync_at="$(systemctl show -p InactiveExitTimestampMonotonic --value gateway-standby-sync.service 2>/dev/null)"
  now_us="$(awk '{printf "%.0f", $1 * 1000000}' /proc/uptime 2>/dev/null)"
  if [[ "${sync_result}" != success ]]; then
    bad "the last standby sync failed (${sync_result:-unknown}): journalctl -u gateway-standby-sync.service says why"
  elif [[ ! "${sync_at}" =~ ^[1-9][0-9]*$ || ! "${now_us}" =~ ^[0-9]+$ ]]; then
    bad "gateway-standby-sync.service has not run since boot: the standby's copy of the rules has no known age"
  else
    sync_min=$(( (now_us - sync_at) / 60000000 ))
    if (( sync_min < 60 )); then
      pass "the standby sync last succeeded ${sync_min} min ago"
    else
      bad "the standby sync last ran ${sync_min} min ago: the timer fires every 15 minutes, so it has stopped"
    fi
  fi
fi
# The sync trusts the standby's own certificate alone and stops at its expiry,
# so its last 30 days fail here, daily, while there is time to renew it. The
# file is held to validate.sh's shape first: openssl reads DER, which the sync
# cannot, and only the first of several certificates, where the sync trusts each.
if [[ ${FAILOVER} -eq 0 || -z "${STANDBY_ADGUARD_USER:-}" || -z "${STANDBY_ADGUARD_PASSWORD:-}" ]]; then
  :
elif [[ -z "${STANDBY_ADGUARD_CERT:-}" || ! -r "${STANDBY_ADGUARD_CERT}" ]]; then
  bad "STANDBY_ADGUARD_CERT is unset or unreadable: the sync cannot verify the standby (docs/07-standby.md §8)"
elif sb_mode="$(stat -L -c %a "${STANDBY_ADGUARD_CERT}")" && (( (8#${sb_mode} & 8#004) == 0 )); then
  bad "STANDBY_ADGUARD_CERT is mode ${sb_mode}, not readable by all, and the sync reads it as uid 1001: chmod 644 it"
elif [[ "$(grep -c -- '-----BEGIN CERTIFICATE-----' "${STANDBY_ADGUARD_CERT}")" != 1 ]] ||
     grep -q -- 'PRIVATE KEY-----' "${STANDBY_ADGUARD_CERT}"; then
  bad "STANDBY_ADGUARD_CERT is not one PEM certificate and nothing else: make validate says what is wrong"
elif ! need openssl; then
  skip "the standby's certificate: openssl is not installed"
elif ! sb_end="$(openssl x509 -in "${STANDBY_ADGUARD_CERT}" -noout -enddate 2>/dev/null)"; then
  bad "STANDBY_ADGUARD_CERT is not a certificate openssl can read: the sync cannot verify the standby"
elif ! openssl x509 -in "${STANDBY_ADGUARD_CERT}" -noout -checkend $((30 * 86400)) >/dev/null 2>&1; then
  bad "the standby's certificate ends ${sb_end#notAfter=}, within 30 days or already: make adguard on the"
  printf '      standby renews it. Copy its tls/adguard.crt to STANDBY_ADGUARD_CERT. The sync stops at expiry\n'
else
  pass "the standby's certificate, which the sync pins, is good until ${sb_end#notAfter=}"
fi

# ---------------------------------------------------------------------------
# AdGuard's own settings: the ones the probes above depend on and the sync
# copies to the standby. Read at the container's gw_dns address, so a Traefik
# fault cannot hide them, and with the credentials on curl's stdin, never its
# command line. The first refusal stops the run: AdGuard locks an address out
# after five failed logins, and standby-sync.sh and failover-setup.sh log in
# from this host too.
# ---------------------------------------------------------------------------
if [[ ${agh_wizard} -eq 1 ]]; then
  note "AdGuard's settings, not read: they are set in its wizard and DNS settings, which are still to do"
elif [[ -z "${ADGUARD_USER:-}" || -z "${ADGUARD_PASSWORD:-}" ]]; then
  note "AdGuard's settings: ADGUARD_USER and ADGUARD_PASSWORD are not in .env, so cache_ttl_min, the rate limit and the probe ignore lists are unchecked"
elif ! need curl || ! need python3; then
  skip "AdGuard's settings: curl and python3 are both needed"
else
  if [[ -z "${agh_ip}" ]]; then
    bad "could not find gw-adguardhome's address on gw_dns: its settings were not read"
  else
    agh_dir="$(mktemp -d)"
    trap 'rm -rf "${agh_dir}"' EXIT
    # curl's config syntax: backslash and double quote are escaped inside quotes.
    agh_user="${ADGUARD_USER//\\/\\\\}"; agh_user="${agh_user//\"/\\\"}"
    agh_pass="${ADGUARD_PASSWORD//\\/\\\\}"; agh_pass="${agh_pass//\"/\\\"}"
    agh_failed=""
    for ep in dns_info filtering/status rewrite/settings querylog/config stats/config stats; do
      agh_code="$(printf 'user = "%s:%s"\n' "${agh_user}" "${agh_pass}" |
                  curl -sS -K - -o "${agh_dir}/${ep//\//_}.json" -w '%{http_code}' --max-time 10 \
                    "http://${agh_ip}:3000/control/${ep}" 2>/dev/null)"
      if [[ "${agh_code}" != 200 ]]; then
        agh_failed="/control/${ep} returned ${agh_code}"
        break
      fi
    done
    if [[ -n "${agh_failed}" ]]; then
      bad "could not read AdGuard's settings: ${agh_failed}. 401 means ADGUARD_USER/ADGUARD_PASSWORD"
      printf '      no longer match its account, 000 that nothing answered on %s:3000\n' "${agh_ip}"
    else
      verdict="$(FAILOVER="${FAILOVER}" ROUTER_IP="${ROUTER_IP:-}" \
                 ESTATE_HOSTS="${PI_LAN_IP:-} ${STANDBY_LAN_IP:-} ${PROXMOX_HOST:-} ${VM_MEDIA_HOST:-} ${VM_APPS_HOST:-} ${VM_PERSONAL_HOST:-} ${VM_RENOVATE_HOST:-}" \
                 python3 - "${agh_dir}" "${DOMAIN}" 2>&1 <<'AGHPY'
import json, os, sys

where, domain = sys.argv[1], sys.argv[2].lower()
failover = os.environ.get("FAILOVER") == "1"

def load(name):
    with open(os.path.join(where, name + ".json")) as fh:
        return json.load(fh)

try:
    dns, filtering, rewrites, querylog, stats, counts = (
        load(n) for n in ("dns_info", "filtering_status", "rewrite_settings", "querylog_config", "stats_config",
                          "stats"))
except (OSError, ValueError) as exc:
    sys.exit("could not parse AdGuard's answers: %s" % exc)

def check(ok, good, bad):
    print(("OK   " + good) if ok else ("FAIL " + bad))

check(dns.get("cache_ttl_min") == 0,
      "cache_ttl_min is 0, so the TTL-0 probes are never answered from cache",
      "cache_ttl_min is %r, not 0: AdGuard keeps the TTL-0 probe answers that long, so a dead "
      "Unbound still passes keepalived's probe" % dns.get("cache_ttl_min"))
check(dns.get("cache_optimistic") is False,
      "cache_optimistic is off",
      "cache_optimistic is %s: AdGuard serves expired answers, so a dead Unbound looks alive"
      % json.dumps(dns.get("cache_optimistic")))
check(dns.get("ratelimit") == 1000,
      "ratelimit is 1000 queries a second for each device",
      "ratelimit is %r, not 1000: AdGuard drops a device's queries over it with no answer and no line in "
      "its query log, so a browser's page load stalls and a device given a second resolver keeps to it: "
      "make adguard" % dns.get("ratelimit"))
check(dns.get("ratelimit_subnet_len_ipv4") == 32,
      "ratelimit_subnet_len_ipv4 is 32, so each device has its own rate limit",
      "ratelimit_subnet_len_ipv4 is %r, not 32: every device in that prefix shares one budget, "
      "and DNS goes intermittent for all of them under load" % dns.get("ratelimit_subnet_len_ipv4"))
check(dns.get("upstream_dns") == ["172.28.1.53:53"],
      "the upstream is Unbound by address, 172.28.1.53:53",
      "upstream_dns is %s, not [\"172.28.1.53:53\"]: AdGuard resolves an upstream name through "
      "its public bootstrap servers, never its container's resolvers, and the sync copies this to the standby"
      % json.dumps(dns.get("upstream_dns")))
check(dns.get("use_private_ptr_resolvers") is False,
      "use_private_ptr_resolvers is off, so no private address is looked up outside the house",
      "use_private_ptr_resolvers is %s: AdGuard asks 1.1.1.1 and 9.9.9.9, its container's resolvers, for the "
      "name of each private address it meets: make adguard" % json.dumps(dns.get("use_private_ptr_resolvers")))
check(filtering.get("enabled") is True,
      "filtering is enabled",
      "filtering is disabled: nothing is blocked, and the *.%s rewrite is switched off with it" % domain)
check(dns.get("protection_enabled") is True,
      "AdGuard's protection is on",
      "AdGuard's protection is off, so its blocklists block nothing: turn it on under the admin UI's dashboard, "
      "and where Disable protection was given a time, it returns by itself")
empty = [str(f.get("name") or f.get("url")) for f in filtering.get("filters") or []
         if f.get("enabled") and not f.get("rules_count")]
check(not empty, "every blocklist that is on holds rules",
      "no rule is held from %s: its download failed or came empty, and AdGuard tries it again at its next "
      "update: Filters, DNS blocklists, Check for updates" % ", ".join(empty))
check(rewrites.get("enabled") is True,
      "DNS rewrites are enabled",
      "DNS rewrites are disabled: *.%s resolves to the public record" % domain)
probes = {"vrrp-probe." + domain, "alive.gw-health"}
for label, does, doesnt, cfg in (("the query log", "ignores", "does not ignore", querylog),
                                 ("the statistics", "ignore", "do not ignore", stats)):
    if not failover:
        break
    ignored = {str(x).lower().rstrip(".") for x in cfg.get("ignored") or []}
    missing = sorted(probes - ignored)
    check(not missing and cfg.get("ignored_enabled") is not False,
          "%s %s both probe names" % (label, does),
          "%s %s %s: keepalived's probe lands there every two seconds"
          % (label, doesnt, " or ".join(missing) or "the probe names (ignored_enabled is false)"))
# A relay: devices handed the router, or an access point, as their resolver
# ask it, and it asks AdGuard, which then meets one client for them all. The
# rules for TV_HOST, QUEST_HOST, IOT_VACUUM_HOST and VM_MEDIA_HOST match
# nobody, and every device behind it shares one budget of 20 queries a second
# (docs/05-router.md section 2). The router's own lookups are a sliver of a
# day's, so a fifth is the household's. Another client above half, not one of
# the estate's own hosts, is named as a likely relay.
total = counts.get("num_dns_queries") or 0
clients = {}
for row in counts.get("top_clients") or []:
    if isinstance(row, dict):
        for ip, n in row.items():
            clients[str(ip)] = clients.get(str(ip), 0) + (n if isinstance(n, int) else 0)
router = os.environ.get("ROUTER_IP", "")
if isinstance(total, int) and total >= 1000:
    share = clients.get(router, 0) / total if router else 0
    check(share < 0.2,
          "the router asked %d%% of AdGuard's counted queries, so devices ask AdGuard themselves" % (share * 100),
          "the router at %s asked %d%% of AdGuard's counted queries: devices are handed it as their DNS "
          "server, so AdGuard meets one client for them all, the per-device rules miss them and they share "
          "its rate limit. Hand out PI_LAN_IP alone (docs/05-router.md section 2)" % (router, share * 100))
    estate = set(os.environ.get("ESTATE_HOSTS", "").split()) | {router}
    for ip, n in sorted(clients.items(), key=lambda kv: -kv[1]):
        if ip not in estate and n / total >= 0.5:
            print("NOTE %s asked %d%% of AdGuard's counted queries: if it is an access point or a second "
                  "router relaying DNS, every device behind it is one client to AdGuard (docs/05-router.md "
                  "section 2)" % (ip, n * 100 / total))
            break
print("DONE")
AGHPY
)"
      if [[ "${verdict}" != *DONE ]]; then
        bad "AdGuard's settings could not be judged:"
        printf '%s\n' "${verdict}" | sed 's/^/      /'
      else
        while IFS= read -r line; do
          case "${line}" in
            OK*)   pass "AdGuard: ${line#OK   }" ;;
            FAIL*) bad "AdGuard: ${line#FAIL }" ;;
            NOTE*) note "AdGuard: ${line#NOTE }" ;;
          esac
        done <<<"${verdict}"
      fi
      # What make reload applies from .env: the topics ADGUARD_BLOCK names,
      # their lists, rules and the blocked services, with Facebook, Reddit, X
      # and Steam resolving unless it names them (docs/decisions.md, The
      # household's blocked topics follow .env), and the rules for the robot
      # vacuum, the television, the Quest, the work network and the media VM,
      # with the work network's client, from IOT_VACUUM_HOST, TV_HOST,
      # QUEST_HOST, WORK_SUBNET, VM_MEDIA_HOST and their names files: held as
      # those give them, and applied (docs/09-iot.md §6 and §8.3,
      # docs/decisions.md, The Quest is refused Meta's shared CDN, The media VM
      # resolves the names its own scripts call, docs/10-work-devices.md §7).
      # The topics are always checked, so a check that says nothing failed.
      said=0
      while IFS= read -r line; do
        case "${line}" in
          OK*)   pass "AdGuard: ${line#OK    }"; said=1 ;;
          FAIL*) bad "AdGuard: ${line#FAIL  }"; said=1 ;;
          note*) note "AdGuard: ${line#note  }"; said=1 ;;
        esac
      done < <(ADGUARD_URL="http://${agh_ip}:3000" ./scripts/adguard-filters.sh --check 2>/dev/null)
      if [[ ${said} -eq 0 ]]; then
        bad "AdGuard: the topics, the blocked services and the rules for the appliances, the work network and the media VM were not checked: ./scripts/adguard-filters.sh --check says why"
      fi
      # Its look, under the names of the release it runs, which make adguard
      # writes again after an update, and the two ids it finds the menu by
      # (scripts/adguard-setup.sh). The settings it also holds are judged
      # above.
      said=0
      while IFS= read -r line; do
        case "${line}" in
          OK*theme*)   pass "${line#OK    }"; said=1 ;;
          FAIL*theme*) bad "${line#FAIL  }"; said=1 ;;
        esac
      done < <(ADGUARD_URL="http://${agh_ip}:3000" ./scripts/adguard-setup.sh --check 2>&1)
      [[ ${said} -eq 1 ]] || bad "AdGuard's theme was not checked: ./scripts/adguard-setup.sh --check says why"
    fi
    rm -rf "${agh_dir}"
  fi
fi

# ---------------------------------------------------------------------------
# Traefik is serving, and holds one wildcard rather than a certificate per
# hostname. The second is the confirmation AGENTS.md §5 asks for and that
# only first issuance can give.
# ---------------------------------------------------------------------------
if need curl; then
  code="$(http 8 -k --resolve "traefik.${DOMAIN}:443:${PI_LAN_IP}" "https://traefik.${DOMAIN}/")"
  if [[ "${code}" == "000" ]]; then
    bad "nothing answered on ${PI_LAN_IP}:443. Traefik is not serving HTTPS"
  else
    pass "Traefik answers on 443 (traefik.${DOMAIN} -> ${code})"

    # -k above only proves something is listening. This proves what it served,
    # and matches it against the domain: "not the Traefik default" is too weak,
    # because anything terminating TLS in the path would satisfy it.
    if ! need openssl; then
      skip "served-certificate check: openssl is not installed"
    else
      served="$(echo | openssl s_client -connect "${PI_LAN_IP}:443" \
                  -servername "traefik.${DOMAIN}" 2>/dev/null |
                openssl x509 -noout -subject -ext subjectAltName 2>/dev/null)"
      if [[ -z "${served}" ]]; then
        bad "could not read the certificate served on ${PI_LAN_IP}:443"
      elif [[ "${served}" == *"TRAEFIK DEFAULT CERT"* ]]; then
        bad "Traefik is serving its self-signed default certificate, not the wildcard:"
        printf '      ACME has not issued. Check the Cloudflare token and the traefik log\n'
      elif [[ "${served}" == *"*.${DOMAIN}"* || "${served}" == *"traefik.${DOMAIN}"* ]]; then
        pass "the certificate served on 443 covers ${DOMAIN}"
      else
        bad "the certificate served on 443 does not name ${DOMAIN}: something else is"
        printf '      terminating TLS in front of Traefik:\n'
        printf '%s\n' "${served}" | sed 's/^/        /'
      fi
      # The post-quantum key exchange, offered alone, as a client with only
      # it would: agreed, or the handshake fails. OpenSSL has ML-KEM from
      # 3.5, Debian 13's (config/templates/traefik/dynamic/tls.yaml.tmpl).
      if ! grep -qi 'ML-KEM-768' < <(openssl list -kem-algorithms 2>/dev/null); then
        skip "the post-quantum key exchange: this openssl, $(openssl version 2>/dev/null | cut -d' ' -f2), has no ML-KEM, which 3.5 added"
      elif echo | openssl s_client -connect "${PI_LAN_IP}:443" -servername "traefik.${DOMAIN}" \
                 -tls1_3 -groups X25519MLKEM768 >/dev/null 2>&1; then
        pass "Traefik agrees X25519MLKEM768, the hybrid of X25519 and ML-KEM-768, with a client offering it alone"
      else
        bad "Traefik refused X25519MLKEM768 offered alone: every session's keys rest on X25519, which a recording keeps for whoever breaks it"
      fi
    fi
  fi
else
  skip "HTTPS checks: curl is not installed"
fi

# ---------------------------------------------------------------------------
# What lan-only admits, asked from the Pi. Under Podman a connection from the
# Pi to its own published 443 reaches Traefik from ${PI_LAN_IP} (observed),
# where Docker gave it a bridge's address every route refused, and lan-only
# admits it as it does the LAN, so these are asked here and not only by
# client-check.sh. Homarr's MCP endpoints, their discovery documents and any
# request carrying an API key are answered by Traefik itself, 418 from
# homarr-refused on chain-internal, ahead of Homarr's route
# (config/templates/traefik/dynamic/media.yaml.tmpl). The chain split itself,
# lan-only against admin-only, still wants a LAN client: the Pi is one
# address.
# ---------------------------------------------------------------------------
if [[ -z "${VM_MEDIA_HOST:-}" ]]; then
  note "Homarr's refused endpoints: VM_MEDIA_HOST is empty, so no media route is rendered"
elif need curl; then
  hr_pin=(--resolve "mediahub.${DOMAIN}:443:${PI_LAN_IP}")
  hr_asked=0
  hr_wrong=()
  for hr_probe in "POST /api/mcp/oauth/register" "GET /.well-known/oauth-authorization-server" "GET / ApiKey"; do
    read -r hr_method hr_path hr_key <<<"${hr_probe}"
    hr_args=(-X "${hr_method}")
    [[ "${hr_method}" == POST ]] && hr_args+=(-H 'Content-Type: application/json' -d '{"redirect_uris":["https://example.invalid/cb"]}')
    [[ -n "${hr_key}" ]] && hr_args+=(-H "ApiKey: smoke-not-a-key")
    code="$(http 8 -k "${hr_pin[@]}" "${hr_args[@]}" "https://mediahub.${DOMAIN}${hr_path}")"
    hr_asked=$((hr_asked + 1))
    [[ "${code}" == 418 ]] || hr_wrong+=("${hr_method} ${hr_path}${hr_key:+ with an ${hr_key} header} -> ${code}")
  done
  if (( ${#hr_wrong[@]} == 0 )); then
    pass "Traefik refuses Homarr's MCP endpoints, discovery documents and API keys at mediahub.${DOMAIN} (418, ${hr_asked} asked from ${PI_LAN_IP})"
  else
    case "${hr_wrong[0]##* }" in
      000) hr_why="nothing answered on ${PI_LAN_IP}:443" ;;
      404) hr_why="no router matched, neither homarr-refused nor Homarr's route is loaded" ;;
      403) hr_why="chain-internal refused the Pi's own address: lan-only no longer admits ${PI_LAN_IP}" ;;
      302) hr_why="forward auth answered instead: homarr-refused is not loaded, so a signed-in session reaches Homarr's MCP endpoints and can make an API key" ;;
      *)   hr_why="not Traefik's 418: homarr-refused is not loaded, or not ahead of Homarr's route" ;;
    esac
    bad "mediahub.${DOMAIN} answered ${hr_wrong[*]}: ${hr_why}"
  fi
fi

# The first run of Jellyfin, Aurral and Audiobookshelf, which makes an
# administrator for whoever asks first while the application has none, is
# Traefik's to answer, 418 from a router of its own, whatever its case and
# whether or not the application runs: the media VM completes each itself, on
# its own side of the gateway.
if [[ -z "${VM_MEDIA_HOST:-}" ]]; then
  note "the refused first runs of Jellyfin, Aurral and Audiobookshelf: VM_MEDIA_HOST is empty, so no media route is rendered"
elif need curl; then
  first="whoever asks first makes the administrator while there is none"
  refused_probes "media.${DOMAIN}" jellyfin-refused Jellyfin "Jellyfin's first-run API" "${first}" \
    "POST /Startup/User" "GET /startup/configuration/"
  refused_probes "music.${DOMAIN}" aurral-refused Aurral "Aurral's onboarding" "${first}" \
    "POST /api/onboarding/complete" "GET /API/Onboarding/"
  refused_probes "audiobooks.${DOMAIN}" audiobookshelf-refused Audiobookshelf "Audiobookshelf's /init" "${first}" \
    "POST /init" "POST /INIT/"
fi

# Ghostfolio's token sign-in, POST /api/v1/auth/anonymous, signs in as any
# account whose security token is given, around the account's own Authentik
# sign-in, and the anonymous sign-up and the routes that issue a new token,
# an account's own and an administrator's for any account, make one.
# Traefik answers each itself, 418 from ghostfolio-refused on chain-internal,
# in any case and with or without a trailing slash, as Express matches it
# (config/templates/traefik/dynamic/personal.yaml.tmpl).
# The probes carry no session, so were the refusal gone, forward auth would
# stop them before Ghostfolio.
if [[ -z "${VM_PERSONAL_HOST:-}" ]]; then
  note "Ghostfolio's refused token sign-in: VM_PERSONAL_HOST is empty, so no personal route is rendered"
elif need curl; then
  refused_probes "wealth.${DOMAIN}" ghostfolio-refused Ghostfolio "Ghostfolio's token sign-in and sign-up" \
    "a signed-in household member can make a token, or sign in as any account whose token they hold" \
    "POST /api/v1/auth/anonymous" "POST /API/V1/Auth/Anonymous/" "GET /api/v1/auth/anonymous" \
    "POST /api/v1/user" "POST /api/v1/user/access-token" "POST /API/V1/Users/c0ffee/Access-Token/"
fi

# Inbox Zero's webhooks and scheduled calls are the personal VM's relay's,
# never made through here: Traefik answers each itself, 418 from
# inbox-zero-refused on chain-internal (config/templates/traefik/dynamic/
# personal.yaml.tmpl). The probes carry no session, so were the refusal
# gone, forward auth would stop them before Inbox Zero.
if [[ -z "${VM_PERSONAL_HOST:-}" ]]; then
  note "Inbox Zero's refused webhooks: VM_PERSONAL_HOST is empty, so no personal route is rendered"
elif need curl; then
  refused_probes "inbox.${DOMAIN}" inbox-zero-refused "Inbox Zero" "Inbox Zero's webhooks and scheduled calls" \
    "a signed-in session reaches what only the relay should call" \
    "POST /api/google/webhook" "POST /API/Google/Webhook" "GET /api/cron/scheduled-actions" "GET /api/watch/all"
fi

# Nametag's scheduled calls are the personal VM's timer's, made inside its
# container, never through here, and the native apps' and password sign-ins
# are off there: Traefik answers each itself, 418 from nametag-refused on
# chain-internal (config/templates/traefik/dynamic/personal.yaml.tmpl). The
# probes carry no session, so were the refusal gone, forward auth would stop
# them before Nametag.
if [[ -z "${VM_PERSONAL_HOST:-}" ]]; then
  note "Nametag's refused routes: VM_PERSONAL_HOST is empty, so no personal route is rendered"
elif need curl; then
  refused_probes "circle.${DOMAIN}" nametag-refused Nametag "Nametag's scheduled calls and unused sign-ins" \
    "a signed-in session reaches what only the VM's timer should call" \
    "GET /api/cron/send-reminders" "GET /API/Cron/Purge-Deleted" "DELETE /api/dev/clear-rate-limits" \
    "POST /api/auth/native/login" "POST /api/auth/register"
fi

# openNutrition's AI settings, which outrank AI_PROVIDER on the personal VM,
# and its device sign-in, which serves the native apps alone: Traefik answers
# each itself, 418 from opennutrition-refused on chain-internal. Its pairing
# redeem and summary are openGym's web app's to call cross-origin, so their
# preflight must reach openNutrition, never forward auth's redirect, which no
# fetch follows (config/templates/traefik/dynamic/personal.yaml.tmpl).
if [[ -z "${VM_PERSONAL_HOST:-}" ]]; then
  note "openNutrition's routes: VM_PERSONAL_HOST is empty, so no personal route is rendered"
elif need curl; then
  refused_probes "nutrition.${DOMAIN}" opennutrition-refused openNutrition "openNutrition's AI settings and device sign-in" \
    "a signed-in admin could send the couple's meals to an outside provider" \
    "GET /api/v1/admin/ai" "PUT /API/V1/Admin/AI" "POST /api/v1/admin/ai/test" "POST /api/v1/auth/device-code"
  if [[ ",${PERSONAL_PROFILES:-}," == *,nutrition,* ]]; then
    code="$(http 8 -k --resolve "nutrition.${DOMAIN}:443:${PI_LAN_IP}" -X OPTIONS -H "Origin: https://gym.${DOMAIN}" \
      -H 'Access-Control-Request-Method: GET' -H 'Access-Control-Request-Headers: authorization' \
      "https://nutrition.${DOMAIN}/api/v1/integration/summary")"
    case "${code}" in
      204) pass "openGym's preflight to openNutrition's summary reaches openNutrition, past forward auth" ;;
      302) bad "forward auth answered openGym's preflight to openNutrition's summary: opennutrition-integration is not loaded, so no partner's openGym can read their meals" ;;
      502 | 503) note "openNutrition answered openGym's preflight ${code}: it is off or not yet healthy on the personal VM" ;;
      *) bad "openGym's preflight to openNutrition's summary answered ${code}, not 204" ;;
    esac
  fi
fi

# Dawarich's first-run page makes whoever opens it first the administrator,
# and a change at users/me takes the account away. Traefik answers both itself,
# 418 from dawarich-refused on chain-internal, as it does a request that
# carries a key anywhere but where a phone here sends one. A phone's upload
# passes the sign-in on its key, so one with a key that was never made must
# reach Dawarich and be refused there (config/templates/traefik/dynamic/
# personal-polled.yaml.tmpl).
if [[ -z "${VM_PERSONAL_HOST:-}" ]]; then
  note "Dawarich's routes: VM_PERSONAL_HOST is empty, so no personal route is rendered"
elif need curl; then
  printf -v unmade '%064d' 0
  refused_probes "places.${DOMAIN}" dawarich-refused Dawarich "Dawarich's first-run page and a key off the phones' list" \
    "a signed-in session reaches the page that makes an administrator, and a key sent there reaches Authentik's logs" \
    "GET /setup" "GET /SETUP/new" "GET /setup.json" "DELETE /api/v1/users/me" "GET /api/v1/imports?api_key=${unmade}" \
    "POST /api/v1/owntracks/points?api_key=smoke"
  if [[ ",${PERSONAL_PROFILES:-}," == *,places,* ]]; then
    code="$(http 8 -k --resolve "places.${DOMAIN}:443:${PI_LAN_IP}" -X POST -H "Authorization: Bearer ${unmade}" \
      -H 'Content-Type: application/json' -d '{}' "https://places.${DOMAIN}/api/v1/owntracks/points")"
    case "${code}" in
      401) pass "a phone's upload to Dawarich passes the sign-in, and Dawarich refuses a key it never made (401)" ;;
      302) bad "forward auth answered a phone's upload to Dawarich: dawarich-api is not loaded, so no phone reports where it is" ;;
      418) bad "Traefik refused a phone's upload to Dawarich: dawarich-refused is ahead of dawarich-api, so no phone reports where it is" ;;
      2??) bad "Dawarich took an upload with a key it never made (${code})" ;;
      502 | 503 | 504) note "Dawarich answered a phone's upload ${code}: it is off or not yet healthy on the personal VM" ;;
      *) bad "a phone's upload to Dawarich with a key it never made answered ${code}, not 401" ;;
    esac
  fi
fi

if [[ "$(pm inspect -f '{{.State.Running}}' gw-traefik 2>/dev/null)" == true ]]; then
  # Traefik creates acme.json empty at start and fills it on its first save, so
  # an empty file is ACME that has not yet reached Let's Encrypt (observed with
  # the CA unreachable), not a missing volume.
  if ! acme="$(pm exec gw-traefik cat /var/lib/traefik/acme.json 2>/dev/null)"; then
    bad "could not read acme.json from the traefik container: the volume is missing,"
    printf '      or Traefik is not running well enough to exec into\n'
  elif [[ -z "${acme}" ]]; then
    note "acme.json is empty: Traefik has not yet registered with ACME, so it holds no certificate"
  elif ! need python3; then
    skip "acme.json contents: python3 is not installed"
  else
    certs="$(printf '%s' "${acme}" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin) or {}
except Exception:
    raise SystemExit
for body in d.values():
    for c in (body or {}).get("Certificates") or []:
        dom = c.get("domain") or {}
        print("%s|%s" % (dom.get("main", "?"), ",".join(dom.get("sans") or [])))
' 2>/dev/null)"
    count="$(printf '%s' "${certs}" | grep -c . || true)"
    if [[ "${count}" -eq 0 ]]; then
      note "acme.json holds no certificate yet: ACME has not completed a first issuance"
    elif ! grep -q "\*\.${DOMAIN}" < <(printf '%s' "${certs}"); then
      bad "no wildcard in acme.json: every router ordered its own hostname:"
      printf '%s\n' "${certs}" | sed 's/^/        /'
    elif [[ "${count}" -eq 1 ]]; then
      pass "acme.json holds exactly one certificate, and it is the wildcard"
    else
      bad "acme.json holds ${count} certificates: a router is asking for its own"
      printf '      hostname, publishing the internal service map to Certificate Transparency:\n'
      printf '%s\n' "${certs}" | sed 's/^/        /'
    fi
  fi
fi

# The chain split is deliberately NOT tested from here. A connection from the
# Pi reaches Traefik from ${PI_LAN_IP}, netavark masquerading only what comes
# from loopback or a bridge (observed on netavark 1.14), so it is one LAN
# address among the rest: whether admin-only is narrow shows only from a client
# inside the admin range and one outside it. It has to be run from real LAN
# clients. docs/02-networking.md carries it.

# ---------------------------------------------------------------------------
# security.txt, as its server serves it: the file config-render last wrote,
# which must carry .env's contact and expiry as they are now, in UTF-8 text.
# One inside 14 days of its Expires is about to be taken as stale by whoever
# reads it, so it fails while there is still time to renew. Asked inside the
# container, so what is read is what its server serves, with nothing of
# Traefik's between.
# ---------------------------------------------------------------------------
st_hdr="$(mktemp)"
if ! need python3; then
  skip "security.txt: python3 is not installed"
elif ! st_body="$(pm exec gw-security-txt wget -q -S -O - \
                    http://127.0.0.1:8080/.well-known/security.txt 2>"${st_hdr}")"; then
  bad "security-txt did not serve /.well-known/security.txt: $(tail -n1 "${st_hdr}")"
else
  st="$(python3 -c '
import re, sys
from datetime import datetime, timezone

contact, expires, rendered, headers = sys.argv[1:5]
body = sys.stdin.read().rstrip("\n")
head = open(headers, encoding="utf-8", errors="replace").read()
ctype = "".join(re.findall(r"(?im)^\s*content-type:\s*(.*?)\s*$", head)[-1:]).lower().replace(" ", "")
if not re.search(r"\bHTTP/1\.[01] 200\b", head):
    sys.exit(print("FAIL security-txt did not answer 200 for /.well-known/security.txt"))
if not (ctype.startswith("text/plain;") and "charset=utf-8" in ctype.split(";")):
    sys.exit(print("FAIL security.txt is served as %r, not text/plain with charset=utf-8, as RFC 9116 requires"
                   % (ctype or "no type")))
try:
    disk = open(rendered, encoding="utf-8").read().rstrip("\n")
except OSError as e:
    sys.exit(print("FAIL %s cannot be read: %s" % (rendered, e)))
lines = body.split("\n")
if body != disk:
    sys.exit(print("FAIL security-txt serves something other than %s" % rendered))
if "Contact: " + contact not in lines or "Expires: " + expires not in lines:
    sys.exit(print("FAIL security.txt does not carry the SECURITY_CONTACT and SECURITY_EXPIRES in .env: "
                   "make reload renders it again"))
try:
    left = (datetime.fromisoformat(expires.replace("Z", "+00:00")) - datetime.now(timezone.utc)).days
except ValueError:
    sys.exit(print("FAIL SECURITY_EXPIRES %r is not a date-time: make validate says how to write it" % expires))
if left < 0:
    sys.exit(print("FAIL security.txt expired on %s, so its readers take it as stale: set the next date in "
                   "SECURITY_EXPIRES and make reload" % expires))
if left < 14:
    sys.exit(print("FAIL security.txt expires in %d days: set the next date in SECURITY_EXPIRES and make reload"
                   % left))
print("OK security.txt names %s and expires in %d days, served as UTF-8 text" % (contact, left))
' "${SECURITY_CONTACT:-}" "${SECURITY_EXPIRES:-}" "${ROOT}/config/rendered/security-txt/security.txt" \
     "${st_hdr}" <<<"${st_body}" 2>&1)"
  case "${st}" in
    OK*) pass "${st#OK }" ;;
    FAIL*) bad "${st#FAIL }" ;;
    *) bad "the security.txt check did not run to completion: ${st}" ;;
  esac
fi
rm -f "${st_hdr}"

# ---------------------------------------------------------------------------
# Squid. A startup failure shows here as nothing on :3128: Pebble restarts it
# out of Podman's sight. What this adds beyond that is that the internal_dst
# deny actually denies: the control standing between any LAN client and an
# unauthenticated admin UI.
# ---------------------------------------------------------------------------
if need curl; then
  ext="$(http 10 -x "http://${PI_LAN_IP}:3128" http://deb.debian.org/)"
  # 000 is curl's for no answer at all: nothing took the connection, or
  # Squid did and said nothing in time, as it does while its DNS or the
  # internet is down (observed). Only the first is a Squid not running.
  if [[ "${ext}" == "000" ]] && ! timeout 3 bash -c ": </dev/tcp/${PI_LAN_IP}/3128" 2>/dev/null; then
    bad "Squid is not listening on ${PI_LAN_IP}:3128"
    printf '      its own FATAL line: sudo podman exec gw-squid pebble logs squid\n'
  elif [[ "${ext}" == "403" ]]; then
    bad "Squid refused an external request (403): this host is not in its allow list"
  else
    # The deny answers before Squid connects anywhere, so it is checked
    # whatever the internet does.
    outward="proxies outward and denies"
    if [[ "${ext}" == "000" ]]; then
      # An address needs no lookup, so an answer for one puts the silence on
      # Squid's resolver, AdGuard on gw_edge, and none on the internet.
      lit="$(http 8 -x "http://${PI_LAN_IP}:3128" http://1.1.1.1/)"
      if [[ "${lit}" =~ ^[23] ]]; then
        bad "Squid gave no answer in 10 s for deb.debian.org but fetched http://1.1.1.1/ by address: AdGuard on gw_edge is not answering its lookups"
      else
        bad "Squid took a connection on ${PI_LAN_IP}:3128 but gave no answer in 10 s for deb.debian.org, and none that succeeded for http://1.1.1.1/ by address (${lit}): its container cannot reach the internet"
      fi
      outward="denies"
    elif [[ ! "${ext}" =~ ^[23] ]]; then
      bad "Squid returned ${ext} for an external request: it answers, but cannot fetch outward"
      outward="denies"
    fi
    # Proxmox's interface, or with no Proxmox host yet the router: the deny
    # answers before Squid connects, so any LAN address shows it.
    internal="${PROXMOX_HOST:-${ROUTER_IP}}"
    int="$(http 8 -x "http://${PI_LAN_IP}:3128" "http://${internal}:8006/")"
    # And a container by address: Squid shares gw_edge with every admin UI, and
    # the deny names DOCKER_SUBNET apart from the LAN. AdGuard's admin port
    # answers anything but 403 when it is reached.
    edge_ip="$(stack_fixed_address adguardhome gw_edge 2>/dev/null)"
    ctr=""
    [[ -n "${edge_ip}" ]] && ctr="$(http 8 -x "http://${PI_LAN_IP}:3128" "http://${edge_ip}:3000/")"
    if [[ "${int}" != "403" ]]; then
      bad "Squid returned ${int} for an internal destination, not 403: the internal_dst"
      printf '      deny is gone, and any LAN client can reach admin UIs behind the chains\n'
    elif [[ -z "${edge_ip}" ]]; then
      skip "Squid's deny of container addresses: gw-adguardhome has no gw_edge address to ask for"
    elif [[ "${ctr}" == "403" ]]; then
      pass "Squid ${outward} private destinations, the containers' included"
    elif [[ "${ctr}" == "000" ]]; then
      # The deny answers before any connect, so silence is Squid itself.
      bad "Squid gave no answer in 8 s for AdGuard at ${edge_ip}:3000, though it answered for ${internal}"
    else
      bad "Squid returned ${ctr} for AdGuard at ${edge_ip}:3000, not 403. The internal_dst deny"
      printf '      misses the containers (DOCKER_SUBNET), so any LAN client reaches gw_edge by address\n'
    fi
    # And the IoT network, whose appliances take whatever reaches them. Any
    # address in it will do: the deny answers before Squid connects.
    if [[ -n "${IOT_SUBNET:-}" && "${int}" == "403" ]]; then
      iot_ip="${IOT_SUBNET%/*}"
      iot_ip="${iot_ip%.*}.$(( ${iot_ip##*.} + 1 ))"
      iot="$(http 8 -x "http://${PI_LAN_IP}:3128" "http://${iot_ip}/")"
      if [[ "${iot}" == "403" ]]; then
        pass "Squid denies the IoT network, ${IOT_SUBNET}, as it does every private destination"
      else
        bad "Squid returned ${iot} for ${iot_ip}, in IOT_SUBNET, not 403: the internal_dst deny misses the IoT"
        printf '      network, so any LAN client, container or the media VM reaches its appliances through 3128\n'
      fi
    fi
  fi
fi

# ---------------------------------------------------------------------------
# The socket proxy, as Vector sees it. CONTAINERS=1 alone also
# serves archive, export and attach/ws: any file in any container, volumes
# included, and a stdin into one, and stats, which only Dozzle read and which
# its own proxy serves it now. The mounted template refuses them, but a
# container started before it was mounted, or a template that lost its block,
# still answers. So a throwaway container on gw_socket asks for each, and for
# the three reads Vector needs, which a deny that went too far would
# break. Unconfined, Podman 5.4.2's API answers the first five 200 and
# attach/ws 404, where Docker's answered 200 and 400 (observed), so a 403 is
# the template's. It also POSTs to /_ping, which only POST=0 refuses: with
# POST=1 Podman answers it 405, and under Docker a member of gw_socket created
# a network and joined a container to it (observed).
# ---------------------------------------------------------------------------
proxy_image="$(pm inspect -f '{{.Image}}' gw-docker-socket-proxy 2>/dev/null)"
if [[ -z "${proxy_image}" ]]; then
  bad "gw-docker-socket-proxy does not exist: Vector has no API to read"
else
  # The entrypoint renders the template into /tmp/haproxy.cfg at each start,
  # so a block tightened since, by a pull or an edit no 'make reload' has
  # followed, sits unread while the probes below still pass. The running
  # render, its bind line aside, must be this checkout's file.
  # shellcheck disable=SC2016
  running_cfg="$(timeout 20 podman exec gw-docker-socket-proxy cat /tmp/haproxy.cfg </dev/null 2>/dev/null |
                 sed 's|^\(    bind \).*|\1${BIND_CONFIG}|')"
  if [[ -z "${running_cfg}" ]]; then
    skip "whether the socket proxy runs this checkout's template: /tmp/haproxy.cfg could not be read in gw-docker-socket-proxy"
  elif [[ "${running_cfg}" != "$(cat config/static/socket-proxy/haproxy.cfg.template)" ]]; then
    bad "gw-docker-socket-proxy started from another template than config/static/socket-proxy/haproxy.cfg.template: sudo ../tools/stack.sh . restart docker-socket-proxy"
  else
    pass "gw-docker-socket-proxy runs this checkout's template"
  fi
  # The proxy's own image, already here, has a busybox wget. ${c}, ${m}, ${t}
  # and ${p} are the probe shell's own. Without its client every path would
  # read as 000, a proxy that never answered, so the image is asked first.
  # shellcheck disable=SC2016
  sockprobe="$(timeout 120 podman run --rm --pull never --network gw_socket "${socket_hosts[@]}" --read-only \
      --cap-drop ALL --security-opt no-new-privileges --entrypoint sh "${proxy_image}" -c '
    c=gw-docker-socket-proxy
    m=""
    for t in wget sed tail; do command -v "${t}" >/dev/null || m="${m} ${t}"; done
    [ -z "${m}" ] || { echo "MISSING${m}"; exit; }
    for p in "/containers/${c}/archive?path=/etc/hostname" "/v1.44/containers/${c}/archive?path=/etc/hostname" \
             "/containers/${c}/export" "/containers/${c}/changes" "/containers/${c}/top" \
             "/containers/${c}/attach/ws?stream=1&stdin=1" \
             /containers/json "/containers/${c}/json" "/containers/${c}/logs?stdout=1&tail=1" \
             "/containers/${c}/stats?stream=0&one-shot=1" /info /networks; do
      code="$(wget -q -S -T 10 -O /dev/null "http://docker-socket-proxy:2375${p}" 2>&1 |
              sed -n "s/^ *HTTP\/[0-9.]* \([0-9][0-9][0-9]\).*/\1/p" | tail -n 1)"
      echo "${code:-000} ${p%%\?*}"
    done
    code="$(wget -q -S -T 10 -O /dev/null --post-data "" "http://docker-socket-proxy:2375/_ping" 2>&1 |
            sed -n "s/^ *HTTP\/[0-9.]* \([0-9][0-9][0-9]\).*/\1/p" | tail -n 1)"
    echo "POST ${code:-000}"' </dev/null 2>&1)"
  missing="$(sed -n 's/^MISSING //p' <<<"${sockprobe}")"
  if [[ -n "${missing}" ]]; then
    bad "the socket proxy's image has no ${missing// / or }, which the probe runs in it, so what it serves under /containers was not asked"
  elif ! grep -qE '^[0-9]{3} /' <<<"${sockprobe}"; then
    skip "what the socket proxy serves under /containers: no probe container ran on gw_socket: $(tail -n 1 <<<"${sockprobe}")"
  else
    served=""; refused=""; unreached=""
    while read -r code path; do
      case "${code} ${path}" in
        "000 "*) unreached+="${path} " ;;
        "403 "*/json|"403 "*/logs) refused+="${path} " ;;
        *" "*/json|*" "*/logs) [[ "${code}" == 200 ]] || refused+="${path}(${code}) " ;;
        "403 "*) ;;
        *) served+="${path}(${code}) " ;;
      esac
    done < <(grep -E '^[0-9]{3} /' <<<"${sockprobe}")
    post="$(sed -n 's/^POST //p' <<<"${sockprobe}")"
    [[ "${post:-000}" == 000 ]] && unreached+="POST /_ping "
    if [[ -n "${unreached}" ]]; then
      bad "a container on gw_socket could not reach docker-socket-proxy:2375 for: ${unreached% }"
    elif [[ -n "${served}" ]]; then
      bad "the socket proxy hands every gw_socket member what it should refuse: ${served% }"
      printf '      any file in any container, WireGuard keys included: make validate names what is wrong. sudo ../tools/stack.sh . restart docker-socket-proxy applies the template\n'
    elif [[ "${post}" != 403 ]]; then
      bad "the socket proxy answered a POST to /_ping ${post}, not 403, so it passes writes to Podman: every gw_socket member may create a network and join a container to it"
      printf '      make validate names a variable that turns it on. sudo ../tools/stack.sh . up docker-socket-proxy applies stacks/core.yaml\n'
    elif [[ -n "${refused}" ]]; then
      bad "the socket proxy refuses what Vector needs: ${refused% }"
    else
      pass "the socket proxy refuses a POST, container archive, export, changes, top, attach and stats, info and networks, and serves the list, json and logs"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# Dozzle's setup wizard opens, with no login, for 15 minutes after a start that
# finds /data empty, and from v11.3 it attaches remote agents, dialling any
# address it is given, and mints an agent certificate there, which no variable
# locks. The read-only dozzle.yml in /data is what keeps it shut, and a
# container recreated without the mount opens it at once, with every probe
# above still passing. GET /api/setup reports the window without a login. A
# throwaway container on gw_logs, from the proxy's image, asks.
# ---------------------------------------------------------------------------
if [[ -z "${proxy_image}" ]]; then
  skip "whether Dozzle's setup window is shut: the socket proxy's image, which the probe runs in, is not here"
elif ! pm container exists gw-dozzle; then
  skip "whether Dozzle's setup window is shut: gw-dozzle does not exist"
else
  dz_setup="$(timeout 60 podman run --rm --pull never --network gw_logs "${logs_hosts[@]}" --read-only --cap-drop ALL \
      --security-opt no-new-privileges --entrypoint wget "${proxy_image}" \
      -q -T 10 -O - http://dozzle:8080/api/setup </dev/null 2>&1)"
  if [[ "${dz_setup}" == *'"windowOpen":false'* && "${dz_setup}" == *'"canWrite":false'* ]]; then
    pass "Dozzle's setup wizard is shut: /api/setup reports no window and nothing writable"
  elif [[ "${dz_setup}" == *'"windowOpen":true'* || "${dz_setup}" == *'"canWrite":true'* ]]; then
    bad "Dozzle's setup wizard is open to anyone who reaches it: gw-dozzle runs without /data/dozzle.yml: make validate names what its definition lacks, and once that is right, sudo ../tools/stack.sh . up dozzle, or restart in place of up where nothing was wrong with it"
  else
    skip "whether Dozzle's setup window is shut: /api/setup answered nothing readable: $(tail -n 1 <<<"${dz_setup}")"
  fi
fi

# ---------------------------------------------------------------------------
# ntfy's topics name what is down or out of date, so nobody reads one without
# signing in, estate cannot read what the hosts send and reader cannot send.
# Asked of ntfy itself, as its database holds the grants and outlives the
# settings validate.sh reads. The passwords reach curl on a pipe.
# ---------------------------------------------------------------------------
ntfy_ip="$(stack_fixed_address ntfy gw_edge 2>/dev/null)"
# ntfy_ask NAME PASSWORD CURL_ARGS...: the status, signed in where NAME is given.
ntfy_ask() {
  local name="$1" pass="${2//\\/\\\\}"
  shift 2
  { [[ -z "${name}" ]] || printf 'user = "%s:%s"\n' "${name}" "${pass//\"/\\\"}"; } |
    curl -sS -K - -o /dev/null -w '%{http_code}' --max-time 10 "$@" 2>/dev/null
}
if ! need curl || [[ -z "${ntfy_ip}" || -z "${NTFY_PASSWORD:-}" || -z "${NTFY_READER_PASSWORD:-}" ]]; then
  skip "who may read and send ntfy's alerts: curl, ntfy's address and both its passwords are needed"
else
  ntfy_url="http://${ntfy_ip}:8080/alerts" ntfy_wrong=()
  ntfy_own="$(ntfy_ask reader "${NTFY_READER_PASSWORD}" "${ntfy_url}/json?poll=1&since=1s")"
  [[ "$(ntfy_ask "" "" "${ntfy_url}/json?poll=1&since=1s")" == 403 ]] || ntfy_wrong+=("anyone may read them")
  [[ "$(ntfy_ask "" "" -d "A smoke test's, which ntfy was to refuse" "${ntfy_url}")" == 403 ]] || ntfy_wrong+=("anyone may send one")
  [[ "$(ntfy_ask reader "${NTFY_READER_PASSWORD}" -d "A smoke test's, which ntfy was to refuse" "${ntfy_url}")" == 403 ]] || ntfy_wrong+=("reader may send one")
  [[ "$(ntfy_ask estate "${NTFY_PASSWORD}" "${ntfy_url}/json?poll=1&since=1s")" == 403 ]] || ntfy_wrong+=("estate may read them")
  if [[ "${ntfy_own}" != 200 ]]; then
    bad "ntfy answered reader ${ntfy_own:-000} on its alerts, so no phone reads them. 401 means NTFY_READER_PASSWORD is not its password: make reload sets it"
  elif [[ ${#ntfy_wrong[@]} -gt 0 ]]; then
    bad "ntfy's alerts are open wider than config/templates/ntfy/server.yml has them: $(IFS=,; echo "${ntfy_wrong[*]}" | sed "s/,/, /g"). sudo ../tools/stack.sh . restart ntfy grants them again"
  else
    pass "ntfy's alerts: reader alone reads them, and neither it nor a caller with no account sends one"
  fi
fi

# ---------------------------------------------------------------------------
# Dozzle, kept apart. It asks no one to sign in, so a container that reaches
# its port reads every container's logs here and through its agents. Its
# networks say who may (validate.sh), and this asks the running container and
# bridges: gw-dozzle must be on gw_logs and gw_dozzle alone, and throwaway
# containers on gw_edge and gw_socket, its old neighbours, must reach it at no
# address it holds, a network joined by hand included. No network has a name
# service, so an address is all a neighbour has to reach it by.
# ---------------------------------------------------------------------------
dz_nets="$(pm inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' gw-dozzle 2>/dev/null)"
dz_addrs="$(pm inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' gw-dozzle 2>/dev/null)"
if [[ -z "${dz_nets}" ]]; then
  skip "whether Dozzle is kept from its old neighbours: gw-dozzle does not exist"
elif [[ "$(tr ' ' '\n' <<<"${dz_nets}" | sed '/^$/d' | sort | xargs)" != "gw_dozzle gw_logs" ]]; then
  bad "gw-dozzle is on ${dz_nets% }, not gw_logs and gw_dozzle alone, and every container on the others reads every log through it: make up recreates it as stacks/observability.yaml says"
elif [[ -z "${proxy_image}" ]]; then
  skip "whether Dozzle is kept from its old neighbours: the socket proxy's image, which the probe runs in, is not here"
else
  dz_reached=""; dz_unprobed=""
  for net in gw_edge gw_socket; do
    for target in ${dz_addrs}; do
      # Any answer is a reach: /healthcheck answers 500 while Dozzle's proxy is
      # down or full, which wget reports as a failure.
      if reply="$(timeout 30 podman run --rm --pull never --network "${net}" --read-only --cap-drop ALL \
          --security-opt no-new-privileges --entrypoint wget "${proxy_image}" \
          -q -S -T 5 -O - "http://${target}:8080/healthcheck" </dev/null 2>&1)" || [[ "${reply}" == *"HTTP/"* ]]; then
        dz_reached+="${net} to ${target}, "
      elif [[ "${reply}" == *"Error: "* ]]; then
        dz_unprobed+="${net} "
      fi
    done
  done
  if [[ -n "${dz_reached}" ]]; then
    bad "Dozzle answers containers it should not, which read every log through it: ${dz_reached%, }"
  elif [[ -n "${dz_unprobed}" ]]; then
    skip "whether Dozzle is kept from its old neighbours: no probe container ran on $(tr ' ' '\n' <<<"${dz_unprobed}" | sort -u | xargs)"
  else
    pass "gw-dozzle is on gw_logs and gw_dozzle alone, and neither gw_edge nor gw_socket reaches it at ${dz_addrs% }"
  fi
fi

# ---------------------------------------------------------------------------
# Dozzle's own socket proxy. Dozzle does what its switches allow and its
# agents whatever a hub asks, so what keeps it a reader is this policy: each
# read it makes answers, and every write and every other read is refused,
# asked here through the proxy's own socket, which only root reaches on the
# host. The proxy renders its policy into /tmp/haproxy.cfg at each start, so
# one changed since passes every probe while it sits unread.
# ---------------------------------------------------------------------------
if ! pm container exists gw-dozzle-socket-proxy; then
  bad "gw-dozzle-socket-proxy does not exist: Dozzle has no API to read"
else
  dz_cfg="$(timeout 20 podman exec gw-dozzle-socket-proxy cat /tmp/haproxy.cfg </dev/null 2>/dev/null)"
  if [[ -z "${dz_cfg}" ]]; then
    skip "whether Dozzle's socket proxy runs this checkout's policy: /tmp/haproxy.cfg could not be read in gw-dozzle-socket-proxy"
  elif [[ "${dz_cfg}" != "$(cat config/static/socket-proxy/dozzle.cfg)" ]]; then
    bad "gw-dozzle-socket-proxy started from another policy than config/static/socket-proxy/dozzle.cfg: sudo ../tools/stack.sh . restart dozzle-socket-proxy"
  else
    pass "gw-dozzle-socket-proxy runs config/static/socket-proxy/dozzle.cfg as it stands"
  fi
  dz_dir="$(pm volume inspect -f '{{.Mountpoint}}' gw_dozzle_socket 2>/dev/null)"
  # Each request through the socket, its status printed. 000 when none came.
  # The proxy writes the volume, so the socket is reached as
  # ../tools/nofollow.py reaches a container's, never through a link: one to
  # Podman's own socket would take the requests to refuse to the real API.
  dz_policy="$(python3 -I -B - "${ROOT}/../tools" "${dz_dir}" gw-dozzle <<'DZPOLICY'
import http.client, sys
tools, folder, cid = sys.argv[1:4]
sys.path.insert(0, tools)
import nofollow
try:
    nofollow.unix(folder, "docker.sock").close()
except OSError as exc:
    print("unprobed", exc.strerror)
    sys.exit()
class Unix(http.client.HTTPConnection):
    def __init__(self): super().__init__("docker", timeout=10)
    def connect(self):
        self.sock = nofollow.unix(folder, "docker.sock", timeout=10)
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
           "GET /%s/containers/{dozzle}/json", "GET /%s/containers/{dozzle}/logs?stdout=1&tail=1",
           "GET /%s/containers/{dozzle}/stats?stream=0", "GET /%s/events?since=0&until=1"]
refused = ["POST /%s/containers/{dozzle}/stop", "POST /%s/containers/{dozzle}/restart",
           "POST /%s/containers/{dozzle}/exec", "POST /%s/containers/{dozzle}/attach",
           "DELETE /%s/containers/{dozzle}", "GET /%s/containers/{dozzle}/archive?path=/etc/hostname",
           "GET /%s/containers/{dozzle}/export", "POST /%s/images/create?fromImage=alpine",
           "POST /%s/containers/prune", "GET /%s/images/json", "GET /%s/system/df",
           "GET /%s/networks", "GET /%s/volumes", "GET /%s/containers/{dozzle}%%2fjson"]
for want, lines in (("allowed", allowed), ("refused", refused)):
    for line in lines:
        method, target = line.split(" ", 1)
        target = (target % v if "%s" in target else target).replace("{dozzle}", cid)
        print(want, ask(method, target)[0], line.replace("%s", v))
DZPOLICY
)"
  dz_wrong="$(awk '($1 == "allowed" && $2 != 200) || ($1 == "refused" && $2 != 403)' <<<"${dz_policy}")"
  if [[ -z "${dz_policy}" ]]; then
    bad "Dozzle's socket proxy was not probed: python3 printed nothing"
  elif [[ "${dz_policy}" == unprobed* ]]; then
    bad "Dozzle's socket proxy was not probed: ${dz_dir}/docker.sock: ${dz_policy#unprobed }"
  elif [[ -n "${dz_wrong}" ]]; then
    bad "Dozzle's socket proxy answers otherwise than its policy:"
    printf '%s\n' "${dz_wrong}" | sed 's/^/      /'
  else
    pass "Dozzle's socket proxy serves the list, a container's json, logs and stats, events, ping, version and info, and refuses stop, restart, exec, attach, delete, archive, export, pull, prune, images, disk usage, networks and volumes"
  fi
fi

# ---------------------------------------------------------------------------
# Dozzle's agents. Each one DOZZLE_REMOTE_AGENTS names is asked by Dozzle's own
# agent-test, run inside gw-dozzle: an agent that refuses this pair, runs
# another release or does not answer shows here, where Dozzle itself shows only
# a host that is gone. agent-test reads the pair's files as they are now, and
# Dozzle read them when it started, so first the files are held to .env, and
# Dozzle's selfhost.dozzle-pair label, the certificate it was created with, to
# both: host-prep.sh rewriting the files without a recreate leaves Dozzle on
# the old pair while agent-test passes on the new. agent-test reports success
# at Info, so it runs at Info whatever DOZZLE_LEVEL says.
# ---------------------------------------------------------------------------
if [[ -n "${DOZZLE_REMOTE_AGENTS:-}" ]]; then
  if ! pm container exists gw-dozzle; then
    skip "whether Dozzle's agents accept its pair: gw-dozzle does not exist"
  else
    pair_dir=/etc/selfhost-gateway/dozzle-pair
    # The files are root's alone, and the hashes of .env's pair are taken
    # here, from the environment load_env exported, so the key reaches no
    # argument, which every local account can read in /proc.
    {
      pair_state="$(stat -c '%U %a' "${pair_dir}" "${pair_dir}/cert.pem" "${pair_dir}/key.pem" 2>/dev/null | tr '\n' ' ')"
      pair_sums="$(sha256sum "${pair_dir}/cert.pem" "${pair_dir}/key.pem" 2>/dev/null | awk '{print $1}' | xargs)"
      pair_want="$(python3 -I - <<'PAIRFILES'
import base64, hashlib, os
def pem(value, kind):
    body = base64.b64encode(base64.b64decode(value)).decode()
    return "-----BEGIN %s-----\n%s\n-----END %s-----\n" % (kind, "\n".join(body[i:i + 64] for i in range(0, len(body), 64)), kind)
try:
    print(" ".join(hashlib.sha256(pem(os.environ.get(k, ""), kind).encode()).hexdigest()
                   for k, kind in (("DOZZLE_AGENT_CERT", "CERTIFICATE"), ("DOZZLE_AGENT_KEY", "PRIVATE KEY"))))
except ValueError:
    print("unreadable")
PAIRFILES
)"
      if [[ "${pair_state}" != "root 700 root 644 root 600 " ]]; then
        bad "Dozzle's pair in ${pair_dir} is not root's, 0700 with the key 0600 (${pair_state:-missing}): sudo ./scripts/host-prep.sh writes it"
      elif [[ -z "${pair_sums}" || "${pair_sums}" != "${pair_want}" ]]; then
        bad "Dozzle's pair in ${pair_dir} is not .env's DOZZLE_AGENT_CERT and DOZZLE_AGENT_KEY: make reload writes it and recreates Dozzle on it"
      else
        pass "${pair_dir} holds .env's pair, root's, with the key 0600"
      fi
    }
    if [[ "$(pm inspect -f '{{index .Config.Labels "selfhost.dozzle-pair"}}' gw-dozzle 2>/dev/null)" != "${DOZZLE_AGENT_CERT:-}" ]]; then
      bad "gw-dozzle was created on another pair than .env's, and presents it to every agent: make reload recreates it on the new one"
    fi
    hub_release="$(pm inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' gw-dozzle 2>/dev/null)"
    IFS=, read -ra agent_entries <<<"${DOZZLE_REMOTE_AGENTS}"
    for entry in "${agent_entries[@]}"; do
      address="${entry%%|*}"
      address="${address//[[:space:]]/}"
      [[ -n "${address}" ]] || continue
      # Its last line, a JSON record: zerolog writes the process's version
      # first and the agent's after it, and the last of two keys is the one
      # json.loads keeps.
      reply="$(timeout 60 podman exec -e DOZZLE_LEVEL=info gw-dozzle /dozzle agent-test "${address}" </dev/null 2>&1 | tail -n 1)"
      read -r verdict agent_release agent_name < <(python3 -I -c '
import json, sys
try:
    r = json.loads(sys.argv[1])
except ValueError:
    r = {}
ok = r.get("message") == "Successfully connected to agent"
print("ok" if ok else "no", r.get("version", "-") if ok else "-", r.get("name", "-") if ok else "-")
' "${reply}")
      if [[ "${verdict}" != ok ]]; then
        bad "Dozzle's agent at ${address} did not accept this pair, or did not answer: $(python3 -I -c 'import json,sys
try: print(json.loads(sys.argv[1]).get("error") or sys.argv[1])
except ValueError: print(sys.argv[1])' "${reply}" | cut -c1-200)"
      elif [[ "${agent_release}" != "${hub_release}" ]]; then
        bad "Dozzle's agent at ${address} (${agent_name}) runs ${agent_release}, and Dozzle here ${hub_release:-an unknown release}: the two move together, as Dozzle shows another release only as outdated, and an RPC either adds the other lacks"
      else
        pass "Dozzle's agent at ${address} (${agent_name}) accepts this pair, on ${agent_release}"
      fi
    done
  fi
fi

# ---------------------------------------------------------------------------
# The admin dashboard, asked as Traefik asks: at homepage:3000 on gw_edge, by
# the name Traefik sends, it must serve the tiles config-render wrote. A Host
# it does not name must get 400, which is what keeps a name rebound to the Pi
# from reaching it from a browser elsewhere, and its MCP endpoint must be off:
# a container recreated from another definition loses either with every check
# above still passing. A throwaway container on gw_edge, from the proxy's
# image, asks.
# ---------------------------------------------------------------------------
if [[ -z "${proxy_image}" ]]; then
  skip "the admin dashboard: the socket proxy's image, which the probe runs in, is not here"
elif ! pm container exists gw-homepage; then
  bad "gw-homepage does not exist: the admin dashboard at admin.${DOMAIN} is down: make up"
else
  # ${0} is the probe shell's own: the Host Traefik sends.
  # shellcheck disable=SC2016
  hp="$(timeout 60 podman run --rm --pull never --network gw_edge "${edge_hosts[@]}" --read-only --cap-drop ALL \
      --security-opt no-new-privileges --entrypoint sh "${proxy_image}" -c '
    code() { wget -q -S -T 10 -O /dev/null "$@" 2>&1 | sed -n "s/^ *HTTP\/[0-9.]* \([0-9][0-9][0-9]\).*/\1/p" |
             tail -n 1; }
    echo "SERVICES $(code --header "Host: $0" http://homepage:3000/api/services)"
    echo "LINKS $(wget -q -T 10 -O - --header "Host: $0" http://homepage:3000/api/services 2>/dev/null |
                  grep -o "\"href\":\"https://" | wc -l)"
    echo "FOREIGN $(code --header "Host: smoke.invalid" http://homepage:3000/)"
    echo "MCP $(code --header "Host: $0" --post-data "{}" http://homepage:3000/api/mcp)"' \
      "admin.${DOMAIN}" </dev/null 2>&1)"
  services="$(sed -n 's/^SERVICES //p' <<<"${hp}")"
  links="$(sed -n 's/^LINKS *//p' <<<"${hp}")"
  foreign="$(sed -n 's/^FOREIGN //p' <<<"${hp}")"
  mcp="$(sed -n 's/^MCP //p' <<<"${hp}")"
  if [[ ! "${links}" =~ ^[0-9]+$ ]]; then
    skip "the admin dashboard: no probe container ran on gw_edge: $(tail -n 1 <<<"${hp}")"
  elif [[ -z "${services}" ]]; then
    bad "gw-homepage does not answer at homepage:3000 on gw_edge, where Traefik and Uptime Kuma ask, as when it cannot read config/rendered/homepage as nobody. ../tools/stack.sh . logs homepage"
  else
    if [[ "${services}" != 200 ]]; then
      bad "the admin dashboard's tiles answer ${services}, not 200: ../tools/stack.sh . logs homepage"
    elif (( links == 0 )); then
      bad "the admin dashboard serves no links: config/rendered/homepage/services.yaml holds none"
    else
      pass "the admin dashboard reads its configuration: ${links} links, asked as Traefik asks"
    fi
    if [[ "${foreign}" == 400 ]]; then
      pass "the admin dashboard refuses a Host it does not name"
    else
      bad "the admin dashboard answers a Host it does not name with ${foreign:-nothing}, not 400: a name rebound to the Pi reaches it from any browser. HOMEPAGE_ALLOWED_HOSTS in stacks/observability.yaml, then make up"
    fi
    if [[ "${mcp}" == 404 ]]; then
      pass "the admin dashboard's MCP endpoint is off"
    else
      bad "the admin dashboard's MCP endpoint answers ${mcp:-nothing}, not 404: HOMEPAGE_MCP_ENABLED is set on gw-homepage"
    fi
  fi

  # The dashboard proxy's entrypoint renders dashboard.cfg into
  # /tmp/haproxy.cfg at each start, as docker-socket-proxy's does its
  # template, so a policy changed since its last start sits unread while
  # the probes below still pass. Its policy names no ${BIND_CONFIG}, so the
  # render is the file as it is.
  dash_cfg="$(timeout 20 podman exec gw-dashboard-socket-proxy cat /tmp/haproxy.cfg </dev/null 2>/dev/null)"
  if [[ -z "${dash_cfg}" ]]; then
    skip "whether the dashboard's socket proxy runs this checkout's policy: /tmp/haproxy.cfg could not be read in gw-dashboard-socket-proxy"
  elif [[ "${dash_cfg}" != "$(cat config/static/socket-proxy/dashboard.cfg)" ]]; then
    bad "gw-dashboard-socket-proxy started from another policy than config/static/socket-proxy/dashboard.cfg: sudo ../tools/stack.sh . restart dashboard-socket-proxy"
  else
    pass "gw-dashboard-socket-proxy runs this checkout's policy"
  fi

  # Then from inside Homepage, as Homepage asks: dashboard-socket-proxy for
  # what it serves and for each thing it must refuse, inspect, whose Config.Env
  # is every container's environment, above all. Homepage itself for each
  # container tile's state. Uptime Kuma's tally through its widget, and the
  # Security, Hardware and Updates groups' summaries through their widgets, by
  # their age. A proxy started without its mounted policy runs upstream's
  # template, which refuses every container path, so the list fails too.
  hp_sock="$(pm inspect -f '{{range .Mounts}}{{if eq .Name "gw_dashboard_socket"}}{{.Destination}}{{end}}{{end}}' gw-homepage 2>/dev/null)"
  # shellcheck disable=SC2016
  hp_inside="$(timeout 90 podman exec gw-homepage node -e '
    const http = require("http");
    // A probe reads the status alone: what a refusal would have served may be
    // a stream, and is not waited for.
    const ask = (opts, head) => new Promise((resolve) => {
      const req = http.request({ timeout: 15000, ...opts }, (res) => {
        if (head) { resolve([res.statusCode, ""]); res.destroy(); return; }
        let body = "";
        res.on("data", (c) => { body += c; });
        res.on("end", () => resolve([res.statusCode, body]));
      });
      req.on("timeout", () => req.destroy(new Error("timed out")));
      req.on("error", (e) => resolve([0, e.message]));
      req.end();
    });
    const sock = (method, path, head) => ask({ socketPath: process.argv[1] + "/docker.sock", method, path }, head);
    const api = (path) => ask({ host: "127.0.0.1", port: 3000, path });
    (async () => {
      const [code, body] = await sock("GET", "/containers/json?all=1");
      console.log("SOCKET 200 " + code + " GET /containers/json");
      let id = "none";
      try { id = (JSON.parse(body).find((c) => c.Names.some((n) => n.replace(/^\//, "") === "gw-homepage")) || {}).Id || id; } catch (e) {}
      for (const [want, method, path] of [[200, "GET", "/containers/" + id + "/stats?stream=false"],
          [403, "GET", "/containers/" + id + "/json"], [403, "GET", "/containers/" + id + "/logs?stdout=1"],
          [403, "GET", "/containers/" + id + "/stats"], [403, "GET", "/containers/" + id + "/archive?path=/etc/hostname"],
          [403, "POST", "/containers/create"], [403, "GET", "/images/json"], [403, "GET", "/info"]]) {
        const [got] = await sock(method, path, true);
        console.log("SOCKET " + want + " " + got + " " + method + " " + path.replace(id, "{id}").split("?")[0]);
      }
      const [scode, sbody] = await api("/api/services");
      let groups = [];
      try { groups = JSON.parse(sbody); } catch (e) {}
      const tiles = groups.flatMap((g) => g.services.map((s) => ({ ...s, group: g.name })));
      const shown = tiles.filter((s) => s.container && s.server);
      for (const server of [...new Set(shown.map((s) => s.server))]) {
        const [dcode, dbody] = await api("/api/docker/statuses?server=" + encodeURIComponent(server));
        let statuses = null;
        try { statuses = JSON.parse(dbody).statuses; } catch (e) {}
        const missing = statuses ? shown.filter((s) => s.server === server && !statuses[s.container]).map((s) => s.container) : [];
        console.log("STATES " + (statuses ? Object.keys(statuses).length : "ERR" + dcode) + " " + missing.join(","));
      }
      for (const s of tiles) {
        for (const w of (s.widgets || []).filter((w) => w.type === "uptimekuma")) {
          const q = new URLSearchParams({ group: s.group, service: s.name, index: w.index, endpoint: "status_page" });
          const [kcode, kbody] = await api("/api/services/proxy?" + q);
          let n = "ERR" + kcode;
          try { n = JSON.parse(kbody).publicGroupList.reduce((a, g) => a + g.monitorList.length, 0); } catch (e) {}
          console.log("KUMA " + n + " " + s.name);
        }
        for (const w of (s.widgets || []).filter((w) => w.type === "customapi")) {
          const q = new URLSearchParams({ group: s.group, service: s.name, index: w.index });
          const [ccode, cbody] = await api("/api/services/proxy?" + q);
          let age = "ERR" + ccode;
          try {
            const t = Date.parse(JSON.parse(cbody).generated);
            if (!isNaN(t)) age = Math.round((Date.now() - t) / 1000);
          } catch (e) {}
          console.log("SUMMARY " + age + " " + s.group + " " + s.name);
        }
      }
      if (scode !== 200) console.log("SERVICES " + scode);
    })();' "${hp_sock:-/run/dashboard}" </dev/null 2>&1)"
  if ! grep -q '^SOCKET ' <<<"${hp_inside}"; then
    skip "what Homepage reads from Podman's API and Uptime Kuma: node did not run in gw-homepage: $(tail -n 1 <<<"${hp_inside}")"
  else
    wrong=""
    while read -r _ want got method path; do
      [[ "${got}" == "${want}" ]] || wrong+="${method} ${path} ${got}, "
    done < <(grep '^SOCKET ' <<<"${hp_inside}")
    if [[ -z "${wrong}" ]]; then
      pass "dashboard-socket-proxy serves Homepage the container list and one-shot stats, and refuses inspect, logs, streamed stats, archive, create, images and info"
    elif grep -q '^SOCKET 403 200 GET /containers/{id}/json' <<<"${hp_inside}"; then
      bad "dashboard-socket-proxy hands Homepage container inspect, and with it every container's environment: ${wrong%, }"
      printf '      it runs another configuration than config/static/socket-proxy/dashboard.cfg: sudo ../tools/stack.sh . restart dashboard-socket-proxy\n'
    else
      bad "dashboard-socket-proxy answers Homepage otherwise than its policy: ${wrong%, }"
    fi
    while read -r _ count missing; do
      if [[ "${count}" == ERR* ]]; then
        bad "Homepage cannot read the containers' states (${count#ERR}): ../tools/stack.sh . logs homepage"
      elif [[ -n "${missing}" ]]; then
        bad "the admin dashboard shows no state for ${missing//,/, }: Podman has no such container"
      else
        pass "the admin dashboard has a state for each of its container tiles, ${count} in all"
      fi
    done < <(grep '^STATES ' <<<"${hp_inside}")
    while read -r _ count name; do
      if [[ "${count}" =~ ^[1-9][0-9]*$ ]]; then
        pass "the ${name} tile reads Uptime Kuma's status page, ${count} monitors"
      else
        bad "the ${name} tile cannot read Uptime Kuma's status page (${count#ERR}): make monitors, or ../tools/stack.sh . logs homepage"
      fi
    done < <(grep '^KUMA ' <<<"${hp_inside}")
    grep -q '^STATES ' <<<"${hp_inside}" || bad "the admin dashboard shows no container: config/templates/homepage has no tile with a container"
    grep -q '^KUMA ' <<<"${hp_inside}" || bad "no tile on the admin dashboard reads Uptime Kuma's status page"
    # gateway-crowdsec-summary.timer and gateway-hardware-summary.timer replace
    # their summaries every two minutes, so ten minutes is five runs missed.
    # gateway-updates-summary.timer replaces the summary of the pins every six
    # hours, so thirteen hours is two. A tile that cannot read its summary at
    # all sits on a Homepage started before host-prep.sh seeded the file.
    for summary_group in Security Hardware Updates; do
      case "${summary_group}" in
        Security) summary_of="the summary of CrowdSec" summary_by=crowdsec-summary summary_max=600 ;;
        Hardware) summary_of="the summary of the Pi's temperature and throttling" summary_by=hardware-summary summary_max=600 ;;
        *) summary_of="the summary of the pins" summary_by=updates-summary summary_max=46800 ;;
      esac
      summary_tiles=0 summary_old=0 summary_err=""
      while read -r _ age group name; do
        [[ "${group}" == "${summary_group}" ]] || continue
        summary_tiles=$((summary_tiles + 1))
        if [[ "${age}" =~ ^-?[0-9]+$ ]]; then
          (( age > summary_old )) && summary_old="${age}"
        else
          summary_err+="${name} (${age#ERR}), "
        fi
      done < <(grep '^SUMMARY ' <<<"${hp_inside}")
      summary_age="$((summary_old / 60)) min"
      (( summary_old < 7200 )) || summary_age="$((summary_old / 3600)) h"
      if (( summary_tiles == 0 )); then
        :
      elif [[ -n "${summary_err}" ]]; then
        bad "the ${summary_group} group cannot read ${summary_of}: ${summary_err%, }: Homepage serves only the files it found at its start, so after scripts/${summary_by}.sh --seed, sudo ../tools/stack.sh . restart homepage"
      elif (( summary_old > summary_max )); then
        bad "the ${summary_group} group shows ${summary_of} ${summary_age} old: gateway-${summary_by}.timer has stopped replacing it. systemctl status gateway-${summary_by}.service, or make schedule"
      else
        pass "the ${summary_group} group's ${summary_tiles} tiles read ${summary_of}, ${summary_age} old"
      fi
    done
  fi
fi

# Renovate's tiles, while .env names its VM: what the summary last read there
# over SSH, from the file Homepage serves (docs/04-services.md, "Renovate on
# the dashboard").
if [[ -n "${VM_RENOVATE_HOST:-}" ]]; then
  renovate_state="$(pm exec gw-homepage cat /app/public/updates/updates.json 2>/dev/null |
                    python3 -I -c 'import json, sys; print(json.load(sys.stdin).get("renovate_state", ""))' 2>/dev/null)" ||
    renovate_state=ERR
  case "${renovate_state}" in
    Succeeded|Running|Never)
      pass "the dashboard reads the Renovate VM, whose last run ${renovate_state,,}" ;;
    Failed)
      bad "the dashboard reads the Renovate VM, whose last run failed: journalctl -u renovate-run.service there says why" ;;
    ""|"–")
      note "the dashboard has not read the Renovate VM yet: sudo systemctl start gateway-updates-summary.service" ;;
    ERR)
      bad "the summary of the pins could not be read from Homepage, so whether the dashboard reads the Renovate VM is unverified" ;;
    *)
      bad "the dashboard cannot read the Renovate VM: ${renovate_state,,}, at the summary's last run (docs/04-services.md, \"Renovate on the dashboard\")" ;;
  esac
fi

# ---------------------------------------------------------------------------
# CrowdSec, and the host bouncer that enforces its decisions in the kernel.
# The bouncer's table is `ip crowdsec`, not `inet`, and with set-only false it
# holds one set per decision origin: the detail that made this repository's
# own procedure return "No such file or directory" against a working bouncer.
# ---------------------------------------------------------------------------
if pm exec gw-crowdsec cscli lapi status >/dev/null 2>&1; then
  pass "CrowdSec LAPI is answering"
else
  bad "cscli lapi status failed: the Traefik plugin and the host bouncer depend on it"
fi

# CrowdSec's own state, which crowdsec-setup.sh declares and its daily run
# keeps: registered with the Central API, sending a console neither alert
# context, whose requests carry their query strings and the tokens in them,
# nor bans by hand, the one below among them, and an allowlist holding the
# engine whitelist's ranges and CROWDSEC_ALLOWLIST's. An enrolment turns both
# options on unless told not to (cliconsole/console.go at v1.8.3). Its --check
# says what differs, so the comparison is written once.
cscheck="$("${ROOT}/scripts/crowdsec-setup.sh" --check 2>&1)"
case $? in
  0) pass "CrowdSec holds what crowdsec-setup.sh declares: registered with the Central API, sending a console no alert context or bans by hand, and its allowlist as .env says" ;;
  2) bad "${cscheck}" ;;
  *) bad "CrowdSec differs from what crowdsec-setup.sh declares:"
     printf '%s\n' "${cscheck}" | sed 's/^/      /'
     printf '      make crowdsec brings it back, as gateway-crowdsec-hub.timer does each morning\n' ;;
esac

# Detection itself, which nothing above shows: cscli lapi status passes with
# every Traefik line unparsed, and a missing AppSec listener reads to the plugin
# as unreachable, which crowdsecAppsecUnreachableBlock "false" lets through. A
# load error in either ends the agent instead, which the restart check catches.
# Traefik's log is read from its end at each start, so a CrowdSec that started
# minutes ago may not have seen a line yet. Uptime Kuma's certificate monitor
# writes one every two minutes.
if ! need python3; then
  skip "whether CrowdSec parses Traefik's log and AppSec answers: python3 is not installed"
else
  cs_up=0
  cs_start_s="$(pm inspect -f '{{.State.StartedAt.Unix}}' gw-crowdsec 2>/dev/null)"
  [[ "${cs_start_s}" =~ ^[0-9]+$ ]] && cs_up=$(( $(date +%s) - cs_start_s ))
  acq="$(pm exec gw-crowdsec cscli metrics show acquisition -o json 2>/dev/null)"
  verdict="$(python3 -c '
import json, sys
try:
    m = (json.load(sys.stdin) or {}).get("acquisition") or {}
except ValueError:
    raise SystemExit(print("UNREADABLE"))
s = m.get("file:/var/log/traefik/access.log")
if s is None:
    raise SystemExit(print("NONE"))
r, p, u = (int(s.get(k) or 0) for k in ("reads", "parsed", "unparsed"))
# A stray line costs nothing. A label or parser that stopped matching costs all.
print("IDLE" if r == 0 else "OK %d" % r if p and not u else
      "SOME %d %d %d" % (r, p, u) if p and u * 100 <= r else "BAD %d %d %d" % (r, p, u))
' <<<"${acq}" 2>/dev/null)"
  case "${verdict}" in
    NONE|IDLE)
      if (( cs_up > 0 && cs_up < 300 )); then
        skip "whether CrowdSec parses Traefik's log: it started ${cs_up} s ago and has read no line yet"
      else
        bad "CrowdSec has read no line of Traefik's access log since it started: its acquisition is gone, or Traefik writes elsewhere"
      fi ;;
    OK*) pass "CrowdSec parsed every one of the ${verdict#OK } Traefik log lines it read" ;;
    SOME*)
      read -r _ reads parsed unparsed <<<"${verdict}"
      note "CrowdSec parsed ${parsed} of the ${reads} Traefik log lines it read since it started, and could not parse ${unparsed}" ;;
    BAD*)
      read -r _ reads parsed unparsed <<<"${verdict}"
      bad "CrowdSec read ${reads} lines of Traefik's access log and parsed ${parsed} (${unparsed} not): its type label or the hub's parser no longer matches" ;;
    *) bad "could not read CrowdSec's acquisition metrics: whether it parses Traefik's log is unknown" ;;
  esac

  # Parsed is not attributed: a field Traefik renamed is counted as parsed and
  # leaves no source_ip for any scenario. The line goes to cscli by file, never
  # as an argument, since an access-log line can carry a token in its query.
  explained="$(pm exec gw-crowdsec sh -c 'l=/tmp/smoke-explain.log
    tail -n 1 /var/log/traefik/access.log > "$l" && cat "$l" && echo "--explain--" &&
      cscli explain --file "$l" --type traefik -v 2>&1; rm -f "$l"' 2>/dev/null)"
  attributed="$(python3 -c '
import json, re, sys
line, _, out = sys.stdin.read().partition("--explain--")
if not line.strip():
    raise SystemExit(print("EMPTY"))
try:
    host = json.loads(line).get("ClientHost") or ""
except ValueError:
    raise SystemExit(print("NOTJSON"))
got = re.findall(r"evt\.Meta\.source_ip : (\S+)", out)
print("NOHOST" if not host else "OK " + host if host in got else "BAD %s %s" % (host, got[0] if got else "nothing"))
' <<<"${explained}" 2>/dev/null)"
  case "${attributed}" in
    OK*) pass "CrowdSec attributes the last Traefik log line to its client, ${attributed#OK }" ;;
    EMPTY) skip "whether CrowdSec attributes a Traefik line to its client: the access log is empty" ;;
    NOHOST) bad "the last Traefik log line carries no ClientHost: its format changed, and CrowdSec can name no source" ;;
    BAD*)
      read -r _ host got <<<"${attributed}"
      bad "CrowdSec parses the last Traefik log line to source_ip ${got}, not its ClientHost ${host}: no HTTP scenario can name a source" ;;
    *) bad "could not have CrowdSec explain the last Traefik log line (${attributed:-no answer})" ;;
  esac

  # The README switches AppSec off with crowdsecAppsecEnabled "false", the
  # plugin's default when unset (configuration.go:159 at v1.8.5). The plugin
  # then asks nothing on 7422, and silence there is no fault. Traefik matches
  # the key in any case and reads the value with strconv.ParseBool, so the key
  # spelt any way with a value ParseBool takes for true means it asks.
  cs_tmpl=config/templates/traefik/dynamic/crowdsec.yaml.tmpl
  appsec_opt="$(sed -nE "s/^[[:space:]]*[\"']?crowdsecAppsecEnabled[\"']?:[[:space:]]*//Ip" "${cs_tmpl}" 2>/dev/null)"
  if [[ -f "${cs_tmpl}" ]] && ! grep -Eq "^[\"']?(1|t|T|true|True|TRUE)[\"']?[[:space:]]*(#.*)?$" <<<"${appsec_opt}"; then
    if grep -Eq "^source:[[:space:]]*[\"']?appsec" config/static/crowdsec/acquis.yaml; then
      note "Traefik's plugin asks AppSec nothing, and acquis.yaml still runs it: the README's way to switch it off is half done"
    else
      note "AppSec is switched off: Traefik's plugin asks it nothing and acquis.yaml runs none, so no request is inspected"
    fi
  else
    # AppSec asked as the plugin asks, with the plugin's key. The key reaches nc
    # on stdin, from the shell's printf builtin, so it is in no process's argv.
    appsec="$(pm exec gw-crowdsec sh -c 'printf "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Crowdsec-Appsec-Api-Key: %s\r\nX-Crowdsec-Appsec-Ip: 127.0.0.1\r\nX-Crowdsec-Appsec-Host: smoke.invalid\r\nX-Crowdsec-Appsec-Verb: GET\r\nX-Crowdsec-Appsec-Uri: /\r\nX-Crowdsec-Appsec-User-Agent: gateway-smoke\r\nConnection: close\r\n\r\n" "${BOUNCER_KEY_traefik}" |
      nc -w 5 127.0.0.1 7422 | head -n 1' 2>/dev/null | tr -d '\r')"
    rules="$(pm exec gw-crowdsec cscli appsec-rules list -o raw 2>/dev/null | awk -F, 'NR > 1 && $2 == "enabled" && $1 ~ /vpatch-/' | wc -l)"
    if [[ "${appsec}" == "HTTP/1.1 200"* && "${rules}" -gt 0 ]]; then
      pass "AppSec answers Traefik's key on 7422, with ${rules} virtual patches enabled"
    elif [[ "${appsec}" == "HTTP/1.1 401"* ]]; then
      bad "AppSec refuses Traefik's key (401), so the plugin answers 403 to every request it should inspect"
      printf '      sudo ./scripts/bouncer-setup.sh registers both keys in .env again\n'
    elif [[ -z "${appsec}" ]]; then
      bad "nothing answered on CrowdSec's 7422: Traefik's plugin passes uninspected what it cannot reach"
    else
      bad "AppSec answered '${appsec}' on 7422 with ${rules:-0} virtual patches enabled: whether it inspects anything is unknown"
    fi
  fi
fi

# The host bouncer runs as root and enforces whatever answers at its api_url,
# so that port must be one only root can bind while CrowdSec is down, and
# conmon, which holds each port a rootful container publishes, what holds it
# now (AGENTS.md §5).
lapi_port="$(sed -n 's|^api_url: http://127\.0\.0\.1:\([0-9]\{1,5\}\)/$|\1|p' config/templates/bouncer/firewall-bouncer.yaml.tmpl)"
unpriv="$(cat /proc/sys/net/ipv4/ip_unprivileged_port_start 2>/dev/null)"
if [[ -z "${lapi_port}" || ! "${unpriv}" =~ ^[0-9]+$ ]]; then
  skip "who may take the LAPI's loopback port: the bouncer's api_url or ip_unprivileged_port_start is unreadable"
elif (( unpriv <= lapi_port )); then
  bad "ip_unprivileged_port_start is ${unpriv}: any local account may take 127.0.0.1:${lapi_port} while CrowdSec is down and answer the host bouncer as the LAPI"
elif ! need ss; then
  skip "who holds 127.0.0.1:${lapi_port}. Ss is not installed"
else
  if ! held="$(ss -Hltnp "sport = :${lapi_port}" 2>/dev/null)"; then
    skip "who holds 127.0.0.1:${lapi_port}: ss could not say"
  else
    owners="$(grep -oE '\("[^"]+",pid=' <<<"${held}" | cut -d'"' -f2 | sort -u)"
    if [[ -z "${held}" ]]; then
      bad "nothing listens on 127.0.0.1:${lapi_port}, so the host bouncer has no LAPI to pull from"
    elif [[ -n "${owners}" ]] && ! grep -qvx 'conmon' <<<"${owners}"; then
      pass "127.0.0.1:${lapi_port} is held by Podman's conmon, below ip_unprivileged_port_start ${unpriv}"
    else
      owners="${owners//$'\n'/, }"
      bad "127.0.0.1:${lapi_port} is held by ${owners:-a process ss cannot name}, not by Podman's conmon. The host bouncer is pulling from something other than the LAPI"
    fi
  fi
fi

# A published port keeps its client's address (AGENTS.md §3, invariant 6):
# root's Podman translates it in nftables, and conmon only holds it open. A
# rootlessport, the relay rootless Podman puts in front of each port, would
# hand Traefik, AdGuard and CrowdSec its own address for every client.
if ! need pgrep; then
  skip "whether a relay holds a published port: pgrep is not installed"
elif pgrep -x rootlessport >/dev/null; then
  bad "rootlessport is running: a published port is relayed, and Traefik, AdGuard and CrowdSec see the relay for every client"
else
  pass "no relay holds a published port, so Traefik, AdGuard and CrowdSec see each client's own address"
fi

# Registered is not pulling. A bouncer whose key the LAPI does not hold: a
# database kept from an earlier install, or a key changed in .env since: fails
# quietly for Traefik: its plugin carries on, and AppSec's 401 becomes a 403 for
# every public request from outside the trusted ranges, which nobody at home
# sees. A pull in the last two minutes proves a bouncer is loaded and its key
# works. The plugin polls every 15 s and the host bouncer every 10 s. The LAPI
# files pulls from a new address under name@address, so the newest counts.
# The plugin starts its decision stream once per process, with the key it read
# then (bouncer.go at v1.8.5). A route rebuild hands AppSec a new key, never the
# stream. So when the LAPI accepts the key in .env and Traefik still is not
# pulling, it is pulling with an older one, and only recreating it helps.
stale_stream_hint() {
  [[ "$1" == traefik ]] || return 0
  printf '      if bouncer-setup.sh then finds the key accepted, Traefik is pulling with an older\n'
  printf '      one, read when it started: make reload, or sudo ../tools/stack.sh . restart traefik\n'
}
if ! need python3; then
  skip "whether Traefik's plugin and the host bouncer pull decisions: python3 is not installed"
elif ! pulls="$(pm exec gw-crowdsec cscli bouncers list -o json 2>/dev/null)"; then
  bad "could not list CrowdSec's bouncers: whether Traefik's plugin and the host bouncer pull decisions is unknown"
else
  while IFS='|' read -r name age; do
    what="Traefik's CrowdSec plugin"
    [[ "${name}" == firewall ]] && what="the host bouncer"
    case "${age}" in
      never)
        bad "${what} (bouncer '${name}') has never pulled decisions: it has only just started, its key is refused, or it is not running"
        printf '      sudo ./scripts/bouncer-setup.sh registers both keys in .env again\n'
        stale_stream_hint "${name}" ;;
      *[!0-9]*|'')
        bad "could not read CrowdSec's bouncer list: ${age}" ;;
      *)
        if (( age <= 120 )); then
          pass "${what} pulled decisions ${age} s ago (bouncer '${name}')"
        else
          bad "${what} last pulled decisions $((age / 60)) min ago (bouncer '${name}'): its key is refused, or it stopped"
          printf '      sudo ./scripts/bouncer-setup.sh registers both keys in .env again\n'
          stale_stream_hint "${name}"
        fi ;;
    esac
  done < <(python3 -c '
import json, re, sys
from datetime import datetime, timezone
try:
    bouncers = json.load(sys.stdin) or []
except ValueError as exc:
    sys.exit(print("traefik|%s" % exc))
now = datetime.now(timezone.utc)
for name in ("traefik", "firewall"):
    newest = None
    for b in bouncers:
        if b.get("name") != name and not str(b.get("name")).startswith(name + "@"):
            continue
        m = re.match(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?(Z|[+-]\d\d:\d\d)$", b.get("last_pull") or "")
        if m:
            t = datetime.strptime(m.group(1) + m.group(2).replace("Z", "+00:00"), "%Y-%m-%dT%H:%M:%S%z")
            newest = t if newest is None or t > newest else newest
    print("%s|%s" % (name, "never" if newest is None else max(0, int((now - newest).total_seconds()))))
' <<<"${pulls}")
fi

bouncer_table=0
if ! need systemctl; then
  skip "host bouncer: systemctl is not available"
elif ! systemctl is-active --quiet crowdsec-firewall-bouncer 2>/dev/null; then
  bad "crowdsec-firewall-bouncer is not active: bans apply to HTTP but not DNS, SSH or Squid"
elif ! need nft; then
  skip "the bouncer's nftables table: nft is not installed"
else
  if nft list table ip crowdsec >/dev/null 2>&1; then
    pass "the host bouncer is running and owns table ip crowdsec"
    bouncer_table=1
  else
    bad "the bouncer is active but table ip crowdsec does not exist: it registered"
    printf '      and is enforcing nothing, which is indistinguishable from working\n'
  fi
fi

# ---------------------------------------------------------------------------
# A ban, end to end. Everything above holds while the bouncer drops nothing: a
# set it fills that no rule reads, a rule that only counts, a chain on a hook
# the packets never take. So a two-minute decision is added for an address in
# RFC 5737's TEST-NET-3, which no client can hold, and it must reach a set in
# table ip crowdsec within three of the bouncer's pulls, with a rule in each of
# its input and forward chains dropping every packet from that set with only
# counters and other drops ahead of it. The bouncer makes a set and its rules
# for each decision origin when the first decision of that origin arrives
# (cs-firewall-bouncer v0.0.36 pkg/nftables/nftables.go L142-171), so the first
# run may leave an empty crowdsec-blacklists-cscli behind. Then a datagram
# forged from the address is sent to 127.0.0.1, which loopback delivers without
# a route lookup or source check, through the input hook. It must not arrive,
# and the rule's counter must rise, while the same datagram from the next
# address, which no decision names, does arrive. Without that, something else
# here drops forged loopback traffic and the first proves nothing. The forward
# chain is read, not exercised. An EXIT trap deletes the decision when the run
# ends or is interrupted. Its two minutes are the backstop when the run is
# killed outright.
# ---------------------------------------------------------------------------
ban_ip=203.0.113.250
ban_peer=203.0.113.251
pull="$(sed -n 's/^update_frequency: \([0-9]\{1,3\}\)s$/\1/p' config/templates/bouncer/firewall-bouncer.yaml.tmpl)"
inside=""
need python3 && inside="$(python3 -c '
import ipaddress, sys
found = []
for name, value in zip(sys.argv[3::2], sys.argv[4::2]):
    try:
        net = ipaddress.ip_network(value, strict=False)
    except ValueError:
        continue
    if any(ipaddress.ip_address(a) in net for a in sys.argv[1:3]):
        found.append("%s %s" % (name, value))
print(", ".join(found))
' "${ban_ip}" "${ban_peer}" LAN_SUBNET "${LAN_SUBNET:-}" WG_SUBNET "${WG_SUBNET:-}" \
  DOCKER_SUBNET "${DOCKER_SUBNET:-}" DMZ_SUBNET "${DMZ_SUBNET:-}")"
# The set of table ip crowdsec holding address $1, the hooks whose chains reach
# a rule dropping every packet from that set, and the input rule's packet count.
# The bouncer writes only counters and, per origin, a lookup, counter and drop
# (v0.0.36 pkg/nftables/nftables_context.go L170-215, L275-346), so a chain is
# read only as far as its first rule of any other kind: an accept, return, jump,
# goto or verdict map ahead of the drop may let a packet past it.
ban_state() {
  nft -j list table ip crowdsec 2>/dev/null | python3 -c '
import json, sys
ip = sys.argv[1]
try:
    objs = [next(iter(o.items())) for o in json.load(sys.stdin)["nftables"]]
except (ValueError, KeyError, TypeError, AttributeError, StopIteration):
    sys.exit(print("unreadable"))
hook = {o["name"]: o.get("hook") for k, o in objs if k == "chain"}
counter = {o["name"]: o.get("packets", 0) for k, o in objs if k == "counter"}
saddr = {"payload": {"protocol": "ip", "field": "saddr"}}
best = None
for k, s in objs:
    if k != "set" or not any((e.get("elem") or {}).get("val") == ip if isinstance(e, dict) else e == ip
                             for e in s.get("elem") or []):
        continue
    hooks, packets, ended = set(), -1, set()
    for r in (o for k2, o in objs if k2 == "rule"):
        if r.get("chain") in ended:
            continue
        ex = r.get("expr") or []
        kinds = [next(iter(e)) for e in ex]
        if set(kinds) - {"match", "counter", "log", "drop"}:
            ended.add(r.get("chain"))
            continue
        if not ex or kinds.count("match") != 1 or kinds[-1] != "drop":
            continue
        m = ex[kinds.index("match")]["match"]
        if m.get("left") != saddr or m.get("right") != "@" + s["name"] or m.get("op") not in ("==", "in"):
            continue
        ended.add(r.get("chain"))
        hooks.add(hook.get(r.get("chain")))
        if hook.get(r.get("chain")) == "input":
            c = next((e["counter"] for e in ex if "counter" in e), None)
            packets = counter.get(c, 0) if isinstance(c, str) else (c or {}).get("packets", -1)
    row = (len(hooks & {"input", "forward"}), s["name"], ",".join(sorted(h for h in hooks if h)) or "-", packets)
    best = max(best or row, row)
if best:
    print("%s %s %s" % best[1:])
' "$1"
}
if [[ ${bouncer_table} -ne 1 ]]; then
  skip "a ban end to end: table ip crowdsec could not be read above"
elif ! need python3; then
  skip "a ban end to end: python3 is not installed"
elif [[ -z "${pull}" ]]; then
  skip "a ban end to end: update_frequency in config/templates/bouncer/firewall-bouncer.yaml.tmpl is not whole seconds"
elif [[ -n "${inside}" ]]; then
  skip "a ban end to end: ${ban_ip} and ${ban_peer} must be no client's, and ${inside} covers them"
elif state="$(ban_state "${ban_ip}")"; [[ "${state}" == unreadable ]]; then
  skip "a ban end to end: nft -j list table ip crowdsec gave no JSON to read"
elif [[ -n "${state}" ]]; then
  skip "a ban end to end: ${ban_ip} is still in ${state%% *} from a run in the last two minutes. Run again after"
else
  unban() { pm exec gw-crowdsec cscli decisions delete --ip "${ban_ip}" >/dev/null 2>&1; }
  # An EXIT trap set above, as the AdGuard check sets one, runs after unban and
  # is set again once the decision is gone.
  ban_trap="$(trap -p EXIT)"; ban_trap="${ban_trap#trap -- }"; ban_trap="${ban_trap% EXIT}"
  eval "ban_trap=${ban_trap:-''}"
  trap 'unban; eval "${ban_trap}"' EXIT
  if ! added="$(pm exec gw-crowdsec cscli decisions add --ip "${ban_ip}" --duration 2m \
                  --reason "make smoke: a ban end to end" 2>&1)"; then
    bad "CrowdSec would not add a two-minute decision for ${ban_ip}: $(tail -n 1 <<<"${added}")"
  else
    waited=0
    while state="$(ban_state "${ban_ip}")"; [[ -z "${state}" ]] && (( waited < 3 * pull )); do
      sleep 2; waited=$((waited + 2))
    done
    read -r ban_set ban_hooks ban_before <<<"${state}"
    if [[ "${state}" == unreadable ]]; then
      skip "a ban end to end: nft -j list table ip crowdsec stopped giving JSON to read"
    elif [[ -z "${state}" ]]; then
      bad "a decision for ${ban_ip} reached none of the host bouncer's sets in ${waited} s, three of its pulls: it takes no decisions from the LAPI"
    elif [[ ",${ban_hooks}," != *,input,* || ",${ban_hooks}," != *,forward,* ]]; then
      bad "${ban_ip} reached ${ban_set}, but table ip crowdsec drops every packet from that set, with only counters and other drops ahead, only on: ${ban_hooks}. The ban is held, not enforced"
    else
      forged="$(python3 -c '
import socket, struct, sys
rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
rx.bind(("127.0.0.1", 0))
rx.settimeout(1)
port = rx.getsockname()[1]
tx = socket.socket(socket.AF_INET, socket.SOCK_RAW, socket.IPPROTO_RAW)
for src in sys.argv[1:3]:
    udp = struct.pack("!HHHH", port, port, 8 + len(src), 0) + src.encode()
    tx.sendto(struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(udp), 0, 0, 64, socket.IPPROTO_UDP, 0,
                          socket.inet_aton(src), socket.inet_aton("127.0.0.1")) + udp, ("127.0.0.1", 0))
got = set()
try:
    while len(got) < 2:
        data, peer = rx.recvfrom(64)
        if data == peer[0].encode():
            got.add(peer[0])
except socket.timeout:
    pass
print(" ".join(str(int(a in got)) for a in sys.argv[1:3]))
' "${ban_ip}" "${ban_peer}" 2>&1)"
      read -r _ _ ban_after <<<"$(ban_state "${ban_ip}")"
      # The verdict is the last line: sudo or python3 may warn on stderr first.
      case "$(tail -n 1 <<<"${forged}")" in
        "0 1")
          if [[ "${ban_after}" =~ ^[0-9]+$ && "${ban_before}" =~ ^[0-9]+$ ]] && (( ban_after > ban_before )); then
            pass "a ban drops packets: ${ban_ip} reached ${ban_set} after ${waited} s, whose rules drop it on input and forward with only counters and other drops ahead, and a datagram forged from it died on the input rule while one from ${ban_peer} arrived"
          else
            bad "a datagram forged from ${ban_ip} was dropped, but not by the bouncer's rule on ${ban_set}, whose counter went from ${ban_before} to ${ban_after:-nothing}"
          fi ;;
        "1 "*)
          bad "a datagram forged from ${ban_ip} reached 127.0.0.1 although ${ban_ip} is in ${ban_set}: the bouncer's input chain does not drop it" ;;
        "0 0")
          skip "whether a ban drops a packet: a datagram forged from ${ban_peer}, which no decision names, did not arrive either, so something else here drops forged loopback traffic" ;;
        *)
          skip "whether a ban drops a packet: no datagram could be forged: $(tail -n 1 <<<"${forged}")" ;;
      esac
    fi
  fi
  unban
  if [[ -n "${ban_trap}" ]]; then trap -- "${ban_trap}" EXIT; else trap - EXIT; fi
fi

# validate.sh holds the bouncer's configuration to the keys one release reads,
# and ../tools/host-packages.txt pins that release, moved only once its source
# is read: the packages check at the end fails any other installed, or one
# not held there.

# The bouncer merges a .yaml.local over its configuration (cfg.MergedConfig at
# v0.0.36), and every check here reads the rendered template, not what the
# bouncer runs: api_url there would undo the port only root can bind, silently.
bouncer_conf=/etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml
if [[ -e "${bouncer_conf}.local" ]]; then
  bad "${bouncer_conf}.local exists and overrides the rendered bouncer configuration:"
  printf '      fold what it sets into config/templates/bouncer/, then remove it\n'
elif [[ -e "${bouncer_conf}" ]]; then
  pass "no .yaml.local overrides the host bouncer's rendered configuration"
fi

# Everything above reads files, containers and the bouncer's table. This is
# what says the gateway's own ruleset is in force, by each rule as it is loaded
# and not the chains' policies alone, since one accept put ahead of the others
# lets everything in. It also says that the next boot brings it back, and that
# an upgrade of nftables, whose package restarts the unit, removes the gateway's
# tables alone, where Debian's own stop takes netavark's and every ban above.
if firewall="$("${ROOT}/scripts/dmz-setup.sh" --check 2>&1)"; then
  pass "${firewall}"
else
  bad "the firewall is not as .env gives it. make dmz applies it, and asks for keep:"
  sed 's/^/      /' <<<"${firewall}"
fi
# dmz-setup.sh loads the ruleset and enables nftables.service without starting
# it, so the unit reads inactive until the first boot after an install, and
# failed is the one state of it that says anything.
if need systemctl && [[ "$(systemctl is-active nftables.service 2>/dev/null)" == failed ]]; then
  bad "nftables.service failed, so the gateway's ruleset did not load at boot: journalctl -u nftables.service says why"
fi

# Anything that sets iptables' FORWARD policy to DROP, as Docker's engine
# does when it turns forwarding on, puts a chain after gateway.nft's forward
# chain, and that DROP takes what gateway.nft accepts: the DMZ's traffic to
# the internet, and the LAN's to the DMZ. iptables-nft keeps it in table ip
# filter, which nft reads with no iptables installed.
if ! need nft; then
  skip "iptables' FORWARD policy: nft is not installed"
elif ! fwd_chain="$(nft list chain ip filter FORWARD 2>/dev/null)"; then
  pass "no iptables FORWARD chain is loaded, so what gateway.nft's forward chain accepts is forwarded"
elif grep -q 'hook forward .*policy drop;' <<<"${fwd_chain}"; then
  bad "iptables' FORWARD policy is DROP: DMZ hosts reach no internet, and the LAN no DMZ host. Remove what set it, then sudo iptables -P FORWARD ACCEPT"
else
  pass "iptables' FORWARD policy is not DROP, so what gateway.nft's forward chain accepts is forwarded"
fi

# The WireGuard geoblock, while GEO_ALLOW names countries. Every load of the
# ruleset declares geo_allow as every address, and only geo-allow.sh puts the
# list back, so the set as loaded is compared with the list it last built: one
# that admits every country, or anything but that list, is a geoblock in name
# only, and passes every check that reads the files. A list whose month began
# more than 45 days ago is the age at which geo-allow.sh itself fails.
if [[ -n "${GEO_ALLOW:-}" ]]; then
  if ! need nft || ! need python3; then
    skip "the WireGuard geoblock: nft or python3 is not installed"
  elif ! geo_set="$(nft -j list set inet gateway geo_allow 2>/dev/null)"; then
    bad "GEO_ALLOW is set and geo_allow is not loaded, so every country reaches WireGuard's port: make dmz"
  else
    geo="$(python3 -c '
import ipaddress, json, os, re, sys
from datetime import datetime, timezone

wanted = " ".join(sorted({c.upper() for c in re.split(r"[\s,]+", sys.argv[1]) if c}))
collapse = lambda nets: list(ipaddress.collapse_addresses(nets))
try:
    elems = next(o["set"] for o in json.load(sys.stdin)["nftables"] if "set" in o).get("elem") or []
except (ValueError, KeyError, TypeError, AttributeError, StopIteration):
    sys.exit(print("FAIL geo_allow could not be read as nft -j lists it"))
live = []
for e in elems:
    if isinstance(e, dict) and "elem" in e:
        e = e["elem"].get("val")
    if isinstance(e, str):
        live.append(ipaddress.ip_network(e))
    elif isinstance(e, dict) and "prefix" in e:
        live.append(ipaddress.ip_network("%s/%s" % (e["prefix"]["addr"], e["prefix"]["len"])))
    elif isinstance(e, dict) and "range" in e:
        live.extend(ipaddress.summarize_address_range(*map(ipaddress.ip_address, e["range"])))
    else:
        sys.exit(print("FAIL geo_allow holds %r, which this check does not read" % (e,)))
live = collapse(live)
if live == [ipaddress.ip_network("0.0.0.0/0")]:
    sys.exit(print("FAIL geo_allow admits every country: nothing has put the list back since the ruleset last "
                   "loaded (sudo ./scripts/geo-allow.sh)"))
state, built = {}, []
try:
    for line in open(os.path.join(sys.argv[2], "state")):
        k, _, v = line.rstrip("\n").partition("=")
        state[k] = v
    for line in open(os.path.join(sys.argv[2], "geo_allow.nft")):
        m = re.fullmatch(r"add element inet gateway geo_allow \{ (.*) \}\n?", line)
        if m:
            built.extend(ipaddress.ip_network(n) for n in m.group(1).split(", "))
except (OSError, ValueError) as e:
    sys.exit(print("FAIL geo_allow holds %d prefixes, and the list geo-allow.sh last built cannot be read: %s"
                   % (len(live), e)))
if state.get("countries") != wanted:
    sys.exit(print("FAIL the list loaded was built for %s, and GEO_ALLOW names %s: sudo ./scripts/geo-allow.sh"
                   % (state.get("countries") or "no country", wanted)))
if collapse(built) != live:
    sys.exit(print("FAIL geo_allow holds %d prefixes, not the %d of the list geo-allow.sh last built for %s"
                   % (len(live), len(collapse(built)), wanted)))
try:
    month = datetime.strptime(state.get("month", ""), "%Y-%m").date()
except ValueError:
    sys.exit(print("FAIL the list loaded names no month of the DB-IP list it was built from: sudo ./scripts/geo-allow.sh"))
age = (datetime.now(timezone.utc).date() - month).days
if age > 45:
    sys.exit(print("FAIL the list loaded is the DB-IP list for %s, %d days old, so the weekly fetch is failing: "
                   "journalctl -u gateway-geo" % (month.strftime("%Y-%m"), age)))
print("OK geo_allow holds the %d prefixes geo-allow.sh built for %s from the DB-IP list for %s, %d days old"
      % (len(live), wanted, month.strftime("%Y-%m"), age))
' "${GEO_ALLOW}" /var/lib/gateway-geo <<<"${geo_set}" 2>&1)"
    geo_drops="$(nft -j list chain inet gateway geo_input 2>/dev/null | python3 -c '
import json, sys
try:
    rules = [o["rule"] for o in json.load(sys.stdin)["nftables"] if "rule" in o]
    print(sum(e["counter"].get("packets", 0) for r in rules for e in r.get("expr", [])
              if isinstance(e, dict) and isinstance(e.get("counter"), dict)))
except (ValueError, KeyError, TypeError, AttributeError):
    pass
')"
    case "${geo}" in
      OK*) pass "${geo#OK }; ${geo_drops:-an unknown number of} handshakes from elsewhere dropped since the ruleset loaded" ;;
      FAIL*) bad "${geo#FAIL }" ;;
      *) bad "the WireGuard geoblock could not be compared with its list: ${geo}" ;;
    esac
  fi
  if need systemctl && ! { systemctl is-enabled --quiet gateway-geo-restore.service 2>/dev/null &&
                           systemctl is-active --quiet gateway-geo.timer 2>/dev/null; }; then
    bad "gateway-geo.timer or gateway-geo-restore.service is not installed: run 'make schedule'. Until then every ruleset load admits every country"
  fi
fi

# ---------------------------------------------------------------------------
# wg-easy. From 15 it keeps its configuration in its own database, seeded once
# from INIT_*, so .env reaches it only through wg-easy-config.sh, which make
# reload runs. The database is the truth, so it is read and compared, by that
# script's --check, so the comparison is written once. The admin account is
# root in the host network namespace, and every gw_edge container reaches its
# login, so its TOTP must be on (AGENTS.md §5). That is read there too, since
# the API's Basic authentication answers a TOTP account as it answers a wrong
# password. So is every peer's Server Allowed IPs, which must claim no other
# peer's address, and with WG_ADMIN_SUBNET set, who holds an administrator's.
# So are the sources wg0 itself takes from each peer, as WireGuard reports
# them, which must be those wg-easy gives it, since the firewall takes any
# address in WG_SUBNET from wg0. So are wg-easy's routing table, which must be
# off, and every route through wg0, none of which may lead outside the tunnel:
# one that does takes this Pi's own traffic, all of it for 0.0.0.0/0. A peer
# with no handshake in 90 days is named, as its key may be on a device lost or
# sold.
# ---------------------------------------------------------------------------
wgcheck="$("${ROOT}/scripts/wg-easy-config.sh" --check 2>&1)"
case $? in
  0) pass "wg-easy's database agrees with .env and its setup is closed. Every enabled admin account with a password has TOTP on. No peer can send as another in the database or on wg0, and no route through wg0 leads outside the tunnel"
     while IFS= read -r line; do note "${line#note  }"; done < <(grep '^note  ' <<<"${wgcheck}") ;;
  2) skip "wg-easy's database and its admins' TOTP: ${wgcheck}" ;;
  *) bad "wg-easy fails its check. Its database disagrees with .env or could not be read, an admin has no TOTP, a peer can send as another, wg0 takes a source wg-easy does not give or a route through wg0 leads outside the tunnel. Each line says which:"
     printf '%s\n' "${wgcheck}" | sed 's/^/      /' ;;
esac
# TOTP slows a holder of admin's password without stopping one, and Dozzle and
# Vector can read the copy in the container's environment, so
# make wg-easy-totp changes the password and leaves .env alone (AGENTS.md §5).
# The same script puts both to wg-easy's password login, which needs no root.
wgpass="$("${ROOT}/scripts/wg-easy-config.sh" --check-password 2>&1)"
case $? in
  0) pass "neither the password in wg-easy's environment, which Dozzle and Vector can read, nor WG_ADMIN_PASSWORD opens admin's account" ;;
  *) bad "a password Dozzle and Vector can read opens wg-easy's admin account, or whether one does could not be told:"
     printf '%s\n' "${wgpass}" | sed 's/^/      /' ;;
esac

# ---------------------------------------------------------------------------
# Authentik, live. The blueprints are only files until the worker has applied
# them. An edit in Authentik's UI stands until they next change, and a changed
# DOMAIN or client secret reaches Authentik only through make reload. So what
# it holds is read back and compared with what they declare: every
# forward-auth route and exactly its bindings, the outpost, Jellyfin's and
# Homarr's clients, the invitation flow, and the second factor. Every account
# that can sign in as a superuser must be in gateway-admins and have a device
# enrolled: Authentik makes akadmin again, with neither, whenever its bootstrap
# blueprint runs and no account has that name. So must everyone in a group no
# invitation may name, as whoever has their password would enrol the first. No
# role made in Authentik may be anyone's, and no token made there a superuser's
# or one that never ends.
# ---------------------------------------------------------------------------
akcheck="$("${ROOT}/scripts/authentik-blueprints.sh" --check 2>&1)"
akrc=$?
akaccounts="$(sed -n 's/^account: //p' <<<"${akcheck}")"
akcheck="$(grep -v '^account: ' <<<"${akcheck}")"
case ${akrc} in
  0|3) pass "Authentik holds what its blueprints declare: every route's access, Jellyfin's and Homarr's clients, invitations and a second factor for every login" ;;
  2) bad "${akcheck}" ;;
  *) bad "Authentik differs from its blueprints:"
     printf '%s\n' "${akcheck}" | sed 's/^/      /'
     printf '      ./scripts/authentik-blueprints.sh applies them again, but for a line that says what to do\n'
     printf '      instead. A binding named above as one no blueprint declares is removed in Authentik: an\n'
     printf '      apply never removes one.\n' ;;
esac
while IFS= read -r akaccount; do
  [[ -n "${akaccount}" ]] && bad "${akaccount}"
done <<<"${akaccounts}"
# akadmin is the superuser the bootstrap made, and its password is .env's
# AUTHENTIK_BOOTSTRAP_PASSWORD until make authentik-password replaces it. That
# copy is in every backup of .env and in the worker's environment, which Dozzle
# and Vector can read, so smoke fails while either opens akadmin, as it does
# for wg-easy's admin above. The check only compares: a wrong password counts
# no failed attempt.
akpass="$("${ROOT}/scripts/authentik-password.sh" --check 2>&1)"
case $? in
  0) pass "${akpass%.}" ;;
  *) bad "a password others can read opens akadmin, or whether one does could not be told:"
     printf '%s\n' "${akpass}" | sed 's/^/      /' ;;
esac

# ---------------------------------------------------------------------------
# The outpost, asked as Traefik asks it. The comparison above reads what
# Authentik holds. This asks whether it refuses. The authentik middleware sends
# each request on a forward-auth route to authentik-server:9000 on gw_edge, and
# the embedded outpost rebuilds it from X-Forwarded-Proto, -Host and -Uri
# (2026.11.1 src/outpost/proxy/application/handlers/forward.rs L25-30). From the
# Pi a request through Traefik meets lan-only or admin-only first, as the chain
# split above does, so the outpost is asked directly, for every forward-auth
# host the blueprints declare: with no session, then with the session cookie it
# issued but its signature altered, then with that cookie as issued, whose
# session never signed in. Each must be sent to sign in at auth.${DOMAIN}
# (handlers/mod.rs L85-130), and each answer sets the cookie again: a session id
# kept only when the cookie's signature verifies, a new one otherwise. So the
# altered cookie must come back with a new session id, and the issued one with
# its own. Without the second, the first proves nothing. The id is what follows
# the cookie's 44-character HMAC once percent-decoded (cookie 0.18.1
# src/secure/signed.rs L37-45, axum-extra 0.12.6 src/extract/cookie/mod.rs
# L220-225). Only the HMAC's first character is altered, an escape counting as
# one, so an outpost that skipped the check would find the same id. A 2xx is the
# request let through, and Traefik passes it on (v3.8.3
# pkg/middlewares/auth/forward.go L305). A 404 is a host the outpost has no
# provider for, answered by the core instead (src/server/mod.rs L259-290). The
# outpost keeps nothing for a session that never signed in, so this writes
# nothing.
# ---------------------------------------------------------------------------
ak_ip="$(stack_fixed_address authentik-server gw_edge 2>/dev/null)"
[[ "${ak_ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || ak_ip=""
fa_hosts=""
need python3 && fa_hosts="$("${ROOT}/scripts/authentik-blueprints.sh" --expected 2>/dev/null | python3 -c '
import json, sys
from urllib.parse import urlsplit
try:
    for provider in json.load(sys.stdin)["forward_auth"].values():
        print(urlsplit(provider["external_host"]).hostname or "")
except (ValueError, KeyError, TypeError, AttributeError):
    pass
' | sort -u | grep .)"
# Sets ak_code, ak_where, ak_cookie and its session id ak_sid from the outpost's
# answer for host $1, sending cookie $2 when given. The host goes in Host too:
# Authentik takes X-Forwarded-Host only from TRUSTED_PROXY_CIDRS, Traefik's
# address, and this host's bridge address is not among them, so the outpost
# reads Host instead (packages/ak-axum/src/extract/host.rs at 2026.11.1).
outpost_ask() {
  local cookie=() head signed
  [[ -n "${2:-}" ]] && cookie=(-H "Cookie: $2")
  head="$(curl -sS -o /dev/null -D - --max-time 8 "${cookie[@]}" -H "Host: $1" -H "X-Forwarded-Proto: https" \
            -H "X-Forwarded-Host: $1" -H "X-Forwarded-Uri: /" -H "X-Forwarded-Method: GET" \
            "http://${ak_ip}:9000/outpost.goauthentik.io/auth/traefik" 2>/dev/null | tr -d '\r')"
  ak_code="$(awk 'NR == 1 {print $2}' <<<"${head}")"
  ak_where="$(sed -n 's/^[Ll]ocation: //p' <<<"${head}" | head -n 1)"
  ak_cookie="$(sed -n 's/^[Ss]et-[Cc]ookie: \(authentik_proxy_[0-9a-f]*=[^;]*\).*/\1/p' <<<"${head}" | head -n 1)"
  signed="${ak_cookie#*=}"
  printf -v signed '%b' "${signed//%/\\x}"
  ak_sid="${signed:44}"
}
if ! need curl; then
  skip "whether the outpost refuses a request without a session: curl is not installed"
elif [[ -z "${ak_ip}" ]]; then
  bad "gw-authentik-server has no gw_edge address, so Traefik's forward auth has no outpost to ask"
elif [[ -z "${fa_hosts}" ]]; then
  skip "whether the outpost refuses a request without a session: the blueprints' forward-auth hosts could not be read"
else
  signin="https://auth.${DOMAIN}/application/o/authorize/?"
  admitted=""; unsigned=""; unkept=""; wrong=""; unreached=""; hosts=0
  while read -r host; do
    hosts=$((hosts + 1))
    issued="" sid=""
    for how in "no session" "an altered session cookie" "a session that never signed in"; do
      case "${how}" in
        "no session") outpost_ask "${host}" ;;
        "an altered"*)
          issued="${ak_cookie}" sid="${ak_sid}" value="${ak_cookie#*=}"
          case "${value}" in
            A*)   value="B${value:1}" ;;
            %??*) value="A${value:3}" ;;
            *)    value="A${value:1}" ;;
          esac
          outpost_ask "${host}" "${issued%%=*}=${value}" ;;
        *) outpost_ask "${host}" "${issued}" ;;
      esac
      case "${ak_code}" in
        302) if [[ "${ak_where}" != "${signin}"* ]]; then
               wrong+="${host} (${how}: 302 to ${ak_where:-nowhere}) "
             elif [[ -z "${ak_sid}" ]]; then
               wrong+="${host} (${how}: no session cookie in the answer) "
             elif [[ "${how}" == "an altered"* && "${ak_sid}" == "${sid}" ]]; then
               unsigned+="${host} "
             elif [[ "${how}" == "a session"* && "${ak_sid}" != "${sid}" ]]; then
               unkept+="${host} "
             else
               continue
             fi ;;
        2??) admitted+="${host} (${how}: ${ak_code}) " ;;
        404) wrong+="${host} (404: the outpost has no provider for it) " ;;
        "")  unreached+="${host} " ;;
        *)   wrong+="${host} (${how}: ${ak_code}) " ;;
      esac
      break
    done
  done <<<"${fa_hosts}"
  if [[ -n "${admitted}" ]]; then
    bad "the embedded outpost let requests through without a signed-in session: ${admitted% }. Anyone who reaches those routes is in"
  fi
  if [[ -n "${unsigned}" ]]; then
    bad "the embedded outpost kept the session of a cookie whose signature was altered: ${unsigned% }. It takes any session id it is handed as its own"
  fi
  if [[ -n "${unkept}" ]]; then
    bad "the embedded outpost began a new session for its own cookie sent back unaltered: ${unkept% }, so a new one for an altered cookie proves nothing"
  fi
  if [[ -n "${wrong}" ]]; then
    bad "the embedded outpost did not answer these with a redirect to sign in at auth.${DOMAIN} and a session cookie: ${wrong% }"
  fi
  if [[ -n "${unreached}" ]]; then
    bad "gw-authentik-server did not answer on ${ak_ip}:9000 for: ${unreached% }. Traefik answers 500 on their routes"
  fi
  if [[ -z "${admitted}${unsigned}${unkept}${wrong}${unreached}" ]]; then
    pass "the embedded outpost sends all ${hosts} forward-auth hosts to sign in at auth.${DOMAIN}, with no session, with its cookie's signature altered, which it replaced, and with its cookie as issued, which it kept"
  fi
fi

# ---------------------------------------------------------------------------
# The household's brand, as Authentik serves it. look.yaml names the logo, the
# icon and the reef by their addresses under /static/dist/, which reach the
# files only through the server's mount of config/static/authentik/brand
# (stacks/identity.yaml). Without it every page shows a broken logo and no
# reef, and the comparison above, which reads the brand's fields, cannot tell.
# So each file is fetched from the server as a visitor's browser fetches it,
# and compared with the file here, with the type a browser draws it by.
# ---------------------------------------------------------------------------
brand_body="$(mktemp)"
if ! need curl || ! need sha256sum; then
  skip "whether Authentik serves the household's brand: curl or sha256sum is not installed"
elif [[ -z "${ak_ip}" ]]; then
  skip "whether Authentik serves the household's brand: gw-authentik-server has no gw_edge address"
else
  misserved=""; files=0
  for file in "${ROOT}"/config/static/authentik/brand/*; do
    [[ -f "${file}" ]] || continue
    files=$((files + 1))
    name="${file##*/}"
    case "${name}" in
      *.svg) want_type="image/svg+xml" ;;
      *.png) want_type="image/png" ;;
      *)     want_type="a type validate.sh refuses" ;;
    esac
    got="$(curl -sS --max-time 8 -o "${brand_body}" -w '%{http_code} %{content_type}' \
             "http://${ak_ip}:9000/static/dist/assets/purplecoral/${name}" 2>/dev/null)"
    if [[ "${got%% *}" != 200 ]]; then
      misserved+="${name} (${got%% *}) "
    elif [[ "${got#* }" != "${want_type}"* ]]; then
      misserved+="${name} (served as ${got#* }) "
    elif [[ "$(sha256sum < "${brand_body}")" != "$(sha256sum < "${file}")" ]]; then
      misserved+="${name} (not the file here) "
    fi
  done
  if (( files == 0 )); then
    bad "config/static/authentik/brand holds no files, so Authentik's pages show no logo"
  elif [[ -n "${misserved}" ]]; then
    bad "Authentik does not serve the household's brand as config/static/authentik/brand holds it: ${misserved% }. Check authentik-server's mount of it in stacks/identity.yaml"
  else
    pass "Authentik serves all ${files} files of the household's brand as config/static/authentik/brand holds them"
  fi
fi

# Each tile's icon is a name in the style sheet Authentik serves its pages
# with, whose version is the pin's. A name it lacks draws nothing, and its
# tile looks broken to whoever opens the library.
if need curl && [[ -n "${ak_ip}" ]]; then
  ak_version="$(sed -nE 's#^[[:space:]]+image:[[:space:]]+ghcr\.io/goauthentik/server:([^@[:space:]]+).*#\1#p' "${ROOT}/stacks/identity.yaml" | head -n 1)"
  got="$(curl -sS --max-time 8 -o "${brand_body}" -w '%{http_code}' \
           "http://${ak_ip}:9000/static/dist/styles/interface-${ak_version}.css" 2>/dev/null)"
  mapfile -t glyphs < <(sed -nE 's#.*meta_icon: fa://(fa-[a-z0-9-]+).*#\1#p' "${ROOT}/config/static/authentik/blueprints/access.yaml" | sort -u)
  undrawn=""
  for glyph in "${glyphs[@]}"; do
    grep -qE "\.${glyph}:before[,{]" "${brand_body}" || undrawn+="${glyph} "
  done
  if [[ "${got}" != 200 ]]; then
    bad "Authentik does not serve its style sheet interface-${ak_version}.css (${got}), so whether it draws each tile's icon could not be read"
  elif [[ -n "${undrawn}" ]]; then
    bad "Authentik's style sheet draws no ${undrawn% }, which access.yaml gives a tile of the library: that tile wears nothing"
  else
    pass "Authentik's style sheet draws each of the ${#glyphs[@]} icons access.yaml gives the library's tiles"
  fi
fi
rm -f "${brand_body}"

# ---------------------------------------------------------------------------
# Uptime Kuma, live: the one thing watching between these runs, and so the one
# whose drift goes unseen longest. What it holds is compared with
# config/templates/uptime-kuma. What its monitors report now is a note, not a
# failure: a service down is Kuma's to announce through ALERT_URL, and failing
# here as well would announce it twice.
# ---------------------------------------------------------------------------
kumacheck="$("${ROOT}/scripts/uptime-kuma.sh" --check 2>&1)"
case $? in
  0) pass "Uptime Kuma holds exactly the monitors and alert channel config/templates/uptime-kuma declares" ;;
  1) bad "Uptime Kuma differs from config/templates/uptime-kuma:"
     grep -v '^note: ' <<<"${kumacheck}" | sed 's/^/      /'
     printf '      ./scripts/uptime-kuma.sh converges it again. make reload runs it too.\n' ;;
  *) bad "$(grep -v '^note: ' <<<"${kumacheck}")" ;;
esac
while IFS= read -r line; do
  [[ "${line}" == "note: "* ]] && note "Uptime Kuma: ${line#note: }"
done <<<"${kumacheck}"
# Its page's flag font is Kuma's own, not jsDelivr's (images/uptime-kuma):
# no script it serves names jsDelivr, and the font answers from Kuma.
kumafont="$(pm exec gw-uptime-kuma sh -c 'grep -rl "cdn\.jsdelivr\.net" /app/dist --include=*.js | head -1; \
  test -s /app/dist/assets/TwemojiCountryFlags.woff2 && echo FONT' 2>/dev/null)"
if [[ "${kumafont}" != "FONT" ]]; then
  bad "Uptime Kuma's page ${kumafont:+asks jsDelivr for its flag font (${kumafont%%$'\n'*})}${kumafont:-could not be read}: it runs an image not built from images/uptime-kuma. make update"
else
  pass "Uptime Kuma serves its page's flag font itself, and no script of its page names jsDelivr"
fi

# ---------------------------------------------------------------------------
# The router, from where every container stands. Everything on the Pi reaches
# the LAN as ${PI_LAN_IP}, a compromised container included, and that address
# is outside ${ADMIN_SUBNET}. So the router should offer it nothing to manage
# the router with and nothing to open a port through the boundary with: no
# UPnP, no NAT-PMP or PCP, no SNMP on 'public', no SSH, no Telnet and no web
# UI (docs/05-router.md §11).
#
# UPnP is asked by unicast. The replies to a multicast M-SEARCH come from the
# router's own address, which conntrack does not match to the group asked, so
# the input chain drops them and the check could never fail. A router that
# answers nothing at all proves nothing either, so one with no ARP entry, and
# that refused nothing, is a skip.
# ---------------------------------------------------------------------------
if ! need python3 || ! need ip; then
  skip "the router's management and port-mapping surface: python3 and ip are needed"
else
  routercheck="$(ROUTER_IP="${ROUTER_IP}" PI_LAN_IP="${PI_LAN_IP}" ADMIN_SUBNET="${ADMIN_SUBNET}" \
                 python3 - 2>&1 <<'ROUTERPY'
import ipaddress, os, socket, ssl, subprocess
from concurrent.futures import ThreadPoolExecutor

router, pi = os.environ["ROUTER_IP"], os.environ["PI_LAN_IP"]
admin = ipaddress.ip_network(os.environ["ADMIN_SUBNET"], strict=False)
answered = []


def udp(port, payload):
    """open when the router answers, closed when it refuses, silent otherwise."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(3)
    try:
        s.connect((router, port))
        s.send(payload)
        s.recv(2048)
        return "open"
    except ConnectionRefusedError:
        return "closed"
    except socket.timeout:
        return "silent"
    except OSError as e:
        return "error: %s" % e
    finally:
        s.close()


def tcp(port):
    try:
        with socket.create_connection((router, port), timeout=3):
            return "open"
    except ConnectionRefusedError:
        return "closed"
    except socket.timeout:
        return "silent"
    except OSError as e:
        return "error: %s" % e


def status_line(port):
    """The first line the web UI answers with, if it answers one."""
    try:
        conn = socket.create_connection((router, port), timeout=5)
        if port == 443:
            ctx = ssl.create_default_context()
            ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE
            conn = ctx.wrap_socket(conn)
        with conn:
            conn.sendall(b"GET / HTTP/1.0\r\nHost: " + router.encode() + b"\r\n\r\n")
            return conn.recv(256).split(b"\r\n", 1)[0].decode("latin-1", "replace")
    except OSError:
        return ""


msearch = ("M-SEARCH * HTTP/1.1\r\nHOST: %s:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\n"
           "ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n" % router).encode()
snmp = bytes.fromhex("302902010104067075626c6963a01c02041a2b3c4d020100020100"
                     "300e300c06082b060102010101000500")
# At once: a router that drops rather than refuses costs each probe its timeout.
with ThreadPoolExecutor(7) as pool:
    probes = {key: pool.submit(*job) for key, job in {
        "upnp": (udp, 1900, msearch),
        "natpmp": (udp, 5351, b"\x00\x00"),
        "snmp": (udp, 161, snmp),
        "ssh": (tcp, 22),
        "telnet": (tcp, 23),
        "http": (tcp, 80),
        "https": (tcp, 443),
    }.items()}
probes = {key: future.result() for key, future in probes.items()}
errors = sorted("%s %s" % (k, v) for k, v in probes.items() if v.startswith("error"))
neigh = subprocess.run(["ip", "-4", "neigh", "show", router], capture_output=True, text=True).stdout
alive = "lladdr" in neigh or any(v in ("open", "closed") for v in probes.values())

if errors:
    print("SKIP the router's surface could not be probed: %s" % "; ".join(errors))
elif not alive:
    print("SKIP the router at %s answered nothing and has no ARP entry, so what is closed proves nothing: "
          "is ROUTER_IP right?" % router)
else:
    if probes["upnp"] == "open":
        print("FAIL the router answers UPnP discovery for an Internet Gateway Device, so any LAN device can "
              "open a port through it: turn UPnP off (docs/05-router.md §3)")
    if probes["natpmp"] == "open":
        print("FAIL the router answers NAT-PMP or PCP on UDP 5351, the other way a LAN device opens a port "
              "through it: turn it off with UPnP (docs/05-router.md §3)")
    if probes["snmp"] == "open":
        print("FAIL the router answers SNMP with the community 'public', which reads out its configuration: "
              "turn SNMP off (docs/05-router.md §11)")
    for key, port, name in (("ssh", 22, "SSH"), ("telnet", 23, "Telnet")):
        if probes[key] == "open":
            print("FAIL the router accepts %s on %d from %s, so from anything in the Pi's own network "
                  "namespace, wg-easy included: turn it off, or limit its management to ADMIN_SUBNET "
                  "(docs/05-router.md §11)" % (name, port, pi))
    if ipaddress.ip_address(pi) in admin:
        print("NOTE PI_LAN_IP is inside ADMIN_SUBNET, so the router's web UI answering it is not a fault here")
    else:
        for key, port in (("http", 80), ("https", 443)):
            if probes[key] == "open":
                line = status_line(port)
                print("FAIL the router's web UI accepts %s on %d%s, so anything in the Pi's own network "
                      "namespace, wg-easy included, reaches it: limit its management to ADMIN_SUBNET "
                      "(docs/05-router.md §11)"
                      % (pi, port, " (%s)" % line if line else ""))
    print("OK the router offers %s no UPnP, NAT-PMP or PCP, no SNMP on 'public', no SSH, no Telnet%s"
          % (pi, "" if ipaddress.ip_address(pi) in admin else " and no web UI"))
print("DONE")
ROUTERPY
)"
  if [[ "${routercheck}" != *DONE ]]; then
    bad "the router check did not run to completion: unverified, not passed:"
    printf '%s\n' "${routercheck}" | sed 's/^/      /'
  elif grep -q '^FAIL' <<<"${routercheck}"; then
    while IFS= read -r line; do
      case "${line}" in
        FAIL*) bad "router: ${line#FAIL }" ;;
        NOTE*) note "router: ${line#NOTE }" ;;
      esac
    done <<<"${routercheck}"
  else
    while IFS= read -r line; do
      case "${line}" in
        OK*)   pass "${line#OK }" ;;
        SKIP*) skip "${line#SKIP }" ;;
        NOTE*) note "router: ${line#NOTE }" ;;
      esac
    done <<<"${routercheck}"
  fi
fi

# ---------------------------------------------------------------------------
# The router's exported configuration (docs/05-router.md §11). Only its own UI
# exports it, by hand after a change, so nothing else notices an export never
# made or gone stale: a note for either, at 90 days. A plaintext export there
# holds the router's admin credentials and the WAN login in the clear, which
# backup.sh leaves out with a warning every night: a failure here. The
# directory is backup.sh's own, under BACKUP_DEST or its default.
# ---------------------------------------------------------------------------
rx_dir="${BACKUP_DEST:-/srv/backup/gateway}/router"
rx_newest=""
rx_plain=()
for rx_f in "${rx_dir}"/*; do
  [[ -f "${rx_f}" ]] || continue
  if [[ "${rx_f}" != *.age ]]; then
    rx_plain+=("${rx_f##*/}")
  elif [[ -z "${rx_newest}" || "${rx_f}" -nt "${rx_newest}" ]]; then
    rx_newest="${rx_f}"
  fi
done
if (( ${#rx_plain[@]} )); then
  bad "${rx_dir} holds a router export in the clear, its admin credentials and WAN login readable: ${rx_plain[*]}. Encrypt it to BACKUP_AGE_RECIPIENT, then delete it (docs/05-router.md §11)"
fi
if [[ -z "${rx_newest}" ]]; then
  note "no encrypted router export in ${rx_dir}, so no backup holds the router's configuration: export it by hand (docs/05-router.md §11)"
else
  rx_days=$(( ($(date +%s) - $(stat -c %Y "${rx_newest}")) / 86400 ))
  if (( rx_days > 90 )); then
    note "the newest router export, ${rx_newest##*/}, is ${rx_days} days old: export the router's configuration again if anything changed since (docs/05-router.md §11)"
  else
    rx_clear=", and none is kept in the clear"
    (( ${#rx_plain[@]} )) && rx_clear=""
    pass "the newest router export, ${rx_newest##*/}, is ${rx_days} days old${rx_clear}"
  fi
fi

# ---------------------------------------------------------------------------
# The public record. Nothing here creates it but the optional DDNS updater,
# every other check passes without it, and only someone away from the house
# can see it fail, which is exactly why it belongs in a check that runs at
# home. Comparing against the WAN address as seen from outside is what catches
# the stale record. Comparing against Cloudflare's ranges is what catches the
# proxied one. With the updater on, the record must also hold what the updater
# last set, read from its own log, and its last cycle must have finished: it
# keeps a record's proxy status as it finds it (AGENTS.md §5), so a record
# proxied by hand stays proxied until setup's vpn step, at make reload, sets it
# DNS-only with the updater's token, and only this says so in between.
# ---------------------------------------------------------------------------
# Why WG_HOST answers an address it should not. A Cloudflare address means the
# record is proxied, which WireGuard cannot cross. Anything else, the second
# argument says.
explain_record() {  # explain_record ADDRESS OTHERWISE
  local cf
  need python3 || return 0
  cf="$(curl -sS --max-time 10 https://www.cloudflare.com/ips-v4 2>/dev/null)"
  if [[ -n "${cf}" ]] && printf '%s' "${cf}" | python3 -c '
import ipaddress, sys
a = ipaddress.ip_address(sys.argv[1])
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        if a in ipaddress.ip_network(line):
            raise SystemExit(0)
    except ValueError:
        continue
raise SystemExit(1)
' "$1" 2>/dev/null; then
    printf '      That is a Cloudflare address: the record is proxied. WireGuard cannot\n'
    printf '      work through it, CrowdSec will ban the edge, and HTTP/3 is inert.\n'
    printf '      Set the record to DNS-only (grey cloud).\n'
    [[ -n "${CF_DDNS_API_TOKEN:-}" ]] &&
      printf '      The DDNS updater keeps the proxy status it finds, but make reload sets it\n      with the updater'"'"'s token.\n'
  else
    printf '      %s\n' "$2"
  fi
  return 0
}

# What the DDNS updater last set, from its log, as state|address|line: the
# address of the last cycle that confirmed WG_HOST's A record, and whether the
# newest cycle did (ok), is under way (pending) or failed. favonia 1.18.0
# opens each cycle with its detection and closes it with one of three lines
# on the record (internal/updater/updater.go, internal/setter/setter.go), read
# here without its name: it keeps WG_HOST's alone, which make validate
# requires, and prints the name as it reads it, end dots dropped and an xn--
# label in Unicode (internal/domain/fqdn.go), not as .env spells it. Its
# failures begin "Failed to" or "Could not". EMOJI is false in the stack.
ddns_state() {
  journalctl -q -o cat -n 400 CONTAINER_NAME=gw-cloudflare-ddns 2>&1 | awk '
    { line = tolower($0) }
    match($0, /Detected IPv4 address: [0-9.]+$/) {
      seen = substr($0, RSTART + 23); state = "pending"; why = ""; next
    }
    line ~ /^[^a-z]*(the a records for .* are already up to date|updated an outdated a record for |added a new a record for )/ {
      if (state != "failed") { set = seen; state = "ok" }
      next
    }
    line ~ /^[^a-z]*(failed to|could not|no valid ipv4)/ { state = "failed"; why = $0 }
    END { print state "|" set "|" why }'
}

if ! need dig || ! need curl; then
  skip "public DNS record: dig and curl are both needed"
else
  wan=""
  for svc in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com; do
    wan="$(curl -sS --max-time 8 "${svc}" 2>/dev/null | tr -d '[:space:]')"
    [[ "${wan}" =~ ^[0-9.]+$ ]] && break || wan=""
  done
  # dig prints its own errors on stdout, ";; no servers could be reached" last
  # among them (9.18.39 and 9.20.18 alike, observed), so only address lines are
  # answers, and the reply's status says whether 1.1.1.1 said anything about
  # the name (ask, above). A SERVFAIL is 1.1.1.1 failing to resolve it, which
  # is this record's failure. A REFUSED is about the asker, not the name.
  ask "${WG_HOST}" 1.1.1.1; pub_rc=$?; public="${dns_addr}"

  ddns_set=""
  if [[ -n "${CF_DDNS_API_TOKEN:-}" ]]; then
    IFS='|' read -r ddns_now ddns_set ddns_why <<<"$(ddns_state)"
    case "${ddns_now}" in
      ok) ;;
      pending) [[ -n "${ddns_set}" ]] ||
        skip "the DDNS updater's first cycle: it has detected an address and not yet confirmed ${WG_HOST}" ;;
      failed)
        bad "the DDNS updater's last cycle did not confirm ${WG_HOST}'s record:"
        printf '      %s\n' "${ddns_why}"
        printf '      ../tools/stack.sh . logs cloudflare-ddns says why. "Invalid access token": make a new token\n'
        printf '      (docs/01-install.md). "No valid IPv4 addresses": it reached neither Cloudflare nor DNS;\n'
        printf '      make reload loads the gw-ddns rules if they are missing, and restarts it only then;\n'
        printf '      sudo ../tools/stack.sh . restart cloudflare-ddns runs a cycle at once\n' ;;
      *) bad "gw-cloudflare-ddns has logged no cycle: the DDNS updater is not running: ../tools/stack.sh . logs cloudflare-ddns" ;;
    esac
  fi

  if [[ ${pub_rc} -ne 0 && "${dns_status}" != SERVFAIL ]]; then
    skip "public DNS record: 1.1.1.1 gave no answer for ${WG_HOST} (${dns_status})"
  elif [[ -z "${public}" ]]; then
    bad "${WG_HOST} does not resolve publicly (1.1.1.1 answers ${dns_status}): no peer outside the house can find wg0"
  elif [[ -n "${ddns_set}" && "${public}" != "${ddns_set}" ]]; then
    bad "${WG_HOST} resolves to ${public}, but the DDNS updater last set ${ddns_set}."
    explain_record "${public}" "Changed outside the updater, or 1.1.1.1 still holds the old answer for up to its TTL."
  elif [[ -z "${wan}" ]]; then
    skip "public record comparison: could not determine this connection's WAN address"
  elif [[ "${public}" == "${wan}" && -n "${ddns_set}" ]]; then
    pass "${WG_HOST} resolves to ${public}, the address the DDNS updater last set and this connection's WAN address"
  elif [[ "${public}" == "${wan}" ]]; then
    pass "${WG_HOST} resolves to ${public}, which is this connection's WAN address"
  elif [[ -n "${ddns_set}" ]]; then
    bad "${WG_HOST} resolves to ${public}, which the DDNS updater set, but this connection's WAN address is ${wan}."
    printf '      Cloudflare'"'"'s trace, which the updater reads, and %s disagree about it.\n' "${svc}"
  else
    bad "${WG_HOST} resolves to ${public}, but this connection's WAN address is ${wan}."
    explain_record "${public}" "The record is stale: it points at a WAN address you no longer have."
  fi

  # The private zone. AdGuard answers every name in DOMAIN, and a public record
  # for one points the internet at a gateway that serves it nothing: it only
  # says the name exists. The random label catches a wildcard. Each name's own
  # reply is the control that 1.1.1.1 was asked: only NOERROR and NXDOMAIN say
  # whether it has a record, and no reply, a SERVFAIL or a REFUSED is not "no
  # record".
  if [[ ${pub_rc} -eq 9 ]]; then
    skip "whether DOMAIN publishes records: 1.1.1.1 did not answer for WG_HOST, so it was not asked"
  else
    leaked=""; unasked=""
    for name in "${DOMAIN}" "auth.${DOMAIN}" "media.${DOMAIN}" "zz-smoke-$(date +%s).${DOMAIN}"; do
      ask "${name}" 1.1.1.1 || { unasked+="${name} (${dns_status}), "; continue; }
      [[ -n "${dns_addr}" ]] && leaked+="${name} -> ${dns_addr}; "
    done
    if [[ -n "${leaked}" ]]; then
      bad "the private zone resolves publicly: ${leaked%; }"
      printf '      Delete the A records for %s and *.%s at the DNS provider. Only WG_HOST is public.\n' "${DOMAIN}" "${DOMAIN}"
    elif [[ -n "${unasked}" ]]; then
      skip "whether DOMAIN publishes records: 1.1.1.1 gave no answer for ${unasked%, }"
    else
      pass "${DOMAIN} publishes no address records: its names resolve through AdGuard alone"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# The email aliases, while EMAIL_ALIAS_DOMAIN is set. Their mail goes to
# Cloudflare's MX hosts alone, as 1.1.1.1 answers for the domain, and Email
# Routing holds what .env says: routing on, the mailbox verified, the catch-all
# as EMAIL_CATCH_ALL says and each of the gateway's own addresses there an
# alias (../tools/email-aliases.py check, which names no alias and no mailbox).
# Whether a message reaches the mailbox, only one sent to an alias can say.
# ---------------------------------------------------------------------------
if [[ -n "${EMAIL_ALIAS_DOMAIN:-}" ]]; then
  alias_domain="${EMAIL_ALIAS_DOMAIN,,}"
  if ! need dig; then
    skip "${alias_domain}'s MX records: dig is needed"
  else
    mx_out="$(dig -r +noall +comments +answer +time=3 +tries=1 MX "${alias_domain}" @1.1.1.1 2>/dev/null)"; mx_rc=$?
    mx_status="$(sed -n 's/^;; ->>HEADER<<-.* status: \([A-Z0-9]*\),.*/\1/p' <<<"${mx_out}" | tail -n1)"
    mx_hosts="$(awk '$4 == "MX" { print tolower($6) }' <<<"${mx_out}" | sort -u | tr '\n' ' ')"
    mx_other="$(tr ' ' '\n' <<<"${mx_hosts}" | grep -v -e '^$' -e '[.]mx[.]cloudflare[.]net[.]$' | tr '\n' ' ')"
    if [[ ${mx_rc} -ne 0 || -z "${mx_status}" ]]; then
      skip "${alias_domain}'s MX records: 1.1.1.1 gave no answer (${mx_status:-dig exit ${mx_rc}})"
    elif [[ "${mx_status}" == SERVFAIL ]]; then
      bad "1.1.1.1 cannot resolve ${alias_domain} (SERVFAIL), so senders cannot find where its aliases' mail goes"
    elif [[ "${mx_status}" != NOERROR && "${mx_status}" != NXDOMAIN ]]; then
      skip "${alias_domain}'s MX records: 1.1.1.1 answered ${mx_status}"
    elif [[ -z "${mx_hosts// /}" ]]; then
      bad "${alias_domain} publishes no MX record, so every alias refuses mail: make email, then its Email Routing page in Cloudflare's dashboard"
    elif [[ -n "${mx_other// /}" ]]; then
      bad "${alias_domain}'s MX records name ${mx_other% } beside or instead of Cloudflare's, so mail sent there misses the aliases: delete them"
    else
      pass "${alias_domain}'s MX records are Cloudflare Email Routing's alone"
    fi
  fi
  if ! need python3; then
    skip "Email Routing's state: python3 is needed"
  else
    # While EMAIL_SEND_FROM is set, the members' addresses go through a pipe,
    # counted and never named. A members' list that could not be read is said
    # once, and the rest is checked without it.
    if [[ -n "${EMAIL_SEND_FROM:-}" ]]; then
      members_err="$(mktemp)"
      aliases_out="$("${ROOT}/scripts/recovery-mail.sh" members 2>"${members_err}" |
                     python3 -I "${ROOT}/../tools/email-aliases.py" "${ROOT}/.env" check --members - 2>&1)"
      aliases_rc=$?
      [[ -s "${members_err}" ]] && bad "the members' addresses could not be read: $(tr -s ' \n' ' ' <"${members_err}" | sed 's/^ //; s/ $//')"
      rm -f "${members_err}"
    else
      aliases_out="$(python3 -I "${ROOT}/../tools/email-aliases.py" "${ROOT}/.env" check 2>&1)"; aliases_rc=$?
    fi
    case ${aliases_rc} in
      0)
        while IFS=$'\t' read -r kind text; do
          case "${kind}" in
            pass) pass "email aliases: ${text}" ;;
            bad) bad "email aliases: ${text}" ;;
            note) note "email aliases: ${text}" ;;
            "") ;;
            *) bad "tools/email-aliases.py check printed what it should not: ${kind} ${text}" ;;
          esac
        done <<<"${aliases_out}"
        ;;
      2) skip "Email Routing's state: Cloudflare could not be reached, or could not answer" ;;
      *) bad "Email Routing's state could not be read: $(tr -s ' \n' ' ' <<<"${aliases_out}" | sed 's/^ //; s/ $//')" ;;
    esac
  fi
fi

# ---------------------------------------------------------------------------
# Password recovery's mail, while EMAIL_SEND_FROM is set: the worker logs in
# to Cloudflare's relay with the token's file and offers the sender, sending
# nothing (scripts/recovery-mail.sh relay). Whether a reset reaches a member,
# only one sent can say: make test-mail sends Authentik's test message.
# ---------------------------------------------------------------------------
if [[ -n "${EMAIL_SEND_FROM:-}" ]]; then
  while IFS=$'\t' read -r kind text; do
    case "${kind}" in
      pass) pass "recovery mail: ${text}" ;;
      bad) bad "recovery mail: ${text}" ;;
      note) note "recovery mail: ${text}" ;;
      "") ;;
      *) bad "scripts/recovery-mail.sh relay printed what it should not: ${kind} ${text}" ;;
    esac
  done <<<"$("${ROOT}/scripts/recovery-mail.sh" relay 2>&1)"
fi

# The secrets that reach their containers as files (docs/secrets.md): in no
# running container's environment, as container inspect would show it, and
# each file where host-prep.sh writes it, as it writes it.
leaked=()
for c in $(pm ps --format '{{.Names}}' --filter name='^gw-' 2>/dev/null); do
  env_dump="$(pm inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "${c}" 2>/dev/null)"
  for key in AUTHENTIK_SECRET_KEY PG_PASS CF_DNS_API_TOKEN CF_EMAIL_SEND_TOKEN NTFY_PASSWORD NTFY_READER_PASSWORD \
             CF_DDNS_API_TOKEN ADGUARD_PASSWORD STANDBY_ADGUARD_PASSWORD; do
    [[ -n "${!key:-}" ]] && grep -qF -- "${!key}" <<<"${env_dump}" && leaked+=("${c} holds ${key}")
  done
done
if (( ${#leaked[@]} )); then
  bad "a secret is in a running container's environment, which inspect shows: ${leaked[*]}. make reload, which writes the files and recreates them"
else
  pass "no running container's environment holds a secret that has a file"
fi
{
  wrong=()
  for spec in "authentik/secret_key root 1000 440" "authentik/pg_pass root 1000 440" \
              "authentik/email_token root 1000 440" \
              "postgres/pg_pass root 70 440" "traefik/cf_dns_api_token root 0 400" \
              "ntfy/estate root 2586 440" "ntfy/reader root 2586 440" "ddns/api_token root 2587 440" \
              "sync/origin_password root 2588 440" "sync/replica1_password root 2588 440"; do
    read -r rel user gid mode <<<"${spec}"
    got="$(stat -c '%U %g %a' "/etc/selfhost-gateway/secrets/${rel}" 2>/dev/null)"
    [[ "${got}" == "${user} ${gid} ${mode}" ]] || wrong+=("${rel} (${got:-missing})")
  done
  if (( ${#wrong[@]} )); then
    bad "a secret file is missing, or not root's and its container's group's alone: ${wrong[*]}. sudo ./scripts/secret-files.sh"
  else
    pass "the secret files under /etc/selfhost-gateway/secrets are root's, readable by their container's group alone"
  fi
}

# Authentik's Postgres: the major the stack pins, started through start.sh,
# whose settings it holds, and any cluster an upgrade kept beside it
# (config/static/postgres/start.sh, scripts/pg-upgrade.sh).
pg_want="$(pm image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$(pg_image)" 2>/dev/null |
           sed -n 's/^PG_MAJOR=//p')"
pg_have="$(pm exec gw-authentik-postgres psql -X -tAq -U authentik -d authentik -c \
           "select current_setting('server_version_num')::int / 10000 || ' ' || current_setting('wal_compression') || ' ' || current_setting('jit')" \
           2>/dev/null)"
if [[ -z "${pg_have}" ]]; then
  bad "Authentik's Postgres did not answer a query: ../tools/stack.sh . logs authentik-postgres"
elif [[ "${pg_have}" != "${pg_want} lz4 off" ]]; then
  bad "Authentik's Postgres runs as '${pg_have}', not '${pg_want} lz4 off': the pinned major, started through start.sh. make up"
else
  pass "Authentik's Postgres runs ${pg_want}, the major the stack pins, with start.sh's settings"
fi
pg_kept="$(find "$(volume_path gw_authentik_db 2>/dev/null)" -mindepth 1 -maxdepth 1 -regex '.*/[0-9]+' \
           ! -name "${pg_want:-x}" -printf '%f ' 2>/dev/null)"
if [[ -n "${pg_kept}" ]]; then
  note "gw_authentik_db keeps PostgreSQL ${pg_kept% }'s cluster from an upgrade. Once Authentik works: make pg-upgrade DROP_OLD=1"
fi

# --- the operating system -----------------------------------------------------
# The system, security updates, sudo and SSH's policy, as
# tools/host-baseline.sh holds every host to them: Debian 13, sshd -T, the
# upgrades' last run, a reboot left waiting, and sudo-rs as sudo. Then the
# resources the timer checks, and that the timer runs.
host_checks host-baseline.sh host-health.sh

# The weekly reboot (scripts/weekly-reboot.sh): its timer, and a Pi that has
# gone without it. A week held, by a login or an outage, is a note, as it is
# owed again the next week. A second is a failure.
env_default "${ROOT}" WEEKLY_REBOOT
up_days="$(awk '{ printf "%d", $1 / 86400 }' /proc/uptime 2>/dev/null)"
last_run="journalctl -u gateway-reboot says why"
if read -r at _ why 2>/dev/null </var/lib/gateway-reboot/last && [[ "${at}" =~ ^[0-9]+$ ]] &&
   (( $(date +%s) - at < 8 * 86400 )); then
  last_run="$(date -d "@${at}" '+%a %-d %b %H:%M'), ${why}"
fi
if [[ -z "${WEEKLY_REBOOT}" ]]; then
  note "WEEKLY_REBOOT is empty, so the Pi reboots only when HOST_REBOOT_TIME or a person reboots it"
elif ! systemctl is-active --quiet gateway-reboot.timer 2>/dev/null; then
  bad "gateway-reboot.timer is not active, so the Pi's weekly reboot, ${WEEKLY_REBOOT}, does not happen: make schedule"
elif [[ -z "${up_days}" ]]; then
  bad "/proc/uptime could not be read, so whether the Pi has had its weekly reboot is unknown"
elif (( up_days < 8 )); then
  pass "gateway-reboot.timer reboots the Pi weekly, ${WEEKLY_REBOOT}, and it has run ${up_days} days since its last boot"
elif (( up_days < 15 )); then
  note "the Pi has run ${up_days} days, so last week's reboot did not happen: ${last_run}"
else
  bad "the Pi has run ${up_days} days, missing two weekly reboots, ${WEEKLY_REBOOT}: ${last_run}"
fi

# The packages under the stack, at ../tools/host-packages.txt's versions: the
# bouncer at its pin and held there, and Debian's, Podman's among them, at
# their floors, which unattended-upgrades keeps them above.
host_checks host-packages.sh

echo
if [[ "${#skipped[@]}" -gt 0 ]]; then
  printf '%s check(s) did not run%s:\n' "${#skipped[@]}" \
    "$( ((STRICT)) && printf ' (--strict: counted as failures)')"
  printf '  - %s\n' "${skipped[@]}"
  echo
fi
if [[ "${fail}" -ne 0 ]]; then
  echo "Smoke test FAILED. Work top down: a crash-looping container invalidates"
  echo "everything below it."
elif [[ "${#skipped[@]}" -gt 0 ]]; then
  echo "No failures, but the run was incomplete: see the skipped checks above."
else
  echo "Smoke test passed."
fi
echo
echo "What it cannot see: whether any device uses $( ((FAILOVER)) && echo DNS_VIP || echo PI_LAN_IP) as its only resolver,"
echo "or IPv6 from the router, anything resolving over DoH, and the chain split"
echo "(test those from a LAN client with client-check.sh: docs/02-networking.md"
echo "and docs/05-router.md §1 explain why). The standby's own filtering and"
echo "memory (its make smoke), and a dual MASTER that has already healed (read both"
echo "nodes' keepalived journals, docs/07-standby.md)."
exit "${fail}"
