#!/usr/bin/env bash
# Gives LAN_IF its static address, makes the DMZ's VLAN and loads the gateway's
# nftables tables, and puts all of it back after 120 seconds unless confirmed.
#
# --check changes nothing. It exits 0 where the host has all of it as .env and
# this checkout give it, and otherwise says what differs and exits 1. setup.sh
# asks it whether there is anything to apply, and smoke.sh whether what filters
# this host is what the repository says.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/trusted-admin.sh
source "${ROOT}/scripts/trusted-admin.sh"
# shellcheck source=../tools/in-force.sh
source "${STACK_TOOLS}/in-force.sh"

require_root
load_env "${ROOT}/.env"

command -v nft >/dev/null || { echo "Install nftables: apt install nftables" >&2; exit 1; }
command -v ping >/dev/null || { echo "Install iputils-ping: apt install iputils-ping" >&2; exit 1; }
command -v unshare >/dev/null || { echo "unshare is missing: apt install util-linux" >&2; exit 1; }

# 12-lan.network gives this Pi PI_LAN_IP/24, and the kernel will not install a
# gateway outside it. Refused before anything is touched, since the revert is
# a risk of its own (docs/decisions.md, The revert and the firewall's stop
# touch the gateway's two tables alone), so a mistake visible in .env never
# reaches it.
if [[ "${PI_LAN_IP%.*}" != "${ROUTER_IP%.*}" ]]; then
  echo "ROUTER_IP ${ROUTER_IP} is not on ${PI_LAN_IP}/24, so it cannot be this Pi's gateway." >&2
  echo "Correct PI_LAN_IP and ROUTER_IP in .env ('make validate' checks both) and retry." >&2
  exit 1
fi

# A dotted quad as one number, or a failure for anything else. A leading zero
# is refused: nft reads 010 as octal.
quad() {
  local o='(0|[1-9][0-9]{0,2})' octet n=0
  [[ "$1" =~ ^${o}\.${o}\.${o}\.${o}$ ]] || return 1
  for octet in "${BASH_REMATCH[@]:1}"; do
    ((octet < 256)) || return 1
    n=$((n << 8 | octet))
  done
  echo "${n}"
}

# trusted_admin, what sshd and wg-easy's API on 51821 admit, is the whole LAN
# until TRUSTED_ADMIN_NARROW=1 narrows it to ADMIN_SUBNET (AGENTS.md §5).
# Narrowed, ADMIN_SUBNET must be a range inside the LAN, refused here as
# ROUTER_IP is: nft resolves a name in the set, and loads a mistyped prefix as
# the range it names, so a typo either shuts out the next login or admits more
# than the LAN.
trusted_admin_lan || exit 1
if [[ "${TRUSTED_ADMIN_NARROW:-}" == 1 ]]; then
  admin_bits=32 lan_bits="${LAN_SUBNET#*/}"
  [[ "${TRUSTED_ADMIN_LAN}" == */* ]] && admin_bits="${TRUSTED_ADMIN_LAN#*/}"
  if [[ ! "${admin_bits}" =~ ^(0|[1-9][0-9]?)$ || ! "${lan_bits}" =~ ^(0|[1-9][0-9]?)$ ]] ||
     ! admin_addr="$(quad "${TRUSTED_ADMIN_LAN%/*}")" || ! lan_addr="$(quad "${LAN_SUBNET%/*}")" ||
     ((admin_bits > 32 || admin_bits <= lan_bits || (admin_addr ^ lan_addr) >> (32 - lan_bits) != 0)); then
    echo "TRUSTED_ADMIN_NARROW=1 narrows SSH and wg-easy's API to ADMIN_SUBNET '${TRUSTED_ADMIN_LAN}', which is not a range inside LAN_SUBNET ${LAN_SUBNET}." >&2
    echo "Correct ADMIN_SUBNET ('make validate' checks it) or clear TRUSTED_ADMIN_NARROW, and retry." >&2
    exit 1
  fi
fi

# input drops the VMs from sshd and wg-easy's API by address. nft loads
# 192.168.0.022 as 192.168.0.18, and resolves a name, so a typo would drop
# another host, perhaps the one administering this Pi, and keep the VM in.
# A VM whose address is empty is not there yet (docs/08-proxmox.md §13):
# render.sh leaves it out of vm_hosts, and nothing here names it.
for vm in VM_MEDIA_HOST VM_APPS_HOST VM_PERSONAL_HOST VM_RENOVATE_HOST; do
  [[ -n "${!vm:-}" ]] || continue
  if ! quad "${!vm}" >/dev/null; then
    echo "${vm} '${!vm:-}' is not a dotted quad, so the drop that keeps that VM from SSH and wg-easy's API would fall on another host." >&2
    echo "Correct ${vm} ('make validate' checks it) and retry." >&2
    exit 1
  fi
done

# iot.nft drops IOT_SUBNET from everything this Pi forwards but AdGuard, by
# that range, which nft reads with a leading zero as octal. A range that
# overlaps the LAN would drop the LAN's own traffic to Traefik, Squid and the
# DMZ along with it.
if [[ -n "${IOT_SUBNET:-}" ]]; then
  iot_len="${IOT_SUBNET#*/}" lan_len="${LAN_SUBNET#*/}"
  if [[ "${IOT_SUBNET}" != */* || ! "${iot_len}" =~ ^(0|[1-9][0-9]?)$ || ! "${lan_len}" =~ ^(0|[1-9][0-9]?)$ ]] ||
     ! iot_net="$(quad "${IOT_SUBNET%/*}")" || ! lan_net="$(quad "${LAN_SUBNET%/*}")" || ((iot_len > 32)); then
    echo "IOT_SUBNET '${IOT_SUBNET}' is not a dotted-quad network, so the drop that confines the IoT network would fall on another range." >&2
    echo "Correct IOT_SUBNET ('make validate' checks it) and retry." >&2
    exit 1
  fi
  shorter=$((iot_len < lan_len ? iot_len : lan_len))
  if ((shorter == 0 || ((iot_net ^ lan_net) >> (32 - shorter)) == 0)); then
    echo "IOT_SUBNET ${IOT_SUBNET} overlaps LAN_SUBNET ${LAN_SUBNET}, so its drop would take the LAN's own traffic to Traefik, Squid and the DMZ." >&2
    echo "Correct IOT_SUBNET ('make validate' checks it) and retry." >&2
    exit 1
  fi
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT
render_trees "${ROOT}" "${STAGE}" nftables network >/dev/null

# standby.nft renders only while failover is configured, iot.nft only while
# IOT_SUBNET is set and geo.nft only while GEO_ALLOW is. Each fills chains
# gateway.nft declares empty. Loaded as one file, none is ever live without
# the others, and /etc/nftables.conf holds exactly what was loaded. Checked
# before anything is touched, so a candidate nft rejects never needs a revert.
CANDIDATE="${STAGE}/candidate.nft"
cat "${STAGE}/nftables/gateway.nft" >"${CANDIDATE}"
for part in standby iot geo; do
  if [[ -f "${STAGE}/nftables/${part}.nft" ]]; then
    cat "${STAGE}/nftables/${part}.nft" >>"${CANDIDATE}"
  fi
done
nft -c -f "${CANDIDATE}"

if [[ "${1:-}" == --check ]]; then
  rc=0
  same_file "${CANDIDATE}" /etc/nftables.conf || rc=1
  for unit in "${STAGE}"/network/*; do
    same_file "${unit}" "/etc/systemd/network/${unit##*/}" || rc=1
  done
  same_file "${ROOT}/config/static/nftables/gateway-stop.nft" /etc/nftables-gateway-stop.nft || rc=1
  same_file "${ROOT}/config/static/nftables/nftables.service.d/gateway.conf" \
    /etc/systemd/system/nftables.service.d/gateway.conf || rc=1
  own_nftables "nft -f /etc/nftables-gateway-stop.nft" || rc=1
  # geo-allow.sh fills geo_allow once the ruleset is loaded.
  same_table "${CANDIDATE}" inet gateway geo_allow || rc=1
  same_table "${CANDIDATE}" ip gateway_nat || rc=1
  ((rc)) || echo "every rule of the firewall, as loaded and as the next boot loads it, and the network units are as .env gives them"
  exit "${rc}"
fi

# Another host already answering at PI_LAN_IP would share it with this Pi once
# the switch is made, and the check of the gateway below cannot see that. The
# neighbour entry is flushed first, so only an answer given now counts.
if ! grep -q . < <(ip -4 -o addr show dev "${LAN_IF}" to "${PI_LAN_IP}/32" 2>/dev/null); then
  ip neigh flush to "${PI_LAN_IP}" dev "${LAN_IF}" >/dev/null 2>&1 || true
  holder=""
  for _ in 1 2 3; do
    ping -c 1 -W 1 -I "${LAN_IF}" "${PI_LAN_IP}" >/dev/null 2>&1 || true
    holder="$(ip -4 neigh show "${PI_LAN_IP}" dev "${LAN_IF}" 2>/dev/null |
                awk '{for (i = 1; i < NF; i++) if ($i == "lladdr") print $(i + 1)}')"
    [[ -z "${holder}" ]] || break
  done
  if [[ -n "${holder}" ]]; then
    echo "Another host already answers at PI_LAN_IP ${PI_LAN_IP} on ${LAN_IF}, from MAC ${holder}," >&2
    echo "so the switch would put two hosts on one address. Move that host, which the router's" >&2
    echo "client list names by its MAC, or set PI_LAN_IP to a free address and reserve it on the" >&2
    echo "router, then retry. Nothing was changed." >&2
    exit 1
  fi
fi

# The switch leaves LAN_IF holding PI_LAN_IP and keepalived's DNS_VIP alone. A
# terminal that reached this Pi at any other address freezes with the prompts
# in it, and the step reverts unanswered. Under tmux or screen the run outlives
# that terminal and is answered from a login to PI_LAN_IP. sudo drops the
# login's SSH_CONNECTION and the multiplexer's TMUX or STY, so they are read
# from this run's ancestry.
SESSION_ADDR=""
MULTIPLEXER=""
pid=$$
while [[ "${pid}" =~ ^[0-9]+$ ]] && ((pid > 1)); do
  environ="$(tr '\0' '\n' 2>/dev/null <"/proc/${pid}/environ" || true)"
  if [[ -z "${SESSION_ADDR}" ]]; then
    SESSION_ADDR="$(sed -n 's/^SSH_CONNECTION=[^ ]* [^ ]* \([^ ]*\) .*/\1/p' <<<"${environ}")"
  fi
  if [[ -z "${MULTIPLEXER}" ]]; then
    if grep -q '^TMUX=' <<<"${environ}"; then
      MULTIPLEXER=tmux
    elif grep -q '^STY=' <<<"${environ}"; then
      MULTIPLEXER=screen
    fi
  fi
  pid="$(awk '/^PPid:/ { print $2 }' "/proc/${pid}/status" 2>/dev/null || true)"
done
SESSION_GOES=0
if [[ -n "${SESSION_ADDR}" && "${SESSION_ADDR}" != "${PI_LAN_IP}" && "${SESSION_ADDR}" != "${DNS_VIP:-}" ]] &&
   grep -q . < <(ip -4 -o addr show dev "${LAN_IF}" to "${SESSION_ADDR}/32" 2>/dev/null); then
  SESSION_GOES=1
fi
ATTACH="tmux attach"
[[ "${MULTIPLEXER}" == screen ]] && ATTACH="screen -r"
if ((SESSION_GOES)) && [[ -z "${MULTIPLEXER}" ]]; then
  echo "This terminal reached the Pi at ${SESSION_ADDR}, which the switch to static ${PI_LAN_IP}" >&2
  echo "removes. It would freeze with the prompts in it, and the step would revert unanswered." >&2
  echo "Run it inside tmux (sudo apt install tmux, then tmux new -s fw) or from the Pi's own" >&2
  echo "console. Nothing was changed." >&2
  exit 1
fi

# An established session survives the reload, so the auto-revert cannot catch
# a trusted_admin that shuts out the next login. nft lists the candidate's set
# from a network namespace of its own, gone with the command, so it compares
# exactly with the loaded one. A set it cannot list counts as changed.
ADMIN_BEFORE="$(nft list set inet gateway trusted_admin 2>/dev/null || true)"
ADMIN_CHANGED=0
ADMIN_CHANGES="changes"
if ! ADMIN_AFTER="$(unshare --net sh -c 'nft -f "$1" && nft list set inet gateway trusted_admin' \
                      sh "${CANDIDATE}" 2>"${STAGE}/compare.err")" || [[ -z "${ADMIN_AFTER}" ]]; then
  echo "trusted_admin could not be compared with the loaded set, so it is treated as changed:" >&2
  sed 's/^/  /' "${STAGE}/compare.err" >&2
  ADMIN_CHANGED=1
  ADMIN_CHANGES="may change"
elif [[ "${ADMIN_AFTER}" != "${ADMIN_BEFORE}" ]]; then
  ADMIN_CHANGED=1
fi
if [[ "${TRUSTED_ADMIN_NARROW:-}" == 1 ]]; then
  FRESH_RANGE="${ADMIN_SUBNET}"
else
  FRESH_RANGE="${LAN_SUBNET}"
fi

echo "Current addressing on ${LAN_IF}:"
ip -4 addr show "${LAN_IF}" | sed 's/^/  /'
cat <<WARN

This will switch ${LAN_IF} to static ${PI_LAN_IP}/24 via ${ROUTER_IP},
create VLAN ${DMZ_VLAN_ID} as ${DMZ_IF} (${DMZ_PI_IP}/24), and load a
default-drop input and forward policy.

The ruleset auto-reverts after 120 seconds unless confirmed, so a mistake
locks you out only temporarily.
WARN
if [[ ${ADMIN_CHANGED} -eq 1 ]]; then
  cat <<WARN

******************************************************************************
  This ${ADMIN_CHANGES} trusted_admin, the addresses sshd and wg-easy's API on
  51821 admit, to ${TRUSTED_ADMIN_LAN} alone: no WireGuard peer reaches either.
  This session survives the reload whatever the set says, so the auto-revert
  CANNOT catch a lockout that appears only at the next login. Before typing
  'keep', log in afresh over SSH from ${FRESH_RANGE}, and answer the prompt for it.
******************************************************************************
WARN
fi
if ((SESSION_GOES)); then
  cat <<WARN

This terminal reached the Pi at ${SESSION_ADDR}, which the switch removes, so it
freezes once you answer y and shows nothing more. The run carries on inside
${MULTIPLEXER}. Within two minutes of the freeze, in another terminal on a
computer in ${FRESH_RANGE}:

  ssh ${SUDO_USER:+${SUDO_USER}@}${PI_LAN_IP}
  ${ATTACH}

then answer the prompts there.
WARN
fi
read -r -p "Proceed? [y/N] " reply
[[ "${reply}" == "y" || "${reply}" == "Y" ]] || { echo "Aborted."; exit 1; }

# Snapshot BEFORE touching anything. The auto-revert used to cover only the
# ruleset, but switching ${LAN_IF} from DHCP to static is the likelier way to
# lose the box, and enabling systemd-networkd can drop the link on its own.
BACKUP="$(mktemp -d)"

# Only the gateway's own two tables are taken, and only they are put back. The
# whole ruleset, flushed and reloaded, also carried the engine's own tables,
# Docker's iptables-nft ones re-encoded so that iptables-nft could no longer
# find its own rules, netavark's as stale as the snapshot, and the bouncer's
# ban sets, which came back as they were at
# the snapshot: bans made in the window vanished and lifted ones returned
# (AGENTS.md §5). Each table is created before it is deleted, so a table that
# did not exist before comes back as not existing.
ROLLBACK="${BACKUP}/gateway-rollback.nft"
tables="$(nft list tables)"
{
  for t in "inet gateway" "ip gateway_nat"; do
    printf 'table %s\ndelete table %s\n' "${t}" "${t}"
  done
  for t in "inet gateway" "ip gateway_nat"; do
    if grep -qxF "table ${t}" <<<"${tables}"; then
      # shellcheck disable=SC2086  # family and name are two words
      nft list table ${t}
    fi
  done
} >"${ROLLBACK}"
# What nft lists has to load again, or a revert would leave the candidate in
# place. Found out now, while nothing has changed.
if ! nft -c -f "${ROLLBACK}"; then
  echo "The gateway's loaded tables do not load again as nft lists them, so a revert could" >&2
  echo "not put them back. Nothing was changed, and ${ROLLBACK} holds the listing." >&2
  exit 1
fi

# networkd never deletes a netdev, nor an address or route it added, when it
# stops or its files go, so the revert takes down by hand what this run's units
# bring up and was not there before: the DMZ's VLAN link, PI_LAN_IP, DMZ_PI_IP
# and the default route via ROUTER_IP. Named exactly, so nothing keepalived, a
# DHCP client or anyone else adds in the window is touched: DNS_VIP above all.
addresses() {  # DEV
  ip -4 -o addr show dev "$1" 2>/dev/null | awk '{print $4}' || true
}
gateway_routes() {  # networkd's, with the flags ip prints but will not take back
  ip -4 route show table main dev "${LAN_IF}" 2>/dev/null |
    awk -v gw="${ROUTER_IP}" '
      $1 == "default" && $2 == "via" && $3 == gw && / proto static( |$)/ {
        r = ""
        for (i = 1; i <= NF; i++)
          if ($i !~ /^(linkdown|dead|pervasive|offload|trap|rt_offload|rt_trap|rt_offload_failed)$/)
            r = r (r == "" ? "" : " ") $i
        print r
      }' || true
}
DMZ_EXISTED=0
ip link show dev "${DMZ_IF}" >/dev/null 2>&1 && DMZ_EXISTED=1
LAN_ADDRS="$(addresses "${LAN_IF}")"
DMZ_ADDRS="$(addresses "${DMZ_IF}")"
GW_ROUTES="$(gateway_routes)"

# The revert removes the units before it puts these copies back, so a copy that
# failed stops the run here.
mkdir -p "${BACKUP}/network"
if ! cp -a /etc/systemd/network/. "${BACKUP}/network/"; then
  rm -rf "${BACKUP}"
  echo "The units in /etc/systemd/network could not be copied to ${BACKUP%/*}, so a revert" >&2
  echo "could not put them back. Nothing was changed. Correct what cp names above and retry." >&2
  exit 1
fi
NETWORKD_WAS_ENABLED=0
systemctl is-enabled --quiet systemd-networkd 2>/dev/null && NETWORKD_WAS_ENABLED=1
# Starting networkd starts its sockets too, and a netlink event on one starts
# networkd again. disable --now stops the service alone, so the revert stops
# the sockets this run started with it.
networkd_sockets() {
  systemctl list-units --type=socket --state=active --plain --no-legend 'systemd-networkd*.socket' \
    2>/dev/null | awk '{print $1}' || true
}
NETWORKD_SOCKETS="$(networkd_sockets)"

# Raspberry Pi OS runs NetworkManager. Left managing ${LAN_IF} beside networkd,
# the two fight over its addresses, and NetworkManager's reapply deletes any
# address it did not add: DNS_VIP among them. It is told to leave both
# interfaces alone, inside the same revert as everything else.
NM_CONF=/etc/NetworkManager/conf.d/90-gateway-unmanaged.conf
NM_PRESENT=0
[[ -d /etc/NetworkManager ]] && NM_PRESENT=1
NM_HAD_CONF=0
if [[ -f "${NM_CONF}" ]]; then
  cp -a "${NM_CONF}" "${BACKUP}/nm-unmanaged.conf"
  NM_HAD_CONF=1
fi

undo_address() {  # DEV ADDRESS ADDRESSES-BEFORE
  grep -qxF "$2" <<<"$3" && return 0
  grep -qxF "$2" <<<"$(addresses "$1")" || return 0
  ip addr del "$2" dev "$1" || failed+=("removing $2 from $1")
}

revert() {
  # Never let the revert re-enter itself, and ignore rather than reset: a
  # second Ctrl-C or hang-up must not cut it short.
  trap - ERR
  trap '' INT TERM HUP PIPE
  # Every step is attempted: the terminal may already be gone, and a failed
  # echo must not end the revert half way. Each failure is named at the end.
  set +e
  failed=()
  echo
  echo "Reverting."
  # A DMZ link this run created goes first, so it is never up while the
  # candidate's policy is gone and the old one, on a first run none, is back.
  if [[ "${DMZ_EXISTED}" -eq 0 ]] && ip link show dev "${DMZ_IF}" >/dev/null 2>&1; then
    ip link delete dev "${DMZ_IF}" || failed+=("deleting ${DMZ_IF}, which this run created")
  fi
  # One transaction, so a failure leaves the candidate loaded rather than none.
  nft -f "${ROLLBACK}" ||
    failed+=("restoring the gateway's nftables tables: the candidate ruleset is still loaded")

  rm -f /etc/systemd/network/*.netdev /etc/systemd/network/*.network
  cp -a "${BACKUP}/network/." /etc/systemd/network/ ||
    failed+=("restoring the units in /etc/systemd/network")
  if [[ "${NM_PRESENT}" -eq 1 ]]; then
    if [[ "${NM_HAD_CONF}" -eq 1 ]]; then
      cp -a "${BACKUP}/nm-unmanaged.conf" "${NM_CONF}" || failed+=("restoring ${NM_CONF}")
    else
      rm -f "${NM_CONF}"
    fi
    if systemctl is-active --quiet NetworkManager; then
      systemctl reload NetworkManager || failed+=("reloading NetworkManager")
    fi
  fi
  if [[ "${NETWORKD_WAS_ENABLED}" -eq 1 ]]; then
    systemctl restart systemd-networkd || failed+=("restarting systemd-networkd")
  else
    started=()
    while IFS= read -r socket; do
      [[ -n "${socket}" ]] && ! grep -qxF "${socket}" <<<"${NETWORKD_SOCKETS}" && started+=("${socket}")
    done <<<"$(networkd_sockets)"
    systemctl stop "${started[@]}" systemd-networkd.service || failed+=("stopping systemd-networkd")
    systemctl disable systemd-networkd || failed+=("disabling systemd-networkd")
  fi

  if [[ "${DMZ_EXISTED}" -eq 1 ]]; then
    undo_address "${DMZ_IF}" "${DMZ_PI_IP}/24" "${DMZ_ADDRS}"
  fi
  undo_address "${LAN_IF}" "${PI_LAN_IP}/24" "${LAN_ADDRS}"
  while IFS= read -r route; do
    [[ -n "${route}" ]] || continue
    grep -qxF "${route}" <<<"${GW_ROUTES}" && continue
    # shellcheck disable=SC2086  # a route is a list of words
    ip route del ${route} dev "${LAN_IF}" table main ||
      failed+=("removing the route '${route}' from ${LAN_IF}")
  done <<<"$(gateway_routes)"

  if [[ ${#failed[@]} -eq 0 ]]; then
    rm -rf "${BACKUP}"
    echo "The gateway's tables, the network units, systemd-networkd and what this run"
    echo "brought up on ${LAN_IF} and ${DMZ_IF} are back as they were."
  else
    echo "The revert did NOT finish. These steps failed:"
    printf '  - %s\n' "${failed[@]}"
    echo "The previous units and the gateway's tables as they were are kept in ${BACKUP}."
  fi
  echo "Review .env (particularly LAN_IF, PI_LAN_IP and ROUTER_IP) and retry."
}

# From here on, ANY failure or interruption reverts. Previously revert() was
# reachable only if the operator declined at the prompt, so a failing nft load
# (or a Ctrl-C) left the addressing switched with no ruleset at all. HUP too:
# the address change is the likeliest thing to drop the SSH session running
# this, and a hang-up must put the box back, not leave the change half-made.
trap 'revert; exit 1' ERR INT TERM HUP

# Written whenever NetworkManager is installed, so it is covered if re-enabled
# later. Reloaded only when running, since reloading a stopped one fails and
# would revert everything.
if [[ "${NM_PRESENT}" -eq 1 ]]; then
  mkdir -p /etc/NetworkManager/conf.d
  printf '[keyfile]\nunmanaged-devices=interface-name:%s;interface-name:%s\n' \
    "${LAN_IF}" "${DMZ_IF}" >"${NM_CONF}"
  if systemctl is-active --quiet NetworkManager; then
    systemctl reload NetworkManager
  fi
fi

for unit in "${STAGE}"/network/*; do
  install -m 0644 "${unit}" "/etc/systemd/network/$(basename "${unit}")"
done
systemctl enable --now systemd-networkd
# enable --now leaves an already-running networkd on the old files. Reload
# applies changed ones (KeepConfiguration among them) inside the 120 s window.
networkctl reload

nft -f "${CANDIDATE}"

# SSH from the LAN survives a wrong gateway, so the check asked of the operator
# below cannot see one: the Pi still answers, 'keep' is typed, and it has lost
# everything beyond the LAN. DNS and image pulls with it. Proved here instead:
# networkd has installed the default route via ROUTER_IP, and the router
# answers ARP there. ping only provokes the ARP. A router that ignores echo
# requests still passes.
gateway_answers() {
  local _ via
  for _ in $(seq 1 20); do
    via="$(ip -4 route show default dev "${LAN_IF}" |
             awk '{for (i = 1; i < NF; i++) if ($i == "via") print $(i + 1)}')"
    if grep -qxF "${ROUTER_IP}" <<<"${via}"; then
      ping -c 1 -W 1 -I "${LAN_IF}" "${ROUTER_IP}" >/dev/null 2>&1 || true
      [[ "$(ip -4 neigh show "${ROUTER_IP}" dev "${LAN_IF}")" == *" lladdr "* ]] && return 0
    fi
    sleep 1
  done
  return 1
}
if ! gateway_answers; then
  echo "No default route via ${ROUTER_IP} on ${LAN_IF}, or nothing answers there. Keeping" >&2
  echo "this would leave the Pi reachable from the LAN and cut off from everything past it." >&2
  trap - ERR INT TERM HUP
  revert
  exit 1
fi

# One 120-second window for both prompts: the candidate is never left loaded
# longer waiting for an answer.
deadline=$((SECONDS + 120))
echo
echo "Ruleset and addressing applied, and ${ROUTER_IP} answers as the gateway."
echo "The 120 seconds have started. In another terminal, on a computer in ${FRESH_RANGE}:"
echo
if ((SESSION_GOES)); then
  echo "  ssh ${SUDO_USER:+${SUDO_USER}@}${PI_LAN_IP}"
  echo "  ${ATTACH}"
  where="there, in this run"
else
  echo "  ssh ${SUDO_USER:+${SUDO_USER}@}${PI_LAN_IP} true"
  where="here"
fi
echo
if [[ ${ADMIN_CHANGED} -eq 1 ]]; then
  echo "The ruleset ${ADMIN_CHANGES} trusted_admin, so this session proves nothing about the next"
  echo "login. If that one logs in, answer y ${where}, then type keep. Anything else, or no"
  echo "answer, reverts."
  if ! read -r -t 120 -p "Logged in afresh over SSH from ${FRESH_RANGE}? [y/N] " fresh ||
     [[ "${fresh}" != "y" && "${fresh}" != "Y" ]]; then
    trap - ERR INT TERM HUP
    revert
    exit 1
  fi
else
  echo "If that logs in, type keep ${where}. Anything else, or no answer, reverts."
fi
left=$((deadline - SECONDS))
if ((left > 0)) && read -r -t "${left}" -p "Type 'keep' within ${left}s to make it permanent: " answer &&
   [[ "${answer}" == "keep" ]]; then
  trap - ERR INT TERM HUP
  install -m 0644 "${CANDIDATE}" /etc/nftables.conf
  # Debian's unit stops by flushing the whole ruleset, and its package
  # try-restarts the unit on every upgrade. The drop-in stops it on the
  # gateway's own tables, the only ones /etc/nftables.conf puts back.
  install -m 0644 "${ROOT}/config/static/nftables/gateway-stop.nft" /etc/nftables-gateway-stop.nft
  install -D -m 0644 "${ROOT}/config/static/nftables/nftables.service.d/gateway.conf" \
    /etc/systemd/system/nftables.service.d/gateway.conf
  systemctl daemon-reload
  systemctl enable nftables
  rm -rf "${BACKUP}"
  echo "Ruleset persisted to /etc/nftables.conf, and nftables.service stops on it alone."
  echo "Network units kept."
  # The load declared geo_allow as every address again. A list that cannot be
  # put back leaves WireGuard as it was, which is no reason to undo the rest.
  if [[ -n "${GEO_ALLOW:-}" ]]; then
    "${ROOT}/scripts/geo-allow.sh" --cached ||
      echo "WARNING: geo_allow admits every country until sudo ./scripts/geo-allow.sh succeeds." >&2
  fi
else
  trap - ERR INT TERM HUP
  revert
  exit 1
fi
