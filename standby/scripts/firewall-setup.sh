#!/usr/bin/env bash
# Gives ${LAN_IF} its static address under systemd-networkd and loads
# standby.nft: default-drop input and forward, admitting VRRP from the gateway,
# DNS from the LAN and any IoT or work network, the gateway's sync on :3443 and
# SSH from the admin range.
# setup.sh runs it before the stack, so AdGuard's unauthenticated setup wizard
# is never reachable from the LAN.
#
# Everything it changes auto-reverts after 120 seconds unless confirmed, as the
# gateway's dmz-setup.sh does, with one difference that matters. The snapshot
# and the revert cover `table inet standby` alone, never the whole ruleset:
# netavark's rules live beside it, in table inet netavark, which Podman writes
# as each container starts, and a flush would take its DNAT and masquerade
# with it.
#
# --check changes nothing and asks nothing. It exits 0 where the host has all of
# it as .env and this checkout give it, and otherwise says what differs and
# exits 1. setup.sh asks it whether there is anything to apply, and smoke.sh
# whether this host would filter a takeover as the repository says.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/dns-clients.sh
source "${ROOT}/scripts/dns-clients.sh"
# shellcheck source=../tools/in-force.sh
source "${STACK_TOOLS}/in-force.sh"

require_root
load_env "${ROOT}/.env"

for var in LAN_IF STANDBY_LAN_IP ROUTER_IP PI_LAN_IP LAN_SUBNET ADMIN_SUBNET; do
  [[ -n "${!var:-}" ]] || { echo "${var} is unset in .env." >&2; exit 1; }
done
command -v nft >/dev/null || { echo "nft is missing: make packages installs it." >&2; exit 1; }
command -v networkctl >/dev/null ||
  { echo "networkctl is missing. systemd-networkd is needed for the static address." >&2; exit 1; }
ip link show dev "${LAN_IF}" >/dev/null 2>&1 ||
  { echo "There is no interface ${LAN_IF}: set LAN_IF in .env (ip -br link)." >&2; exit 1; }
dns_clients || { echo "Correct IOT_SUBNET or WORK_SUBNET ('make validate' checks them) and retry." >&2; exit 1; }

# Everything it installs, made before anything changes.
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT
render_trees "${ROOT}" "${STAGE}" nftables network >/dev/null
[[ -s "${STAGE}/nftables/standby.nft" && -s "${STAGE}/network/12-lan.network" ]] ||
  { echo "The nftables or network template rendered nothing." >&2; exit 1; }
# A ruleset nft rejects is a mistake in .env, found before anything changes
# rather than inside the revert window.
nft -c -f "${STAGE}/nftables/standby.nft"

# Raspberry Pi OS runs NetworkManager. Left managing ${LAN_IF} beside networkd,
# the two fight over its addresses, and NetworkManager's reapply deletes any
# address it did not add: DNS_VIP among them.
NM_CONF=/etc/NetworkManager/conf.d/90-standby-unmanaged.conf
NM_PRESENT=0
[[ -d /etc/NetworkManager ]] && NM_PRESENT=1
printf '[keyfile]\nunmanaged-devices=interface-name:%s\n' "${LAN_IF}" >"${STAGE}/nm.conf"

# cloud-init turns the imager's network-config into netplan, and netplan into
# a NetworkManager profile, at every boot. This file stops the regeneration.
CLOUD_CONF=/etc/cloud/cloud.cfg.d/99-standby-network.cfg
CLOUD_PRESENT=0
[[ -d /etc/cloud/cloud.cfg.d ]] && CLOUD_PRESENT=1
printf 'network: {config: disabled}\n' >"${STAGE}/cloud.cfg"

# Debian's unit stops by flushing the whole ruleset, so `systemctl restart
# nftables` would remove netavark's rules with no error. Stopping it removes
# this table instead.
STOP_CONF=/etc/systemd/system/nftables.service.d/60-standby.conf
cat >"${STAGE}/stop.conf" <<'DROPIN'
# Written by scripts/firewall-setup.sh. Podman's netavark owns the rest of the
# ruleset.
[Service]
ExecStop=
ExecStop=-/usr/sbin/nft delete table inet standby
DROPIN

# networkd's own address has an infinite lifetime. One still left from a DHCP
# lease does not.
static_address() {
  grep -q 'valid_lft forever' < <(ip -4 -o addr show dev "${LAN_IF}" to "${STANDBY_LAN_IP}/32" 2>/dev/null)
}

if [[ "${1:-}" == --check ]]; then
  rc=0
  same_file "${STAGE}/nftables/standby.nft" /etc/nftables.conf || rc=1
  for unit in "${STAGE}"/network/*; do
    same_file "${unit}" "/etc/systemd/network/${unit##*/}" || rc=1
  done
  ((NM_PRESENT == 0)) || same_file "${STAGE}/nm.conf" "${NM_CONF}" || rc=1
  ((CLOUD_PRESENT == 0)) || same_file "${STAGE}/cloud.cfg" "${CLOUD_CONF}" || rc=1
  same_file "${STAGE}/stop.conf" "${STOP_CONF}" || rc=1
  own_nftables "nft delete table inet standby" || rc=1
  static_address || { echo "${LAN_IF} does not hold ${STANDBY_LAN_IP} as networkd's own, static address."; rc=1; }
  same_table "${STAGE}/nftables/standby.nft" inet standby || rc=1
  ((rc)) || echo "every rule of the firewall, as loaded and as the next boot loads it, and ${LAN_IF}'s static address are as .env gives them"
  exit "${rc}"
fi

# Another host already answering at STANDBY_LAN_IP would share it with this one
# once the switch is made. The neighbour entry is flushed first, so only an
# answer given now counts.
if ! grep -q . < <(ip -4 -o addr show dev "${LAN_IF}" to "${STANDBY_LAN_IP}/32" 2>/dev/null); then
  ip neigh flush to "${STANDBY_LAN_IP}" dev "${LAN_IF}" >/dev/null 2>&1 || true
  holder=""
  for _ in 1 2 3; do
    ping -c 1 -W 1 -I "${LAN_IF}" "${STANDBY_LAN_IP}" >/dev/null 2>&1 || true
    holder="$(ip -4 neigh show "${STANDBY_LAN_IP}" dev "${LAN_IF}" 2>/dev/null |
                awk '{for (i = 1; i < NF; i++) if ($i == "lladdr") print $(i + 1)}')"
    [[ -z "${holder}" ]] || break
  done
  if [[ -n "${holder}" ]]; then
    echo "Another host already answers at STANDBY_LAN_IP ${STANDBY_LAN_IP} on ${LAN_IF}, from MAC ${holder}," >&2
    echo "so the switch would put two hosts on one address. Move that host, which the router's" >&2
    echo "client list names by its MAC, or set STANDBY_LAN_IP to a free address and reserve it" >&2
    echo "on the router, then retry. Nothing was changed." >&2
    exit 1
  fi
fi

# The switch leaves LAN_IF holding STANDBY_LAN_IP and keepalived's DNS_VIP
# alone. A terminal that reached this host at any other address freezes with
# the prompt in it, and the step reverts unanswered. Under tmux or screen the
# run outlives that terminal and is answered from a login to STANDBY_LAN_IP.
# sudo drops the login's SSH_CONNECTION and the multiplexer's TMUX or STY, so
# they are read from this run's ancestry.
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
if [[ -n "${SESSION_ADDR}" && "${SESSION_ADDR}" != "${STANDBY_LAN_IP}" && "${SESSION_ADDR}" != "${DNS_VIP:-}" ]] &&
   grep -q . < <(ip -4 -o addr show dev "${LAN_IF}" to "${SESSION_ADDR}/32" 2>/dev/null); then
  SESSION_GOES=1
fi
ATTACH="tmux attach"
[[ "${MULTIPLEXER}" == screen ]] && ATTACH="screen -r"
if ((SESSION_GOES)) && [[ -z "${MULTIPLEXER}" ]]; then
  echo "This terminal reached the standby at ${SESSION_ADDR}, which the switch to static" >&2
  echo "${STANDBY_LAN_IP} removes. It would freeze with the prompt in it, and the step would" >&2
  echo "revert unanswered. Run it inside tmux (sudo apt install tmux, then tmux new -s fw) or" >&2
  echo "from the standby's own console. Nothing was changed." >&2
  exit 1
fi

echo "Current addressing on ${LAN_IF}:"
ip -4 addr show "${LAN_IF}" | sed 's/^/  /'
cat <<WARN

This will switch ${LAN_IF} to static ${STANDBY_LAN_IP}/24 via ${ROUTER_IP} under
systemd-networkd, take it away from NetworkManager and cloud-init, and load a
default-drop input and forward policy as table inet standby. Podman's own
table, inet netavark, is not touched.

Everything auto-reverts after 120 seconds unless confirmed, so a mistake locks
you out only temporarily.
WARN
if ((SESSION_GOES)); then
  cat <<WARN

This terminal reached the standby at ${SESSION_ADDR}, which the switch removes,
so it freezes once you answer y and shows nothing more. The run carries on
inside ${MULTIPLEXER}. Within two minutes of the freeze, in another terminal on
a computer in ${ADMIN_SUBNET}:

  ssh ${SUDO_USER:+${SUDO_USER}@}${STANDBY_LAN_IP}
  ${ATTACH}

then answer the prompt there.
WARN
fi
read -r -p "Proceed? [y/N] " reply
[[ "${reply}" == "y" || "${reply}" == "Y" ]] || { echo "Aborted."; exit 1; }

BACKUP="$(mktemp -d)"
trap 'rm -rf "${STAGE}" "${BACKUP}"' EXIT

# Snapshot BEFORE touching anything: this table if it exists, and every file
# that decides who owns ${LAN_IF}'s address. The snapshot is proven loadable
# now, because a revert that cannot load it would leave no filter at all.
ROLLBACK="${BACKUP}/standby-rollback.nft"
HAD_TABLE=0
if nft list table inet standby >"${BACKUP}/standby-table.nft" 2>/dev/null; then
  HAD_TABLE=1
  { echo "table inet standby"
    echo "delete table inet standby"
    cat "${BACKUP}/standby-table.nft"; } >"${ROLLBACK}"
  nft -c -f "${ROLLBACK}"
fi
mkdir -p "${BACKUP}/network"
cp -a /etc/systemd/network/. "${BACKUP}/network/" 2>/dev/null || true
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

NM_HAD_CONF=0
if [[ -f "${NM_CONF}" ]]; then
  cp -a "${NM_CONF}" "${BACKUP}/nm-unmanaged.conf"
  NM_HAD_CONF=1
fi
CLOUD_HAD_CONF=0
if [[ -f "${CLOUD_CONF}" ]]; then
  cp -a "${CLOUD_CONF}" "${BACKUP}/cloud-network.cfg"
  CLOUD_HAD_CONF=1
fi
# netplan's own files are not edited here, but they are what cloud-init's
# profile is made from, so they are part of the state a revert returns to.
NETPLAN_PRESENT=0
if [[ -d /etc/netplan ]]; then
  NETPLAN_PRESENT=1
  mkdir -p "${BACKUP}/netplan"
  cp -a /etc/netplan/. "${BACKUP}/netplan/"
fi

revert() {
  # Never re-entered, and never cut short: the signals are ignored rather than
  # reset to their defaults, so a second Ctrl-C, the second hang-up of a lost
  # SSH session or a dead terminal cannot stop it half way. Every caller exits
  # straight after it, and nft, cp and systemctl inherit the same.
  trap - ERR
  trap '' INT TERM HUP PIPE
  # Every step is attempted: the terminal may already be gone, and a failed
  # echo must not end the revert half way.
  set +e
  echo
  echo "Reverting."
  # This table only. netavark's is not ours to restore, and was never touched.
  if [[ "${HAD_TABLE}" -eq 1 ]]; then
    nft -f "${ROLLBACK}"
  else
    nft delete table inet standby 2>/dev/null
  fi

  rm -f /etc/systemd/network/*.netdev /etc/systemd/network/*.network
  cp -a "${BACKUP}/network/." /etc/systemd/network/ 2>/dev/null
  if [[ "${CLOUD_PRESENT}" -eq 1 ]]; then
    if [[ "${CLOUD_HAD_CONF}" -eq 1 ]]; then
      cp -a "${BACKUP}/cloud-network.cfg" "${CLOUD_CONF}"
    else
      rm -f "${CLOUD_CONF}"
    fi
  fi
  if [[ "${NETPLAN_PRESENT}" -eq 1 ]]; then
    find /etc/netplan -mindepth 1 -delete
    cp -a "${BACKUP}/netplan/." /etc/netplan/
  fi
  if [[ "${NM_PRESENT}" -eq 1 ]]; then
    if [[ "${NM_HAD_CONF}" -eq 1 ]]; then
      cp -a "${BACKUP}/nm-unmanaged.conf" "${NM_CONF}"
    else
      rm -f "${NM_CONF}"
    fi
    if systemctl is-active --quiet NetworkManager; then
      systemctl reload NetworkManager
    fi
  fi
  if [[ "${NETWORKD_WAS_ENABLED}" -eq 1 ]]; then
    systemctl restart systemd-networkd
  else
    started=()
    while IFS= read -r socket; do
      [[ -n "${socket}" ]] && ! grep -qxF "${socket}" <<<"${NETWORKD_SOCKETS}" && started+=("${socket}")
    done <<<"$(networkd_sockets)"
    systemctl stop "${started[@]}" systemd-networkd.service
    systemctl disable systemd-networkd
  fi

  rm -rf "${BACKUP}"
  echo "table inet standby, network units, NetworkManager, cloud-init and netplan files,"
  echo "and systemd-networkd restored to their previous state."
  echo "Review .env (particularly LAN_IF, STANDBY_LAN_IP and ROUTER_IP) and retry."
}

# From here on, ANY failure or interruption reverts: a hang-up included, since
# the likeliest way to lose the terminal is the address change itself.
trap 'revert; exit 1' ERR INT TERM HUP

# The file is written whenever NetworkManager is installed, so it already
# applies if someone starts it again. Only a running one is reloaded, and a
# reload that fails there still reverts.
if [[ "${NM_PRESENT}" -eq 1 ]]; then
  install -D -m 0644 "${STAGE}/nm.conf" "${NM_CONF}"
  if systemctl is-active --quiet NetworkManager; then
    systemctl reload NetworkManager
  fi
fi
if [[ "${CLOUD_PRESENT}" -eq 1 ]]; then
  install -m 0644 "${STAGE}/cloud.cfg" "${CLOUD_CONF}"
fi

for unit in "${STAGE}"/network/*; do
  install -m 0644 "${unit}" "/etc/systemd/network/$(basename "${unit}")"
done
systemctl enable --now systemd-networkd
# enable --now leaves an already-running networkd on the old files. Reload
# applies changed ones (KeepConfiguration among them) inside the 120 s window.
networkctl reload

# A file that lost to another .network for ${LAN_IF} (netplan renders them too)
# would leave a DHCP lease in place, so this waits for the static address and
# route rather than trusting the reload.
applied=0
for _ in $(seq 1 20); do
  if static_address &&
     ip -4 route show default dev "${LAN_IF}" 2>/dev/null |
       awk -v r="${ROUTER_IP}" '$2 == "via" && $3 == r { found = 1 } END { exit !found }'; then
    applied=1
    break
  fi
  sleep 1
done
if [[ "${applied}" -ne 1 ]]; then
  echo "${LAN_IF} did not take static ${STANDBY_LAN_IP}/24 via ${ROUTER_IP} within 20 seconds:" >&2
  networkctl status "${LAN_IF}" --no-pager 2>&1 | sed 's/^/  /' >&2
  revert
  exit 1
fi

CANDIDATE=/run/standby.nft
install -m 0600 "${STAGE}/nftables/standby.nft" "${CANDIDATE}"
nft -c -f "${CANDIDATE}"
nft -f "${CANDIDATE}"

echo
echo "Ruleset and addressing applied. The 120 seconds have started. In another"
echo "terminal, on a computer in ${ADMIN_SUBNET}:"
echo
if ((SESSION_GOES)); then
  echo "  ssh ${SUDO_USER:+${SUDO_USER}@}${STANDBY_LAN_IP}"
  echo "  ${ATTACH}"
  where="there, in this run"
else
  echo "  ssh ${SUDO_USER:+${SUDO_USER}@}${STANDBY_LAN_IP} true"
  where="here"
fi
echo
echo "If that logs in, and this host still reaches the internet, type keep ${where}."
echo "Anything else, or no answer, reverts."
if read -r -t 120 -p "Type 'keep' within 120s to make it permanent: " answer &&
   [[ "${answer}" == "keep" ]]; then
  trap - ERR INT TERM HUP
  # This table's definition and nothing else: no `flush ruleset`, which is
  # Debian's stock first line, so loading it at boot or on reload never
  # touches netavark's table.
  install -m 0644 "${CANDIDATE}" /etc/nftables.conf
  install -D -m 0644 "${STAGE}/stop.conf" "${STOP_CONF}"
  systemctl daemon-reload
  systemctl enable nftables
  rm -f "${CANDIDATE}"
  rm -rf "${BACKUP}"
  echo "Ruleset persisted to /etc/nftables.conf. Network units kept."
else
  trap - ERR INT TERM HUP
  revert
  rm -f "${CANDIDATE}"
  exit 1
fi

cat <<VERIFY

Verify:
  ip -4 addr show dev ${LAN_IF}          ${STANDBY_LAN_IP}/24, valid_lft forever
  networkctl status ${LAN_IF}            Network File: /etc/systemd/network/12-lan.network
  nmcli device status                    ${LAN_IF} unmanaged
  nft list chain inet standby input      the VRRP accept from ${PI_LAN_IP} first
  nft list set inet standby dns_clients  ${DNS_CLIENTS}
  nft list tables                        inet netavark beside inet standby, once the stack runs
VERIFY
