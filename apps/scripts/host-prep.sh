#!/usr/bin/env bash
# Prepares the VM for the stack: the account it runs as, rootless, with its
# own Podman, the directory trees, bridge filtering and the declared
# networks. Safe to re-run. It changes only what differs, and restarts no
# container.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

for tool in podman nft python3 modprobe sysctl loginctl runuser; do
  command -v "${tool}" >/dev/null || { echo "${tool} is missing (docs/02-install.md, section 1)." >&2; exit 1; }
done
if ! command -v qemu-ga >/dev/null && ! systemctl is-active --quiet qemu-guest-agent 2>/dev/null; then
  echo "note: qemu-guest-agent is not installed. Proxmox then cannot shut the VM"
  echo "      down cleanly or show its address: apt install qemu-guest-agent, and"
  echo "      enable the agent in the VM's options."
fi

# BentoPDF's, IT-Tools' and PrivateBin's nginx listen on [::]:8080 as well as
# 0.0.0.0, and nginx stops at start when it cannot open one of its listens.
# Their switches for dropping that line rewrite files a read-only root
# refuses (stacks/tools.yaml), so the kernel keeps IPv6 and Proxmox's
# firewall is what refuses it in and out (docs/01-proxmox.md).
if [[ ! -d /proc/sys/net/ipv6 ]]; then
  echo "This kernel has no IPv6 (ipv6.disable=1 on its command line, or built without it)." >&2
  echo "BentoPDF, IT-Tools and PrivateBin listen on [::]:8080 too, and stop at start without it." >&2
  echo "Remove ipv6.disable=1 from GRUB_CMDLINE_LINUX in /etc/default/grub, run update-grub and" >&2
  echo "reboot (docs/01-proxmox.md). Proxmox's firewall for this VM accepts no IPv6 either way." >&2
  exit 1
fi

# --- the account ------------------------------------------------------------
# The stack runs rootless, as the account PUID names, in a session of its own
# that lingers, so it is there at boot without a login: its images, its
# containers and its network namespace are that account's, under its home,
# and nothing the stack runs is root on the VM. Its Podman resolves through
# DNS_SERVERS, the only LAN addresses the firewall lets it reach. An account
# that already has PUID is the one used, whatever its name, and gains a home
# for its containers (../tools/podman.sh). Its home sits under the VM's own
# state, which stays root's.
# --system only inside the system range, where it is meant.
sys_group=(); (( PGID < 1000 )) && sys_group=(--system)
if ! getent group "${PGID}" >/dev/null; then
  groupadd "${sys_group[@]}" --gid "${PGID}" apps
  echo "Created group apps (${PGID})."
fi
install -d -m 0755 /var/lib/selfhost-apps
stack_account_prepare "${STACK_ACCOUNT}" "${STACK_HOME}" "${PUID}" "${PGID}"
account="$(getent passwd "${PUID}" | cut -d: -f1)"
group="$(getent group "${PGID}" | cut -d: -f1)"
if [[ -n "${SUDO_USER:-}" ]] && ! grep -qx "${group}" < <(id -nG "${SUDO_USER}" | tr ' ' '\n'); then
  echo "note: ${SUDO_USER} is not in ${group}, so reading the apps' state needs sudo."
  echo "      usermod -aG ${group} ${SUDO_USER} gives it group read, from its next login."
fi

# The account's Podman makes every mount itself, so each file the stacks
# mount from this checkout must be one the account can read: /opt/selfhost,
# where docs/02-install.md clones it, is open to every account to read.
mapfile -t unreadable < <(stack_unreadable_binds)
if (( ${#unreadable[@]} )); then
  echo "${account} cannot read what the stacks mount from this checkout:" >&2
  printf '  %s\n' "${unreadable[@]}" >&2
  echo "Clone it where every account can read it, as /opt/selfhost (docs/02-install.md, section 3)." >&2
  exit 1
fi

# --- the trees --------------------------------------------------------------
# Every container with state runs as PUID:PGID (stacks/extras.yaml), so one
# owner fits every tree, and restore.sh gives them all back to it. SearXNG and
# the static tools have none: their writable places are tmpfs, and SearXNG's
# one file is mounted read-only from config/static.
#
# Below CONFIG_ROOT the walk is by file descriptor and never through a link.
# The stack's account owns CONFIG_ROOT, and a process running as it can
# replace any folder there with a link: a chown by path would follow it, and
# hand that account whatever directory it names. CONFIG_ROOT itself sits in
# a folder root owns, /srv/apps by default, so it is made by path.
install -d -o "${PUID}" -g "${PGID}" -m 0750 "${CONFIG_ROOT}"
mapfile -t dirs < <(apps_dirs)
PUID="${PUID}" PGID="${PGID}" python3 -I - "${CONFIG_ROOT}" "${dirs[@]#"${CONFIG_ROOT}"/}" <<'TREES'
import os, sys
root, uid, gid = sys.argv[1], int(os.environ["PUID"]), int(os.environ["PGID"])
top = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
for rel in sys.argv[2:]:
    fd, here = os.dup(top), root
    for name in rel.split("/"):
        here += "/" + name
        try:
            os.mkdir(name, 0o750, dir_fd=fd)
        except FileExistsError:
            pass
        try:
            below = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
        except OSError:
            sys.exit(f"{here} is a link or a file, not a directory.\n"
                     "Nothing was changed through it. See what replaced it, then run this again.")
        os.close(fd)
        fd = below
        os.fchown(fd, uid, gid)
        os.fchmod(fd, 0o750)
    os.close(fd)
TREES
# backup.sh or restore.sh makes BACKUP_DEST at its first run. Until then,
# the nearest directory that exists is the filesystem it will land on. A VM
# made without a data disk keeps both on its OS disk (docs/01-proxmox.md,
# section 4), where only the off-box copy outlives the disk.
backup_on="${BACKUP_DEST}"
until [[ -d "${backup_on}" ]]; do backup_on="$(dirname "${backup_on}")"; done
if [[ "$(stat -c %d "${backup_on}")" == "$(stat -c %d "${CONFIG_ROOT}")" ]] &&
   [[ -z "${BACKUP_OFFBOX_REMOTE:-}" || -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  echo "note: BACKUP_DEST shares CONFIG_ROOT's filesystem, and no off-box copy is set up"
  echo "      (BACKUP_OFFBOX_REMOTE and BACKUP_AGE_RECIPIENT), so one disk failure takes"
  echo "      both (docs/01-proxmox.md, section 4)."
fi
echo "Trees ready under ${CONFIG_ROOT}, owned by ${account}:${group}."

# --- bridge filtering -------------------------------------------------------
# The table inside the account's network namespace drops traffic between two
# containers on one bridge (config/templates/nftables/apps-netns.nft.tmpl).
# Such a packet is switched by the bridge, never routed, and reaches the
# forward hook only through br_netfilter, while the namespace's
# net.bridge.bridge-nf-call-iptables is 1, as it is in every namespace made
# once the module is loaded. Loaded at every boot, before the account's
# session starts, and set here for the VM's own namespace as well: systemd-
# sysctl runs after systemd-modules-load, so the module is there when the
# setting is applied.
put_file() {
  local path="$1" text="$2"
  if [[ "$(cat "${path}" 2>/dev/null)" != "${text}" ]]; then
    printf '%s\n' "${text}" | install -D -T -m 0644 /dev/stdin "${path}"
    echo "Wrote ${path}."
  fi
}
put_file /etc/modules-load.d/apps.conf "# apps/: the containers' same-bridge drops need it (scripts/host-prep.sh)
br_netfilter"
put_file /etc/sysctl.d/90-apps.conf "# apps/: the containers' same-bridge drops need it (scripts/host-prep.sh)
net.bridge.bridge-nf-call-iptables = 1"
modprobe br_netfilter
sysctl -q -w net.bridge.bridge-nf-call-iptables=1
if [[ "$(cat /proc/sys/net/bridge/bridge-nf-call-iptables 2>/dev/null)" != 1 ]]; then
  echo "net.bridge.bridge-nf-call-iptables is not 1 after setting it, so the namespace's" >&2
  echo "drops between containers on one bridge would see nothing." >&2
  exit 1
fi

# --- the networks -----------------------------------------------------------
# Made in the account's Podman, so their bridges are in its network
# namespace, as APPS_NETWORKS says, and each that exists held to it: Podman
# changes none of these on a network that has been made (../tools/podman.sh).
# Each network's default route ranked by name, so a container on two that
# are not internal leaves by the first, as it did under Docker
# (../tools/podman.sh, stack_route_metric).
names=()
for entry in "${APPS_NETWORKS[@]}"; do names+=("${entry%%|*}"); done
for entry in "${APPS_NETWORKS[@]}"; do
  IFS='|' read -r name subnet range internal bridge _ <<<"${entry}"
  stack_network "${name}" "${subnet}" "${range}" "${internal}" "${bridge}" false \
    "$(stack_route_metric "${name}" "${names[@]}")"
done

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
