#!/usr/bin/env bash
# Prints the firewall Proxmox keeps around this VM, for
# /etc/pve/firewall/<vmid>.fw on the host (docs/01-proxmox.md, section 5).
# Nothing here writes it there: a VM that could reach the host's
# configuration could unwrite the one control its own root cannot touch.
# The gateway's make proxmox-vm runs it on the Pi, over the Pi's own
# checkout and the values the Pi sends, so it reads this checkout and
# .env alone, never the VM's running state.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

load_env "${ROOT}/.env"

refused="$(firewall_values)"
if [[ -n "${refused}" ]]; then
  printf '%s\n' "${refused}" >&2
  echo "These go into Proxmox's firewall for this VM as written: correct .env. Nothing was printed." >&2
  exit 1
fi

proxmox_firewall
cat >&2 <<EOF

The file above is /etc/pve/firewall/<vmid>.fw on the Proxmox host, where
<vmid> is this VM's ID. Then tick Firewall on the VM's network device, and
run sudo make smoke here (docs/01-proxmox.md, section 5).
EOF
