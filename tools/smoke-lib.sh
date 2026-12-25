# shellcheck shell=bash disable=SC2034  # fail is the caller's
# What the directories' scripts/smoke.sh have in common: how a check reports,
# the relay of a tool's own report, and the checks of a VM itself, which are
# the same on every VM. Sourced by smoke.sh, never executed, by the VMs' once
# they have read .env. The stack's own checks stay in the directory, and so
# does the pin of the image it probes with, PROBE, which check-tags.sh and
# Renovate read there. The two Pis use the first two, ask, clock_kept and
# host_checks.
#
#   pass, bad, note LINE      a verdict. bad makes the run fail (fail=1)
#   relay NAME MEANS CMD...   runs a check that prints OK, FAIL and note
#                             lines, and passes each on as its own
#   host_connect ADDRESS PORT prints 0 when this VM opens it, 124 when nothing
#                             answers within six seconds, or another status
#   ask NAME SERVER           NAME's A record from SERVER, in dns_addr, and the
#                             reply's status in dns_status. Fails unless the
#                             reply says something of the name, with 9 when
#                             nothing replied
#   trace_ip                  the address in Cloudflare's trace on its input
#   no_egress NET OPEN SHUT   one probe on NET asks for TRACE: bad OPEN when it
#                             is answered, pass SHUT when it is refused
#   container_up CONTAINER SERVICE checked|unchecked
#                             running, healthy and not restarting. A service
#                             with no healthcheck passes only as unchecked
#   relayed ADDRESS PORT...   each PORT is held by the account's rootlessport
#   firewall_loaded MEANS     table inet <project>, as loaded and persisted
#   proxmox_confines ADDRESS SECTION
#                             Proxmox's firewall is around this VM, which has
#                             ADDRESS. SECTION is docs/01-proxmox.md's
#   tools_refused ADDRESS     the gateway refuses this VM its recovery tools
#   restore_finished          no restore is left half done
#   backup_newer_than HOURS   the newest archive
#   copy_newer_than HOURS WHERE
#                             the newest archive copied off the VM. WHERE says
#                             where every archive is while none is copied
#   clock_kept                NTP keeps the clock that a Pi's Unbound validates
#                             DNSSEC against
#   host_checks SCRIPT...     tools/SCRIPT --check, each
#
# Nothing here but Ctrl-C stops the caller: a check that could not run is bad,
# and says so. The caller ends with exit "${fail}".

# Bash goes on from a child that takes Ctrl-C and exits by itself, as podman
# exec does, and would read it as a failed check.
trap 'exit 130' INT

# Every request a smoke test makes is to this VM, the Pi or the internet by
# address, and means to arrive directly. A proxy in the caller's environment,
# the Pi's Squid set for apt, say, would answer in their place.
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY

fail=0
pass() { printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }

# A line of no kind is an error the check met, and no line at all is a check
# that did not finish: each is a failure.
relay() {
  local name="$1" means="$2" line seen=0
  shift 2
  while IFS= read -r line; do
    seen=1
    case "${line}" in
      "OK    "*) pass "${line#OK    }" ;;
      "FAIL  "*) bad "${line#FAIL  }" ;;
      "note  "*) note "${line#note  }" ;;
      *) bad "${name}: ${line}" ;;
    esac
  done < <("$@" 2>&1)
  (( seen )) || bad "${name} printed nothing, so ${means}"
}

# Cloudflare's trace echoes the caller's address as "ip=...". Reached by
# address, so no resolver is involved in the answer. 1.1.1.1 also answers DNS
# over UDP and TCP to anyone, which makes it the canary for every port but
# the web's. Overridable only to test a smoke test against a stand-in.
TRACE="${SMOKE_TRACE_URL:-https://1.1.1.1/cdn-cgi/trace}"
trace_ip() { sed -n 's/^ip=//p'; }

# Asks SERVER for NAME's A record, in this shell, leaving the first address in
# the answer in dns_addr and the reply's own status in dns_status: NOERROR,
# NXDOMAIN, SERVFAIL, REFUSED and so on, or "no reply". Only NOERROR and
# NXDOMAIN say anything about the name, so only they return 0, and an empty
# dns_addr with either means it has no address. 9 is dig's own: nothing
# replied at all, which is a different repair from a wrong answer. Any other
# reply is 1. dig +short printed nothing and exited 0 for SERVFAIL and REFUSED
# alike (9.18.39, observed), which read as a name without an address. The
# status is the ->>HEADER<<- comment line, printed alike by 9.18.39 and 9.20.18
# (bin/dig/dig.c:841 and :881). -r keeps out the operator's ~/.digrc, which dig
# reads before its command line (preparse_args, dig.c:2580-2586 and
# :2949-2955): a +nottlid there drops the column the address is read from, and
# a +short the status line.
ask() {  # ask NAME SERVER
  local out rc
  dns_addr=""; dns_status="no reply"
  out="$(dig -r +noall +comments +answer +time=3 +tries=1 A "$1" "@$2" 2>/dev/null)"; rc=$?
  if [[ ${rc} -ne 0 ]]; then
    [[ ${rc} -eq 9 ]] || dns_status="dig exit ${rc}"
    return "${rc}"
  fi
  dns_status="$(sed -n 's/^;; ->>HEADER<<-.* status: \([A-Z0-9]*\),.*/\1/p' <<<"${out}" | tail -n1)"
  case "${dns_status}" in
    NOERROR|NXDOMAIN) ;;
    *) dns_status="${dns_status:-a reply without a status line}"; return 1 ;;
  esac
  dns_addr="$(awk '$4 == "A" && $5 ~ /^[0-9.]+$/ { print $5; exit }' <<<"${out}")"
}

host_connect() { timeout 6 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$1" "$2" 2>/dev/null; echo $?; }

# The probe prints its command's status from inside the container, so one that
# never started (a missing network, say) is not read as a block.
no_egress() {
  local rc
  rc="$(pm run --rm --cap-drop ALL --network "$1" "${PROBE:?}" sh -c "wget -q -T 8 -O /dev/null ${TRACE} >/dev/null 2>&1; echo \$?" 2>/dev/null | tail -n 1)"
  case "${rc}" in
    0) bad "$2" ;;
    [1-9]*) pass "$3" ;;
    *) bad "no probe ran on $1, so whether it has egress is unverified" ;;
  esac
}

# systemd restarts a unit whose container exits (Restart=always), each time a
# container of its own, so a crash loop slow enough reads as running, and
# mostly as healthy: Decluttarr waits thirty seconds before it exits.
# NRestarts counts systemd's own restarts. Any other start, by hand, by make
# up or at boot, sets it back to 0.
container_up() {
  local name="$1" svc="$2" health="$3" state restarts started
  state="$(pm inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${name}" 2>/dev/null)"
  restarts="$(pm_ctl show -p NRestarts --value "${name}.service" 2>/dev/null)"
  started="$(pm inspect -f '{{.State.StartedAt.Unix}}' "${name}" 2>/dev/null)"
  if [[ "${state}" == running* ]] && (( ${restarts:-0} > 0 )) && [[ "${started}" =~ ^[0-9]+$ ]] \
     && (( $(date +%s) - started < 300 )); then
    bad "${name} exited and was restarted within five minutes (restart count ${restarts}): ../tools/stack.sh . logs ${svc}"
    return
  fi
  case "${state} ${health}" in
    "running healthy "*) pass "${name} is running and healthy" ;;
    "running none unchecked") pass "${name} is running (no healthcheck)" ;;
    "running none "*) bad "${name} is running with no healthcheck, which its stack file gives it: make up" ;;
    "running starting "*) bad "${name} is running but not yet healthy: run this again once it has settled" ;;
    "running unhealthy "*) bad "${name} is running but unhealthy: ../tools/stack.sh . logs ${svc}" ;;
    " "*) bad "${name} does not exist: make up" ;;
    *) bad "${name} is ${state%% *}: ../tools/stack.sh . logs ${svc}" ;;
  esac
}

# On a rootless VM a published port is the account's own relay, on the VM's
# address alone, which the input chain admits the Pi to: anything else
# holding one would answer in the container's place.
relayed() {
  local address="$1" listeners port line
  local -a relays=() strays=()
  shift
  listeners="$(ss -Hltnp 2>/dev/null)"
  for port in "$@"; do
    line="$(awk -v a="${address}:${port}" '$4 == a' <<<"${listeners}")"
    if [[ "${line}" == *'"rootlessport"'* ]]; then relays+=("${port}"); else strays+=("${port}"); fi
  done
  if (( ${#strays[@]} )); then
    bad "${address}'s ports ${strays[*]} are not the account's relay's: make up, then ss -ltnp names what holds them"
  elif (( ${#relays[@]} )); then
    pass "every published port, ${relays[*]}, is the account's own relay on ${address}"
  fi
}

firewall_loaded() {
  local out table="${STACK_PROJECT:?}"
  if ! nft list table inet "${table}" >/dev/null 2>&1; then
    bad "table inet ${table} is not loaded: $1"
  elif out="$("${ROOT:?}/scripts/firewall.sh" --check 2>&1)"; then
    pass "table inet ${table} is loaded and matches .env, as does /etc/nftables.conf, which nftables.service loads at boot"
  else
    bad "the firewall, as loaded or as persisted, is not what .env renders: sudo ./scripts/firewall.sh:"
    printf '%s\n' "${out}" | sed 's/^/      /'
  fi
}

# Nothing on a VM filters what the host itself sends, and the Pi answers every
# LAN host on 80, so the Pi's 80 is refused this VM by Proxmox alone: it must
# time out, while the Pi's 443, which the same file grants, answers. The file
# also passes no IPv6 and no DHCP.
proxmox_confines() {
  local address="$1" page="docs/01-proxmox.md, section $2" held control canary own6 heard
  held="$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null | grep -F " ${address}/")"
  if [[ -z "${held}" ]]; then
    bad "${LAN_IF} does not hold ${address}, the address Proxmox's firewall lets this VM send from"
  elif grep -qw dynamic <<<"${held}"; then
    bad "${address} is a DHCP lease on ${LAN_IF}: Proxmox's firewall for this VM passes no DHCP, so it will not renew. Fix the address (docs/01-proxmox.md, section 1)"
  else
    pass "${address} is fixed on ${LAN_IF}, as Proxmox's firewall for this VM requires"
  fi
  control="$(host_connect "${PI_LAN_IP}" 443)"
  canary="$(host_connect "${PI_LAN_IP}" 80)"
  if [[ "${control}" != 0 ]]; then
    bad "this VM could not open ${PI_LAN_IP}:443, so whether Proxmox confines it is unverified"
  elif [[ "${canary}" == 124 ]]; then
    pass "Proxmox confines this VM: ${PI_LAN_IP}:443 answers it, and ${PI_LAN_IP}:80, which the Pi answers every LAN host, does not"
  else
    bad "${PI_LAN_IP}:80 answered this VM, and only Proxmox refuses it that: Proxmox's firewall for this VM is not in force (${page})"
  fi
  # An interface that is not there has no address either, and proves nothing.
  own6="$(ip -6 -o addr show dev "${LAN_IF}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1)"
  if ! ip link show dev "${LAN_IF}" >/dev/null 2>&1; then
    bad "this VM has no interface ${LAN_IF}, LAN_IF in .env, so whether IPv6 reaches the LAN from it is unverified"
  elif [[ -z "${own6}" ]]; then
    pass "${LAN_IF} has no IPv6 address, so this VM sends nothing over IPv6"
  elif ! command -v ping >/dev/null; then
    bad "ping is not installed, so whether IPv6 reaches the LAN from this VM is unverified: apt install iputils-ping"
  else
    # The answers reach ping only past the input chain's line that accepts
    # them ahead of its invalid drop (config/templates/nftables).
    heard="$(ping -6 -n -c 3 -i 0.5 -w 4 -I "${LAN_IF}" ff02::1 2>/dev/null \
      | sed -E -n 's/^[0-9]+ bytes from ([^ %]+)(%[^:]*)?: .*/\1/p' | sort -u | grep -vxF "${own6}")"
    if [[ -n "${heard}" ]]; then
      bad "IPv6 reaches the LAN from this VM: $(paste -sd ' ' <<<"${heard}") answered ff02::1, so Proxmox's firewall for this VM is not in force"
    else
      pass "no LAN host answers this VM over IPv6"
    fi
  fi
}

# Traefik's dashboard, AdGuard and wg-easy ask for no second factor, and this
# VM is on the LAN their chain admits, so the gateway refuses it them by its
# address, answering 418 itself (gateway/AGENTS.md section 5). The certificate
# is checked, so a 418 counts only from what holds the gateway's for that name.
tools_refused() {
  local address="$1" tool code rc
  local -a turned_away=()
  for tool in traefik dns vpn; do
    rc=0
    code="$(curl -s -o /dev/null -w '%{http_code}' -m 10 --resolve "${tool}.${DOMAIN}:443:${PI_LAN_IP}" \
      "https://${tool}.${DOMAIN}/")" || rc=$?
    case "${code}" in
      418) turned_away+=("${tool}.${DOMAIN}") ;;
      000)
        if (( rc == 60 )); then
          bad "${tool}.${DOMAIN} on ${PI_LAN_IP}:443 served this VM a certificate it does not trust for that name (curl exit 60), so what answered is not shown to be the gateway"
        else
          bad "${tool}.${DOMAIN} did not answer this VM on ${PI_LAN_IP}:443 (curl exit ${rc}), so whether the gateway refuses it the recovery tools is unverified"
        fi ;;
      *) bad "${tool}.${DOMAIN} answered this VM ${code}, not the gateway's 418: its recovery-refused does not name ${address}, or the Pi has not run make reload since it was pulled (gateway/AGENTS.md section 8)" ;;
    esac
  done
  [[ ${#turned_away[@]} -eq 3 ]] && pass "the gateway refuses this VM its recovery tools: ${turned_away[*]} answer 418"
}

# backup.sh refuses every night until a restore that stopped part-way is
# finished. The archive's age would say so only a day later.
restore_finished() {
  if [[ -e "${STACK_RESTORE}" ]]; then
    bad "a restore has not finished, and backup.sh refuses until it has: $(head -n1 "${STACK_RESTORE}"). Run it again (docs/05-operations.md, Backups)"
  else
    pass "no restore is left unfinished"
  fi
}

# The newest of backup.sh's finished archives. A backup that fails alerts by
# itself. One that stopped running (a timer disabled, a unit removed) alerts
# nothing, and this is where it shows.
backup_newer_than() {
  local newest stamp archive hours unit="${STACK_PROJECT}-backup"
  newest="$(find "${BACKUP_DEST}" -maxdepth 1 -type f -name "${STACK_ARCHIVE}" -printf '%T@ %f\n' 2>/dev/null | sort -n | tail -n 1)"
  if [[ -z "${newest}" ]]; then
    bad "no backup in ${BACKUP_DEST}: sudo make backup makes one, and ${unit}.timer one each night"
    return
  fi
  read -r stamp archive <<<"${newest}"
  hours=$(( ($(date +%s) - ${stamp%.*}) / 3600 ))
  if (( $(date +%s) - ${stamp%.*} < $1 * 3600 )); then
    pass "the newest backup, ${archive}, is ${hours}h old"
  else
    bad "the newest backup, ${archive}, is ${hours}h old: none has been made since. systemctl status ${unit}.timer ${unit}.service"
  fi
}

# Its copy off the VM, by the marker backup-push.sh writes beside each archive
# it sent, and that archive's age.
copy_newer_than() {
  local marker made hours unit="${STACK_PROJECT}-backup-push"
  if [[ -z "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
    note "BACKUP_OFFBOX_REMOTE is empty: $2"
    return
  elif [[ -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
    bad "BACKUP_OFFBOX_REMOTE is set and BACKUP_AGE_RECIPIENT is not, so no push is installed and nothing leaves the VM: set it, then make reload"
    return
  fi
  marker="$(find "${BACKUP_DEST}" -maxdepth 1 -type f -name "${STACK_ARCHIVE}.pushed" -printf '%f\n' 2>/dev/null | sort | tail -n 1)"
  if [[ -z "${marker}" ]]; then
    bad "no archive has been copied off the VM: sudo make backup-push"
    return
  fi
  made="$(stat -c %Y "${BACKUP_DEST}/${marker%.pushed}" 2>/dev/null || stat -c %Y "${BACKUP_DEST}/${marker}")"
  hours=$(( ($(date +%s) - made) / 3600 ))
  if (( $(date +%s) - made < $1 * 3600 )); then
    pass "the newest archive copied off the VM, ${marker%.pushed}, is ${hours}h old"
  else
    bad "the newest archive copied off the VM, ${marker%.pushed}, is ${hours}h old: the last push did not run, or failed. systemctl status ${unit}.timer ${unit}.service"
  fi
}

# keepalived's clock probe asks only whether NTP has set the clock since the
# boot, so a clock that NTP no longer keeps shows here alone.
clock_kept() {
  if [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == yes ]]; then
    pass "the clock is NTP-synchronised, so DNSSEC validates"
    return
  fi
  bad "the clock is not NTP-synchronised: NTP has not set it since the boot, or has not answered"
  printf '      for nine hours. DNSSEC fails against a stale clock (timedatectl timesync-status)\n'
}

host_checks() {
  local script
  for script in "$@"; do
    relay "tools/${script} --check" "it checked nothing" "${STACK_TOOLS}/${script}" "${ROOT}" --check
  done
}
