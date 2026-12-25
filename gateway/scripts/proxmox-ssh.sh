#!/usr/bin/env bash
# Runs scripts/proxmox-host.sh on the Proxmox host from the Pi's checkout,
# whose .env names the host and holds ALERT_URL (docs/08-proxmox.md §6):
#
#   make proxmox-host [CHECK=1] [ARGS='<proxmox-host.sh's options>']
#   make proxmox-host REBOOT=1
#   scripts/proxmox-ssh.sh [<proxmox-host.sh's options>]
#   scripts/proxmox-ssh.sh --reboot
#
# The script travels to root over SSH, on stdin, with ALERT_URL and FROM_PI=1
# ahead of it, so neither machine's process list shows the URL. Each argument is
# split at its spaces into the script's options. Unless they name their own, the
# host's resolvers and firewall follow .env: --dns the gateway's address,
# DNS_VIP with failover on, and --firewall ADMIN_SUBNET and this Pi
# (docs/08-proxmox.md §5 and §8). Run over SSH from a LAN address outside
# ADMIN_SUBNET, the machine the firewall would refuse, it asks first on a
# terminal, and without one leaves the firewall as it is. After a run, the ssh
# of the account that ran this takes the host's post-quantum host key, ML-DSA-44
# with Ed25519, and no other: the key the run printed, over a session
# known_hosts already vouched for, held by scripts/ssh-hold.sh. Then the host's
# own CA goes into .env as PROXMOX_CA, for Traefik to hold the host's web UI to.
# With --check, the host compares alone, and this side notes whether the account
# is held.
#
# A run that says "Restart due:", as one handing the media VM's card to
# vfio-pci does, is followed by the host's restart: asked on a terminal, done
# with PROXMOX_RESTART=yes in the environment, and passed over with no. The
# host is then waited for until it answers on a new boot, up to 15 minutes,
# and checked. --reboot restarts it so without a run.
set -euo pipefail
umask 077

[[ "${HOME:-}" == /* ]] || { echo "HOME names no directory, so this account's ssh files cannot be found." >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/ssh-hold.sh
source "${ROOT}/scripts/ssh-hold.sh"
HOLD="${HOME}/.ssh/config.d/selfhost-proxmox.conf"
BOOT_ID=/proc/sys/kernel/random/boot_id
RESTART_WAIT=900

[[ -f .env ]] || { echo "Missing ${ROOT}/.env: copy .env.example" >&2; exit 1; }
env_value() { sed -n "s/^${1}=//p" .env | tail -n 1; }
host="$(env_value PROXMOX_HOST)"
[[ -n "${host}" ]] || { echo "PROXMOX_HOST is empty in .env: set it to the host's address (docs/08-proxmox.md §1)." >&2; exit 1; }
[[ "${host}" =~ ^[A-Za-z0-9][A-Za-z0-9.:-]*$ ]] ||
  { echo "PROXMOX_HOST in .env is no address ssh can take: ${host}" >&2; exit 1; }
alert="$(env_value ALERT_URL)"

opts=()
for arg in "$@"; do
  read -ra words <<<"${arg}"
  opts+=("${words[@]}")
done
check=0 reboot=0
for o in "${opts[@]}"; do
  case "${o}" in
    --check) check=1 ;;
    --reboot) reboot=1 ;;
  esac
done
if (( reboot )) && (( ${#opts[@]} > 1 )); then
  echo "--reboot, REBOOT=1, takes no other option: it restarts the host, waits for it and checks it." >&2
  exit 2
fi

named() { local o; for o in "${opts[@]}"; do [[ "${o}" == "$1" ]] && return 0; done; return 1; }
in_net() {
  python3 -I -c 'import ipaddress, sys
sys.exit(0 if ipaddress.ip_address(sys.argv[1]) in ipaddress.ip_network(sys.argv[2], strict=False) else 1)' \
    "$1" "$2" 2>/dev/null
}

# Whether this run turns the firewall on as .env says: not from a LAN address
# outside ADMIN_SUBNET, which it would refuse, unless the operator says so.
firewall_ok() {
  local client="${SSH_CONNECTION:-}" answer=""
  client="${client%% *}"
  [[ -n "${client}" && -n "${lan}" && "${client}" != "${pi}" ]] || return 0
  in_net "${client}" "${lan}" || return 0
  in_net "${client}" "${admin}" && return 0
  echo "You reach this Pi from ${client}, outside ADMIN_SUBNET, ${admin}. With the host's firewall on, its web UI"
  echo "and SSH refuse that machine, as pve.<domain> does already. Reserve it an address in ADMIN_SUBNET on"
  echo "the router (docs/01-install.md, Bring-up), and this Pi keeps its way in meanwhile."
  if [[ -t 0 && -t 1 ]]; then
    read -r -p "Turn the host's firewall on all the same? [y/N] " answer || answer=""
    [[ "${answer,,}" == y* ]] && return 0
  fi
  echo "The host's firewall is left as it is."
  return 1
}

if (( ! reboot )); then
  pi="$(env_value PI_LAN_IP)" admin="$(env_value ADMIN_SUBNET)" lan="$(env_value LAN_SUBNET)"
  resolver="${pi}"
  [[ -z "$(env_value DNS_VIP)" || -z "$(env_value STANDBY_LAN_IP)" ]] || resolver="$(env_value DNS_VIP)"
  if ! named --dns && [[ -n "${resolver}" ]]; then opts+=(--dns "${resolver}"); fi
  if named --firewall; then
    :
  elif [[ -z "${admin}" || -z "${pi}" ]]; then
    echo "ADMIN_SUBNET or PI_LAN_IP is empty in .env, so the host's firewall is left as it is."
  elif (( check )) || firewall_ok; then
    opts+=(--firewall "${admin},${pi}")
  fi
fi

work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT

host_ssh() { ssh -n -o ConnectTimeout=10 -o BatchMode=yes root@"${host}" "$@"; }

# Why root@host refused a session that never ran the script, in words.
unreachable() {
  local why
  if why="$(host_ssh true 2>&1 >/dev/null)"; then
    echo "ssh could not run the script on root@${host}, as it says above, though the host answers now: run this again." >&2
    return 0
  fi
  case "${why}" in
    *"Host key verification failed"* | *"no matching host key type found"* | *"IDENTIFICATION HAS CHANGED"*)
      echo "root@${host} offers a host key this account does not take, as ssh said above." >&2
      if [[ -f "${HOLD}" ]]; then
        echo "While ${HOLD} names the host, this account refuses it unless it offers its post-quantum host key, which a reinstalled host lacks (docs/failure-modes.md)." >&2
      fi ;;
    *"Permission denied"*)
      echo "root@${host} refused this account's key: ssh-copy-id root@${host} puts it there while the host takes passwords, or its web UI's Shell once it does not (docs/failure-modes.md)." >&2 ;;
    *)
      echo "root@${host} does not answer SSH: it is off, starting, restarting or asleep in its quiet hours. make wake wakes it from its quiet hours (docs/08-proxmox.md §14), and a host restarting answers within minutes." >&2 ;;
  esac
}

# The guests running on the host, by name and ID, for the question before a
# restart stops them.
running_guests() {
  { host_ssh qm list 2>/dev/null || true; } | awk 'NR > 1 && $3 == "running" { printf "%s%s (%s)", sep, $2, $1; sep = ", " }'
}

# The host restarted, then waited for until it answers on another boot.
restart_host() {
  local before now start rc said
  if ! before="$(host_ssh cat "${BOOT_ID}" 2>/dev/null)" || [[ -z "${before}" ]]; then
    echo "root@${host} does not answer, so it was not restarted." >&2
    return 1
  fi
  echo "Restarting ${host}. Its guests stop with it, and those set to start at boot start again."
  rc=0
  said="$(timeout 30 ssh -n -o ConnectTimeout=10 -o BatchMode=yes -o ServerAliveInterval=5 -o ServerAliveCountMax=2 \
    root@"${host}" systemctl reboot 2>&1)" || rc=$?
  # The session ends as the host goes down: ssh's 255, or timeout's 124.
  if (( rc != 0 && rc != 124 && rc != 255 )); then
    echo "root@${host} refused the restart, so it runs as it was. systemctl said:" >&2
    printf '%s\n' "${said}" | sed 's/^/  /' >&2
    return 1
  fi
  start=${SECONDS}
  while (( SECONDS - start < RESTART_WAIT )); do
    sleep 5
    now="$(ssh -n -o ConnectTimeout=5 -o BatchMode=yes root@"${host}" cat "${BOOT_ID}" 2>/dev/null)" || now=""
    if [[ -n "${now}" && "${now}" != "${before}" ]]; then
      echo "${host} answers again, on a new boot, $(( (SECONDS - start) / 60 )) minutes on. Its check:"
      return 0
    fi
  done
  echo "${host} has not answered on a new boot since the restart. Check its power light, then its web UI from" >&2
  echo "ADMIN_SUBNET. A host that boots on the media VM's card shows nothing on its screen (docs/failure-modes.md)." >&2
  return 1
}

# The check, as CHECK=1 runs it, once the host is back.
check_again() {
  rm -rf "${work:?}"
  trap - EXIT
  exec "${ROOT}/scripts/proxmox-ssh.sh" --check
}

if (( reboot )); then
  guests="$(running_guests)"
  [[ -z "${guests}" ]] || echo "Running on it now: ${guests}."
  restart_host || exit 1
  check_again
fi

if [[ -z "${alert}" ]]; then
  echo "ALERT_URL is empty in .env, so the run sends the host none. make ntfy points it at the Pi's ntfy (docs/08-proxmox.md §9)."
fi
remote="bash -s --"
if (( ${#opts[@]} )); then remote+="$(printf ' %q' "${opts[@]}")"; fi
set +e
{ printf 'ALERT_URL=%q\nFROM_PI=1\n' "${alert}"; cat scripts/proxmox-host.sh; } |
  ssh -o ConnectTimeout=10 root@"${host}" "${remote}" | tee "${work}/run"
status=("${PIPESTATUS[@]}")
set -e
rc="${status[1]}"
if (( rc == 255 )); then
  if [[ -s "${work}/run" ]]; then
    echo "The connection to root@${host} closed while the script ran, as it does when the host shuts down or restarts. Once the" >&2
    echo "host answers again, run this again: what the run did stays done. make proxmox-host REBOOT=1 restarts the host and waits for it." >&2
  else
    unreachable
  fi
  exit "${rc}"
fi

if (( check )); then
  (( rc <= 1 )) || exit "${rc}"
  if ! pq_client; then
    echo "NOTE  this machine's OpenSSH cannot check a post-quantum host key: make packages brings it to 10.6 or later"
  elif [[ "$(ssh_conf "${host}" hostkeyalgorithms)" == "${PQ_ALG}" ]]; then
    echo "OK    this account's ssh takes ${host}'s post-quantum host key alone"
  else
    echo "NOTE  this account's ssh takes ${host}'s Ed25519 host key too: make proxmox-host has it take the post-quantum one alone"
  fi
  exit "${rc}"
fi
(( rc == 0 )) || exit "${rc}"

# The hold, whose failure leaves the restart below still to offer.
held=0
key="$(awk -v a="${PQ_ALG}" '/known_hosts file takes them/ { k = 1; next } k && $1 == a && !n { print $1, $2; n = 1 }' "${work}/run")"
if ! pq_client; then
  echo "This machine's $(ssh -V 2>&1 | cut -d' ' -f1 | tr -d ,) cannot check a post-quantum host key, so its ssh still takes ${host}'s Ed25519 one." >&2
  echo "make packages brings OpenSSH here to 10.6 or later. Then run this again." >&2
  held=1
elif [[ -z "${key}" ]]; then
  echo "The run printed no post-quantum host key, so this account's ssh still takes ${host}'s Ed25519 one." >&2
  held=1
else
  hold_pq proxmox "${host}" root "${key}" "the Proxmox host" \
    "The host's console and its web UI's Shell stay the way in (docs/08-proxmox.md §6)." \
    "gateway/scripts/proxmox-ssh.sh, which make proxmox-host runs (docs/08-proxmox.md §6)" || held=1
fi

# The CA the host signs its web UI's certificate with, for Traefik to take the
# host's from no other. Stored only once the web UI shows one it signed for
# this address: Traefik would refuse one of your own, or one for an address the
# host had before.
ca="$(host_ssh cat /etc/pve/pve-root-ca.pem 2>/dev/null | sed '/^-----/d' | tr -d '\n')" || ca=""
if ! timeout 10 openssl s_client -connect "${host}:8006" -verify_ip "${host}" -verify_return_error \
     -CAfile <(printf -- '-----BEGIN CERTIFICATE-----\n%s\n-----END CERTIFICATE-----\n' "${ca}") </dev/null >"${work}/tls" 2>&1; then
  why="$(sed -n 's/^verify error:num=[0-9]*://p' "${work}/tls" | head -n 1)"
  echo "The web UI on ${host} shows no certificate the host's own CA signed for that address (${why:-nothing answered, or the host keeps no CA})," >&2
  echo "so PROXMOX_CA in .env stays as it was (docs/failure-modes.md)." >&2
elif [[ "${ca}" == "$(env_value PROXMOX_CA)" ]]; then
  :
elif env_put .env PROXMOX_CA "${ca}"; then
  echo "The host's own CA is in .env as PROXMOX_CA: from the next make reload, Traefik takes no other's certificate as the host's."
else
  held=1
fi

due="$(sed -n 's/^Restart due: //p' "${work}/run")"
[[ -n "${due}" ]] || exit "${held}"
answer="${PROXMOX_RESTART:-}"
if [[ -z "${answer}" ]] && [[ -t 0 && -t 1 ]]; then
  guests="$(running_guests)"
  echo
  echo "The host restarts for this: ${due}"
  [[ -z "${guests}" ]] || echo "Running on it now, and stopped by the restart: ${guests}."
  read -r -p "Restart it now, and check it once it is back? [Y/n] " answer || answer=no
  [[ "${answer,,}" == n* ]] || answer=yes
fi
if [[ "${answer}" != yes ]]; then
  echo "make proxmox-host REBOOT=1 restarts the host, waits for it and checks it."
  exit "${held}"
fi
restart_host || exit 1
check_again
