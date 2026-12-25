# shellcheck shell=bash
# Shared helpers for the host-side scripts. Sourced, never executed.

# Every substitution goes through scripts/render.sh, so firewall.sh and
# validate.sh cannot drift apart on what a variable means. The ports the
# firewall admits the Pi and the Omada devices to come from the stacks
# themselves.
render_trees() {
  local root="${1:?}" out="${2:?}" ports lists
  shift 2
  ports="$(published_ports)" || return 1
  # The last two are empty while the omada profile is off, and $() drops them.
  mapfile -t lists <<< "${ports}"
  RENDER_SRC="${root}/config/templates" RENDER_OUT="${out}" RENDER_TREES="$*" APPS_PORTS="${lists[0]}" \
    OMADA_PORTS="${lists[1]:-}" OMADA_UDP_PORTS="${lists[2]:-}" sh "${root}/scripts/render.sh"
}

# The stacks run rootless, as the account PUID names, in its own session:
# each service a unit Quadlet makes from the one tools/quadlet.py renders,
# its environment kept apart, and each unit with a network applying
# STACK_NETNS_NFT inside the account's network namespace as it starts
# (../tools/podman.sh).
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_PROJECT=apps STACK_ROOTLESS=1 STACK_ACCOUNT=apps STACK_ENV_DIR=/etc/selfhost-apps/env
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_NETNS_NFT=/etc/selfhost-apps/netns.nft
# The account's home, where its images and containers are kept: on the data
# disk where the VM has one (../tools/data-disk.sh).
# shellcheck disable=SC2034  # read by host-prep.sh and ../tools/data-disk.sh
STACK_HOME=/var/lib/selfhost-apps/podman
# shellcheck source=../../tools/host-lib.sh
source "${ROOT}/../tools/host-lib.sh" 2>/dev/null || {
  echo "tools/ is not checked out beside this directory, and the stacks run through it:" >&2
  echo "  git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}

# The ports the stacks publish, from the model with COMPOSE_PROFILES as .env
# has it, as three comma-separated lines. Rootless Podman's published ports
# are the account's own listeners, so each source meets them in the input
# chain, and the firewall admits it to these and to nothing else. First, the
# TCP ports the Pi reaches: every one but the Omada controller's, its
# interface on 8043 aside. Then the controller's TCP ports and its UDP ones,
# which OMADA_DEVICES reaches (stacks/omada.yaml). Either of those is empty
# while the omada profile is off.
published_ports() {
  python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --format json | python3 -I -c '
import json, sys
m = json.load(sys.stdin)
pi, omada, omada_udp = set(), set(), set()
for name, s in m["services"].items():
    for p in s.get("ports") or []:
        if not p.get("published"):
            continue
        port, tcp = int(p["published"]), p.get("protocol", "tcp") == "tcp"
        if name == "omada":
            (omada if tcp else omada_udp).add(port)
        if tcp and (name != "omada" or int(p["target"]) == 8043):
            pi.add(port)
for ports in (pi, omada, omada_udp):
    print(", ".join(map(str, sorted(ports))))'
}

# Every declared network below lies inside this range, and nothing on the LAN
# may: the Pi or a resolver at an address in here could be one this host
# routes to a bridge rather than to the LAN. One place, so firewall_values
# and validate.sh cannot disagree on it. Podman's own default network,
# 10.88.0.0/16, and the 10.89 and later /24s it hands a network made without
# a subnet lie outside it.
# shellcheck disable=SC2034  # read by validate.sh
APPS_CONTAINER_RANGE=172.27.0.0/16

# The values render.sh writes into table inet apps as they stand, and nft -c
# takes a range or a second address where one belongs: another host admitted
# to every published port and to SSH, or a LAN host the containers may query
# on 53. Their rules are in ../tools/vmfirewall.py and here, so validate.sh,
# which fails each line printed, and firewall.sh and proxmox-firewall.sh,
# which refuse to render while there is one, cannot drift apart. Reads the
# environment load_env exported. Prints nothing when all four hold, and
# OMADA_DEVICES with them while the omada profile is on: the Omada devices'
# own LAN addresses, each one admitted to the controller's ports and to
# nothing else. The media VM's has another, the VPN's endpoint port, which
# nothing here has.
firewall_values() {
  STACK_TOOLS="${STACK_TOOLS}" RANGE="${APPS_CONTAINER_RANGE}" python3 -I -B - <<'FWPY'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from vmfirewall import address, values
env = os.environ
out = values(env, env["RANGE"])
if "omada" in [p.strip() for p in env.get("COMPOSE_PROFILES", "").split(",")]:
    devices = [d.strip() for d in env.get("OMADA_DEVICES", "").split(",") if d.strip()]
    if not devices:
        out.append("OMADA_DEVICES is empty while the omada profile is on: no device could reach the controller")
    for d in devices:
        out += address("OMADA_DEVICES", d, f"OMADA_DEVICES entry {d!r}", env["RANGE"])
        if d in (env.get("PI_LAN_IP"), env.get("VM_APPS_HOST")):
            out.append(f"OMADA_DEVICES names {d}, the Pi's or this VM's own address, not an Omada device's")
print("\n".join(out))
FWPY
}

# The firewall Proxmox keeps around this VM, /etc/pve/firewall/<vmid>.fw on
# the host (docs/01-proxmox.md, section 6). The host enforces it at the VM's
# network device, where nothing the VM runs, root included, can rewrite it.
# The LAN this VM may open is the resolvers' 53 and the Pi's 443 and 3128,
# and the internet is the public IPv4 space, listed: Proxmox skips a rule it
# cannot parse, which then takes reach away and never grants it. An option it
# cannot parse falls back to its default, and policy_out's is ACCEPT, so the
# rules end in a drop each way as well as both policies saying so. IPv6 has
# no accept at all. The grants are the media VM's, so the gateway's view of
# a VM is the same for every one: nothing here signs in to Authentik, but the
# Pi's 443 is the control smoke.sh opens beside its canary on the Pi's 80,
# and 3128 is the Squid the host fetches its packages through. While the
# omada profile is on, OMADA_DEVICES reaches the controller's ports as well.
# Reads the environment load_env exported, once firewall_values passed.
# Prints the reason and fails on a value it cannot use.
proxmox_firewall() {
  local ports
  ports="$(published_ports)" || return 1
  STACK_TOOLS="${STACK_TOOLS}" PORTS="${ports}" python3 -I -B - <<'PVEFW'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from vmfirewall import proxmox
env = os.environ
# Proxmox takes a list of ports and a:b ranges, so runs are joined to keep
# each rule short.
def runs(text):
    ports, out = sorted(int(p) for p in text.replace(" ", "").split(",") if p), []
    for p in ports:
        if out and out[-1][1] == p - 1:
            out[-1][1] = p
        else:
            out.append([p, p])
    return ",".join(str(a) if a == b else f"{a}:{b}" for a, b in out)
_, omada_tcp, omada_udp = (env["PORTS"].splitlines() + ["", "", ""])[:3]
devices = ",".join(d.strip() for d in env.get("OMADA_DEVICES", "").split(",") if d.strip())
extra = []
if devices and omada_tcp:
    extra.append(f"IN ACCEPT -source {devices} -p tcp -dport {runs(omada_tcp)} # the Omada devices")
if devices and omada_udp:
    extra.append(f"IN ACCEPT -source {devices} -p udp -dport {runs(omada_udp)} # the Omada devices' discovery")
print(proxmox(env, "VM_APPS_HOST", "# the Pi: Traefik, Uptime Kuma and SSH",
              "Traefik, the control beside smoke.sh's canary on 80", extra))
PVEFW
}

# The declared networks: name | subnet | dynamic range | internal | bridge |
# icc. Each is made in the account's Podman, so its bridge is in the
# account's network namespace, not the VM's.
#
# The bridge name is pinned because the table inside that namespace
# (config/templates/nftables/apps-netns.nft.tmpl) accepts and drops container
# traffic by interface name, and Podman's own podman<n> follows the order the
# networks are made in. The dynamic range leaves the bottom of each subnet
# for fixed addresses, as the media VM's does. Nothing here fixes one today,
# since nothing here signs in to Authentik, but an exception the firewall
# keyed on one could never fall to a container Podman addressed itself.
# Names stay under 15 characters, the kernel's limit. Neither has a name
# service of its own: no container here looks another up.
#
# internal true: no route out at all. Ingress starts nothing, so Podman gives
# it none, and its ports are published all the same.
#
# icc false: no container may reach another on the same network. Nothing in
# this stack talks to anything but the Pi, the internet or nothing, so a
# compromised SearXNG has no business with changedetection.io's port, nor
# BentoPDF with PrivateBin's. Podman has no such option, so the table inside
# the namespace drops what enters and leaves the same bridge, with
# br_netfilter loaded. validate.sh compares this list with the stacks and
# with both firewall templates.
# shellcheck disable=SC2034  # read by every script that sources this file
APPS_NETWORKS=(
  "apps_direct|172.27.1.0/24|172.27.1.128/25|false|apps-direct|false"
  "apps_ingress|172.27.2.0/24|172.27.2.128/25|true|apps-ingress|false"
)

# Every Compose profile a service carries. validate.sh refuses any other name
# in COMPOSE_PROFILES, where a typo starts nothing and says nothing, and holds
# the invariants to the model with all of these on.
# shellcheck disable=SC2034  # read by validate.sh
KNOWN_PROFILES="paste convert watch omada"

# The trees every container expects to find. Podman refuses a bind-mount
# source that does not exist, so host-prep.sh makes each, the account's.
# SearXNG and the three static tools keep nothing, so they have none. The
# Omada controller's tree holds two, its data and its logs.
apps_dirs() {
  local app
  for app in privatebin convertx changedetection omada omada/data omada/logs; do
    printf '%s\n' "${CONFIG_ROOT}/${app}"
  done
}

# --- backups ----------------------------------------------------------------
# A finished archive: apps-<date>-<time>.tar.gz, named by backup.sh only once
# it is whole. backup.sh's prune, restore.sh, backup-push.sh and alert.sh all
# find the newest by this name, so a file of the operator's beside them
# (the gateway's backups once took a stray 2099-notes as the newest) is never
# one. A find -name pattern, or a glob.
# shellcheck disable=SC2034  # read by backup.sh, restore.sh, backup-push.sh and alert.sh
APPS_ARCHIVE='apps-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].tar.gz'

# The SQLite databases an archive must hold while the profile that runs
# their app is on: profile | path under CONFIG_ROOT. backup.sh finds every
# database by its header and snapshots it. This list is what makes one it did
# not find a failure, not a quiet archive without it. With every optional
# profile off, an archive holds no database at all, and is still whole.
# PrivateBin and changedetection.io keep plain files, which tar archives.
# shellcheck disable=SC2034  # read by backup.sh and restore.sh
APPS_DATABASES=(
  "convert|convertx/mydb.sqlite"
)

# restore.sh writes this before it moves CONFIG_ROOT aside, and removes it
# once the tree it unpacked is whole. While it exists, backup.sh refuses: a
# half-restored tree archived as the newest would be what the drill passes
# and the off-box copy keeps.
# shellcheck disable=SC2034  # read by backup.sh and restore.sh
APPS_RESTORE_MARKER=/var/lib/selfhost-apps/restore-unfinished
