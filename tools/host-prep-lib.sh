# shellcheck shell=bash disable=SC2034  # account and group are the caller's
# What the directories' scripts/host-prep.sh do alike, each step a function.
# Sourced after the caller's lib.sh and load_env, never run, and it changes
# nothing until a function is called. Root.
#
#   needs TOOL...          exits 1 at the first tool that is not installed
#   guest_agent_note       a note where a VM has no qemu-guest-agent
#   rootless_account NAME  the group PGID, named NAME when it is made, and the
#                          account PUID with its home and its Podman. Sets
#                          account and group to their names on this host
#   binds_readable         exits 1, naming each, when the account cannot read
#                          a file the stacks mount from this checkout
#   backup_beside_config   whether BACKUP_DEST is, or will be made, on
#                          CONFIG_ROOT's filesystem
#   networks_made ENTRY... each network as name|subnet|range|internal|bridge

needs() {
  local tool
  for tool in "$@"; do
    command -v "${tool}" >/dev/null || { echo "${tool} is missing (docs/02-install.md, section 1)." >&2; exit 1; }
  done
}

guest_agent_note() {
  if ! command -v qemu-ga >/dev/null && ! systemctl is-active --quiet qemu-guest-agent 2>/dev/null; then
    echo "note: qemu-guest-agent is not installed. Proxmox then cannot shut the VM"
    echo "      down cleanly or show its address: apt install qemu-guest-agent, and"
    echo "      enable the agent in the VM's options."
  fi
}

# The account's home sits under the VM's own state, which stays root's. An
# account that already has PUID is the one used, whatever its name.
rootless_account() {
  local system=()
  (( PGID < 1000 )) && system=(--system)
  if ! getent group "${PGID}" >/dev/null; then
    groupadd "${system[@]}" --gid "${PGID}" "$1"
    echo "Created group $1 (${PGID})."
  fi
  install -d -m 0755 "/var/lib/selfhost-${STACK_PROJECT}"
  stack_account_prepare "${STACK_ACCOUNT}" "${STACK_HOME}" "${PUID}" "${PGID}"
  account="$(getent passwd "${PUID}" | cut -d: -f1)"
  group="$(getent group "${PGID}" | cut -d: -f1)"
}

# The account's Podman makes every mount itself, so each file the stacks
# mount from this checkout must be one the account can read: /opt/selfhost,
# where docs/02-install.md clones it, is open to every account to read.
binds_readable() {
  local unreadable
  mapfile -t unreadable < <(stack_unreadable_binds)
  (( ${#unreadable[@]} == 0 )) && return 0
  echo "$(stack_account) cannot read what the stacks mount from this checkout:" >&2
  printf '  %s\n' "${unreadable[@]}" >&2
  echo "Clone it where every account can read it, as /opt/selfhost (docs/02-install.md, section 3)." >&2
  exit 1
}

# backup.sh or restore.sh makes BACKUP_DEST at its first run. Until then, the
# nearest directory that exists is the filesystem it will land on.
backup_beside_config() {
  local at="${BACKUP_DEST}"
  until [[ -d "${at}" ]]; do at="$(dirname "${at}")"; done
  [[ "$(stat -c %d "${at}")" == "$(stat -c %d "${CONFIG_ROOT}")" ]]
}

# One that exists is held to its entry, since Podman changes none of these on
# a network that has been made (podman.sh). None has a name service. Each
# one's default route is ranked by name, so a container on two that are not
# internal leaves by the first, as it did under Docker (podman.sh,
# stack_route_metric).
networks_made() {
  local entry name subnet range internal bridge names=()
  for entry in "$@"; do names+=("${entry%%|*}"); done
  for entry in "$@"; do
    IFS='|' read -r name subnet range internal bridge _ <<<"${entry}"
    stack_network "${name}" "${subnet}" "${range}" "${internal}" "${bridge}" false \
      "$(stack_route_metric "${name}" "${names[@]}")"
  done
}
