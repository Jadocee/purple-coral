#!/usr/bin/env bash
# Sends the Proxmox host its magic packet (docs/08-proxmox.md §14), from
# gateway-wake.service, which gateway-wake.path starts each time gw-waker's
# page is asked for, or from make wake. Nothing is sent while the host's web
# UI answers: a guest's route that fails on a host that is up has nothing to
# wake. The packet goes to the LAN's broadcast address, as the host's port
# takes it while the host is asleep or off.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"
require_root

if [[ -z "${PROXMOX_HOST:-}" || -z "${PROXMOX_MAC:-}" ]]; then
  echo "PROXMOX_HOST and PROXMOX_MAC must both be set in .env to wake the host (docs/08-proxmox.md §14)." >&2
  exit 1
fi
if timeout 3 bash -c 'exec 3<>"/dev/tcp/$1/8006"' sh "${PROXMOX_HOST}" 2>/dev/null; then
  echo "The Proxmox host answers at ${PROXMOX_HOST}:8006, so it is awake."
  exit 0
fi

python3 -I - "${PROXMOX_MAC}" "${LAN_SUBNET:-}" <<'PY'
import ipaddress, re, socket, sys

mac, subnet = sys.argv[1], sys.argv[2]
if not re.fullmatch(r"(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}", mac):
    sys.exit("PROXMOX_MAC is no MAC address: ip link on the host prints its port's, as aa:bb:cc:dd:ee:ff")
try:
    broadcast = str(ipaddress.ip_network(subnet, strict=False).broadcast_address)
except ValueError:
    sys.exit("LAN_SUBNET is no network, so the LAN's broadcast address is unknown")
packet = b"\xff" * 6 + bytes.fromhex(re.sub("[:-]", "", mac)) * 16
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
    s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    s.sendto(packet, (broadcast, 9))
print("Sent the Proxmox host its magic packet, to %s port 9." % broadcast)
PY
