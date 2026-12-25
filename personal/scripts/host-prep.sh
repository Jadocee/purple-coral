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

# --- the account ------------------------------------------------------------
# The stack runs rootless, as the account PUID names, in a session of its own
# that lingers, so it is there at boot without a login: its images, its
# containers and its network namespace are that account's, under its home,
# and nothing the stack runs is root on the VM. Its Podman resolves through
# DNS_SERVERS, the only LAN addresses the firewall lets it reach. An account
# that already has PUID is the one used, whatever its name, and gains a home
# for its containers (../tools/podman.sh). Its home sits under the VM's own
# state, which stays root's. Nobody logs in as it, and the operator needs no
# membership of its group: nothing here is edited by hand, and what the
# containers keep is read through them or the backup.
# --system only inside the system range, where it is meant.
sys_group=(); (( PGID < 1000 )) && sys_group=(--system)
if ! getent group "${PGID}" >/dev/null; then
  groupadd "${sys_group[@]}" --gid "${PGID}" personal
  echo "Created group personal (${PGID})."
fi
install -d -m 0755 /var/lib/selfhost-personal
stack_account_prepare "${STACK_ACCOUNT}" "${STACK_HOME}" "${PUID}" "${PGID}"
account="$(getent passwd "${PUID}" | cut -d: -f1)"
group="$(getent group "${PGID}" | cut -d: -f1)"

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
# Each tree a container mounts, which Podman refuses to mount until it exists,
# given the owner its container writes as (scripts/lib.sh), as the VM sees
# it: PUID:PGID for every one whose container runs as a numeric account,
# which rootless Podman makes the stack's own (keep-id), or as root, which is
# the stack's account outside it. linkding's runs as root and writes as its
# image's www-data, 33, which is the account's subordinate ID 32 above its
# first on the VM. Re-run, this puts each one's owner and mode back.
#
# Below CONFIG_ROOT the walk is by file descriptor and never through a link.
# A container owns its tree and can replace a directory in it with a link,
# as linkding can as 33: a chown by path would follow it, and hand that
# account whatever directory it names. CONFIG_ROOT itself is no
# container's, so it is made by path, which may run through a link of the
# operator's.
install -d -o "${PUID}" -g "${PGID}" -m 0750 "${CONFIG_ROOT}"
owned=()
while IFS= read -r dir; do
  owned+=("${dir#"${CONFIG_ROOT}"/}|${PUID}:${PGID}")
done < <(personal_dirs)
for row in "${PERSONAL_IMAGE_OWNED[@]}"; do
  owned+=("${row%%|*}|$(stack_mapped_id "${row#*|}")")
done
python3 - "${CONFIG_ROOT}" "${owned[@]}" <<'TREES'
import os, sys
root, rows = sys.argv[1], sys.argv[2:]
top = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
for row in rows:
    rel, _, owner = row.partition("|")
    uid, gid = (int(n) for n in owner.split(":"))
    fd, here = os.dup(top), root
    for name in rel.split("/"):
        here += "/" + name
        made = False
        try:
            os.mkdir(name, 0o750, dir_fd=fd)
            made = True
        except FileExistsError:
            pass
        try:
            below = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
        except OSError:
            sys.exit(f"{here} is a link or a file, not a directory, and only a container writes there.\n"
                     "Nothing was changed through it. See what replaced it, then run this again.")
        os.close(fd)
        fd = below
        # A parent this run made gets the owner of what it holds. One that
        # was there keeps its own, which its own row sets.
        if made:
            os.fchown(fd, uid, gid)
            os.fchmod(fd, 0o750)
    os.fchown(fd, uid, gid)
    os.fchmod(fd, 0o750)
    os.close(fd)
TREES

# A VM made without a data disk keeps BACKUP_DEST on CONFIG_ROOT's filesystem,
# where the copy off the VM is all that survives the disk. backup.sh makes
# BACKUP_DEST at its first run. Until then, the nearest directory that exists
# is the filesystem it will land on.
backup_on="${BACKUP_DEST}"
until [[ -d "${backup_on}" ]]; do backup_on="$(dirname "${backup_on}")"; done
if [[ "$(stat -c %d "${backup_on}")" == "$(stat -c %d "${CONFIG_ROOT}")" && -z "${BACKUP_OFFBOX_REMOTE:-}" ]]; then
  echo "note: BACKUP_DEST shares CONFIG_ROOT's disk, and BACKUP_OFFBOX_REMOTE is empty:"
  echo "      one disk failure takes the budgets and every archive of them (docs/05-operations.md, Backups)."
fi
echo "Trees ready under ${CONFIG_ROOT}, owned by ${account}:${group}, linkding's by its www-data, $(stack_mapped_id 33:33) here."

# --- bridge filtering -------------------------------------------------------
# The table inside the account's network namespace drops traffic between two
# containers on one of the outward networks
# (config/templates/nftables/personal-netns.nft.tmpl). Such a packet is
# switched by the bridge, never routed, and reaches the forward hook only
# through br_netfilter, while the namespace's
# net.bridge.bridge-nf-call-iptables is 1, as it is in every namespace made
# once the module is loaded. Loaded at every boot, before the account's
# session starts.
if [[ "$(cat /etc/modules-load.d/personal.conf 2>/dev/null)" != *br_netfilter* ]]; then
  printf '%s\n' "# personal/: the containers' same-bridge drops need it (scripts/host-prep.sh)" br_netfilter |
    install -D -T -m 0644 /dev/stdin /etc/modules-load.d/personal.conf
  echo "Wrote /etc/modules-load.d/personal.conf."
fi
modprobe br_netfilter

# --- the networks -----------------------------------------------------------
# Made in the account's Podman, so their bridges are in its network
# namespace, as PERSONAL_NETWORKS says, and each that exists held to it:
# Podman changes none of these on a network that has been made
# (../tools/podman.sh). None has a name service (scripts/lib.sh).
#
#   bridge    the namespace's table matches traffic by interface name, and
#             drops any bridge it does not name
#   subnet, dynamic range
#             the fixed addresses lie below the range, so no container
#             Podman addresses itself can inherit one, and its exception with
#             it
#   internal  a network made without it reaches the internet
# Each network's default route ranked by name, so a container on two that
# are not internal leaves by the first, as it did under Docker
# (../tools/podman.sh, stack_route_metric).
names=()
for entry in "${PERSONAL_NETWORKS[@]}"; do names+=("${entry%%|*}"); done
for entry in "${PERSONAL_NETWORKS[@]}"; do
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
