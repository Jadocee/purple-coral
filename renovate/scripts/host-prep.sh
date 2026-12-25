#!/usr/bin/env bash
# Prepares the VM for Renovate: the account it runs as, rootless under
# Podman, and the estate's operating-system baseline. Safe to re-run. It
# changes only what differs. The apps VM's, less what this VM has none of:
# data trees, declared networks and the rules they need.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

for tool in podman nft python3 loginctl; do
  command -v "${tool}" >/dev/null || { echo "${tool} is missing (docs/02-install.md, section 1)." >&2; exit 1; }
done
if ! command -v qemu-ga >/dev/null && ! systemctl is-active --quiet qemu-guest-agent 2>/dev/null; then
  echo "note: qemu-guest-agent is not installed. Proxmox then cannot shut the VM"
  echo "      down cleanly or show its address: apt install qemu-guest-agent, and"
  echo "      enable the agent in the VM's options."
fi

# --- the account -------------------------------------------------------------
# Renovate runs rootless, as the account renovate in a session of its own:
# its images, its cache volume and its containers are that account's, under
# its home, and nothing it runs is root on the VM. Its Podman resolves
# through DNS_SERVERS, the only LAN addresses the firewall lets it reach.
# The firewall knows it by STACK_UID, which lib.sh fixes (../tools/podman.sh).
# Its home is a directory of its own under the run's state, which systemd
# keeps root's (StateDirectory=, scripts/schedule.sh).
install -d -m 0755 /var/lib/selfhost-renovate
stack_account_prepare "${STACK_ACCOUNT}" /var/lib/selfhost-renovate/podman "${STACK_UID}" "${STACK_UID}"

# --- the gateway's view ------------------------------------------------------
# The gateway's dashboard reads this VM's state over SSH as renovate-status,
# whose one authorized key is the Pi's, GATEWAY_STATUS_KEY, written with
# restrict and as the key's command, scripts/status.sh: no terminal, no
# forwarding, no agent, and whatever the Pi asks for, that script runs,
# reading systemd and the proposals it keeps, no secret. The firewall
# admits SSH from the Pi and the admin range alone already. A password of
# '*' matches none, and, unlike a locked one, refuses no key whether or not
# sshd uses PAM. Without the key the account keeps none, and nothing logs in
# as it. SSH admits the groups sudo and ssh-users alone
# (../tools/host-baseline.sh), so it is in ssh-users.
status_home=/var/lib/renovate-status
if ! getent passwd renovate-status >/dev/null; then
  useradd --system --user-group --home-dir "${status_home}" --no-create-home --shell /bin/sh renovate-status
fi
usermod -p '*' renovate-status
getent group ssh-users >/dev/null || groupadd --system ssh-users
grep -qx ssh-users < <(id -nG renovate-status | tr ' ' '\n') || usermod -aG ssh-users renovate-status
install -d -m 0755 -o root -g root "${status_home}" "${status_home}/.ssh"
if [[ -n "${GATEWAY_STATUS_KEY:-}" ]]; then
  printf 'restrict,command="%s" %s\n' "${ROOT}/scripts/status.sh" "${GATEWAY_STATUS_KEY}" |
    install -T -m 0644 -o root -g root /dev/stdin "${status_home}/.ssh/authorized_keys"
  echo "renovate-status takes the gateway's key, for scripts/status.sh alone."
else
  rm -f "${status_home}/.ssh/authorized_keys"
  echo "renovate-status holds no key: GATEWAY_STATUS_KEY is empty, so the gateway's dashboard reads nothing here."
fi

# --- the operating system ----------------------------------------------------
# Security updates applied unattended, sudo-rs as sudo, and SSH installed if
# it is not, hardened, and by key alone once an account that can sudo holds
# one: the estate's tools/host-baseline.sh, which every host runs. A checkout
# without tools/ beside this directory says so.
baseline="$(cd "${ROOT}/.." && pwd)/tools/host-baseline.sh"
if [[ -x "${baseline}" ]]; then
  "${baseline}" "${ROOT}"
else
  echo "note: tools/ is not checked out beside this directory, so the host's baseline is not"
  echo "      applied: git -C ${ROOT}/.. sparse-checkout add tools, then this step again."
fi
