#!/usr/bin/env bash
# Prepares the VM for the stack: the account, the directory trees, Podman's
# settings and API socket, AppArmor's empty profile for crun turned off, the
# declared networks, and the secrets containers read as root's files: the
# Dozzle agent's pair, gluetun's key and its server list's folder. Safe to
# re-run. It changes only what differs, and restarts no container.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/host-prep-lib.sh
source "${STACK_TOOLS}/host-prep-lib.sh"

require_root
load_env "${ROOT}/.env"

needs podman nft python3
guest_agent_note

# --- the account ------------------------------------------------------------
# --system only inside the system range, where it is meant. Above it useradd
# accepts the ID and warns about it.
sys_group=(); (( PGID < 1000 )) && sys_group=(--system)
sys_user=(); (( PUID < 1000 )) && sys_user=(--system)
if ! getent group "${PGID}" >/dev/null; then
  groupadd "${sys_group[@]}" --gid "${PGID}" media
  echo "Created group media (${PGID})."
fi
if ! getent passwd "${PUID}" >/dev/null; then
  useradd "${sys_user[@]}" --uid "${PUID}" --gid "${PGID}" --no-create-home \
    --home-dir /nonexistent --shell /usr/sbin/nologin media
  echo "Created service account media (${PUID}): no login, no home."
fi
account="$(getent passwd "${PUID}" | cut -d: -f1)"
group="$(getent group "${PGID}" | cut -d: -f1)"
if [[ -n "${SUDO_USER:-}" ]] && ! grep -qx "${group}" < <(id -nG "${SUDO_USER}" | tr ' ' '\n'); then
  echo "note: ${SUDO_USER} is not in ${group}, so editing the library needs sudo."
  echo "      usermod -aG ${group} ${SUDO_USER} gives it group write, from its next login."
fi

# --- the trees --------------------------------------------------------------
# Podman follows a link at a bind mount's source, so whoever can rename an
# entry in the folder that holds a mounted folder can send its service any
# folder on the VM. So each tree's root and each folder in it that holds a
# mounted one are root's, group PGID, and neither a container nor the
# stack's account can put a link where a folder is bound. CONFIG_ROOT and
# each folder above an app's are 0750, and each app's folder is the
# account's. DATA_ROOT is 2755. Each folder below it that holds another is
# 3775, sticky, so the apps still make and remove their own entries there
# but cannot rename root's. Each folder below those that holds none is
# root's at 2775, where the apps write. A folder in DATA_ROOT itself that
# holds none stays PUID's at 2775: Tdarr's and Dispatcharr's starts give
# theirs back to it, and DATA_ROOT alone keeps it in place. setgid keeps
# everything made in the data tree in the stack's group, and UMASK=002
# keeps it writable. Both trees were the account's on a host installed
# before, so both are walked by file descriptor and never through a link:
# a chown by path would follow one, and hand that account whatever
# directory it names.

# Gives a tree's root, each directory named below it and each between them
# their owners, groups and modes, making what is missing. $1 is the root,
# $2 its uid:gid:mode and $3 that of each directory that holds a named one,
# then each argument a directory relative to the root and its own, as
# rel=uid:gid:mode. Each is opened beneath the one before with O_NOFOLLOW,
# and owned once. A link or a file in a directory's place is passed by, and
# the rest is still given its owner, so one planted link leaves no other
# folder the account's.
own_tree() {
  python3 -I - "$@" <<'TREE'
import os, sys

def spec(text):
    uid, gid, mode = text.split(":")
    return int(uid), int(gid), int(mode, 8)

def own(fd, how):
    os.fchown(fd, how[0], how[1])
    os.fchmod(fd, how[2])

root, level = sys.argv[1], spec(sys.argv[3])
named = {rel: spec(how) for rel, _, how in (arg.rpartition("=") for arg in sys.argv[4:])}
holding = {rel.rsplit("/", n)[0] for rel in named for n in range(1, rel.count("/") + 1)}
top = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
own(top, spec(sys.argv[2]))
done, refused = set(), []
for rel in sorted(named):
    fd, here = os.dup(top), ""
    for name in rel.split("/"):
        here = f"{here}/{name}".lstrip("/")
        try:
            os.mkdir(name, 0o700, dir_fd=fd)
        except FileExistsError:
            pass
        try:
            below = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
        except OSError:
            if here not in refused:
                refused.append(here)
            break
        os.close(fd)
        fd = below
        if here not in done:
            own(fd, level if here in holding else named[here])
            done.add(here)
    os.close(fd)
if refused:
    for here in refused:
        print(f"{root}/{here} is a link or a file, not a directory. Nothing was changed through it.", file=sys.stderr)
    sys.exit("See what replaced each, then run this again.")
TREE
}

# Lidarr's /config/plugins (stacks/vpn.yaml), empty and read-only even to its
# owner, and each renderer's output its readers' alone.
data_dirs=()
config_dirs=(".empty=${PUID}:${PGID}:0555")
while IFS= read -r dir; do
  case "${dir}" in
    "${DATA_ROOT}"/*/*) data_dirs+=("${dir#"${DATA_ROOT}"/}=0:${PGID}:2775") ;;
    "${DATA_ROOT}"/*) data_dirs+=("${dir#"${DATA_ROOT}"/}=${PUID}:${PGID}:2775") ;;
    "${CONFIG_ROOT}"/rendered/*) config_dirs+=("${dir#"${CONFIG_ROOT}"/}=${PUID}:${PGID}:0700") ;;
    "${CONFIG_ROOT}"/*) config_dirs+=("${dir#"${CONFIG_ROOT}"/}=${PUID}:${PGID}:0750") ;;
    *) echo "media_dirs named ${dir}, in neither DATA_ROOT nor CONFIG_ROOT." >&2; exit 1 ;;
  esac
done < <(media_dirs)
mkdir -p -- "${DATA_ROOT}" "${CONFIG_ROOT}"
own_tree "${DATA_ROOT}" "0:${PGID}:2755" "0:${PGID}:3775" "${data_dirs[@]}"
own_tree "${CONFIG_ROOT}" "0:${PGID}:0750" "0:${PGID}:0750" "${config_dirs[@]}"

# One filesystem, or every import is a copy: link() refuses to cross devices,
# and the *arrs then fall back to copying without saying why.
dev_torrents="$(stat -c %d "${DATA_ROOT}/torrents")"
dev_media="$(stat -c %d "${DATA_ROOT}/media")"
if [[ "${dev_torrents}" != "${dev_media}" ]]; then
  echo "${DATA_ROOT}/torrents and ${DATA_ROOT}/media are on different filesystems." >&2
  echo "Hardlinks and atomic moves cannot cross them, so every import would be a" >&2
  echo "full copy. Put both on the one filesystem (docs/01-proxmox.md, storage)." >&2
  exit 1
fi
# A name of its own: every container that mounts the library can make a fixed
# one first, a file to refuse the link or a directory to take it in.
probe="$(mktemp -p "${DATA_ROOT}/torrents")"
probe_link="$(mktemp -u -p "${DATA_ROOT}/media" .hardlink-probe.XXXXXX)"
if ! ln -T "${probe}" "${probe_link}" 2>/dev/null; then
  rm -f "${probe}"
  echo "${DATA_ROOT} does not support hardlinks between torrents/ and media/." >&2
  exit 1
fi
rm -f "${probe}" "${probe_link}"
if [[ "$(stat -c %d "${DATA_ROOT}")" == "$(stat -c %d /)" ]]; then
  echo "note: DATA_ROOT is on the VM's root filesystem. A full library then fills"
  echo "      the disk the OS and the databases need."
fi
if backup_beside_config && [[ -z "${BACKUP_OFFBOX_REMOTE:-}" || -z "${BACKUP_AGE_RECIPIENT:-}" ]]; then
  echo "note: BACKUP_DEST shares CONFIG_ROOT's filesystem, and no off-box copy is set up"
  echo "      (BACKUP_OFFBOX_REMOTE and BACKUP_AGE_RECIPIENT), so one disk failure takes"
  echo "      both, leaving the host's weekly dump at best (docs/01-proxmox.md, section 4)."
fi
# Lidarr's /config/plugins, refused with anything in it, which Lidarr would
# load.
if [[ -n "$(find "${CONFIG_ROOT}/.empty" -mindepth 1 -print -quit)" ]]; then
  echo "${CONFIG_ROOT}/.empty holds files, which Lidarr would load as plugins. Empty it, then run this again." >&2
  exit 1
fi
echo "Trees ready: ${DATA_ROOT} and ${CONFIG_ROOT} are root's, group ${group}, above each folder a service mounts, and ${account} writes below them."

# --- Podman -------------------------------------------------------------------
# Root's settings, where every podman it runs reads them: the containers
# resolve through DNS_SERVERS, the only LAN addresses the firewall lets them
# reach on 53, netavark writes its rules as nftables, beside table inet media,
# and the containers log to the journal (../tools/podman.sh). Running
# containers keep the servers they started with until restarted, which the
# stack step of make reload or make setup does. Its API socket, which speaks
# Docker's API, is what the Dozzle agent's socket proxy reads.
stack_host_prepare
systemctl enable --now --quiet podman.socket

# NVIDIA's card reaches a container through the Container Device Interface,
# from the spec the toolkit's nvidia-cdi-refresh writes at each boot and driver
# upgrade, which compose.gpu-nvidia.yaml's device request names
# (nvidia.com/gpu=all). The gpu step installs and starts it.
if [[ "${COMPOSE_FILE:-}" == *gpu-nvidia* ]] && ! grep -qx 'nvidia.com/gpu=all' < <(nvidia-ctk cdi list 2>/dev/null); then
  echo "COMPOSE_FILE names compose.gpu-nvidia.yaml, and no CDI spec gives Podman nvidia.com/gpu=all: make gpu writes it." >&2
  exit 1
fi

# --- the networks -----------------------------------------------------------
# Each as MEDIA_NETWORKS says, and one that exists held to it. None has a name
# service, for the reason scripts/lib.sh gives.
# What one container on media_direct or media_ingress sends another is
# switched by the bridge, and reaches the firewall's drop only through
# br_netfilter. Loaded at every boot, before the stack starts.
if [[ "$(cat /etc/modules-load.d/media.conf 2>/dev/null)" != *br_netfilter* ]]; then
  printf '%s\n' "# media/: the containers' same-bridge drops need it (scripts/host-prep.sh)" br_netfilter |
    install -D -T -m 0644 /dev/stdin /etc/modules-load.d/media.conf
  echo "Wrote /etc/modules-load.d/media.conf."
fi
modprobe br_netfilter || echo "WARNING: br_netfilter could not be loaded, so containers on media_direct and media_ingress reach their neighbours." >&2

networks_made "${MEDIA_NETWORKS[@]}"

# --- the Dozzle agent's pair --------------------------------------------------
# The gateway's DOZZLE_AGENT_CERT and DOZZLE_AGENT_KEY, copied into .env, each
# the base64 of its DER, written out as PEM where stacks/logs.yaml binds them:
# root's, the key 0600 in a directory 0700, under /etc rather than CONFIG_ROOT,
# whose folders the stack's account owns and which the backup carries in
# plaintext. Each file is replaced by a rename, and only when it differs.
# Without the logs profile, or without a pair, both files go, and Podman then
# refuses to create the agent rather than let it present the pair built into
# its image.
pair_dir=/etc/selfhost-media/dozzle-pair
install -d -o root -g root -m 0755 "$(dirname "${pair_dir}")"
install -d -o root -g root -m 0700 "${pair_dir}"
pair_on=0
profile_on logs && pair_on=1
# From the environment load_env exported, which only root can read in /proc,
# never an argument, which every local account can.
PAIR_ON="${pair_on}" STACK_TOOLS="${STACK_TOOLS}" python3 -I -B - "${pair_dir}" <<'PAIR'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from secretfile import pair
on = os.environ["PAIR_ON"] == "1"
pair(sys.argv[1], *(os.environ.get(k, "") if on else "" for k in ("DOZZLE_AGENT_CERT", "DOZZLE_AGENT_KEY")),
     why="the logs profile is off, or .env holds no pair")
PAIR

# --- gluetun's WireGuard key --------------------------------------------------
# .env's WIREGUARD_PRIVATE_KEY, written out where stacks/vpn.yaml binds it,
# for gluetun to read from /run/secrets before its environment: root's, 0600,
# never gluetun's environment, which container inspect hands to whoever reads
# the API, the gateway's Dozzle through the agent among them. Replaced by a
# rename, and only when it differs, so its date tells setup.sh's stack step
# when gluetun has to be recreated to read it. Without a key it goes, and
# Podman refuses to create gluetun rather than start a tunnel with none.
# The provider's preshared key, WIREGUARD_PRESHARED_KEY, goes the same way to
# its own file, written empty while .env has none, which gluetun reads as no
# key: the bind needs the file either way.
install -d -o root -g root -m 0755 /etc/selfhost-media
# From the environment load_env exported, never an argument.
STACK_TOOLS="${STACK_TOOLS}" python3 -I -B - /etc/selfhost-media <<'WGKEY'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from secretfile import drop, put
key, shared = (os.environ.get(k, "").strip() for k in ("WIREGUARD_PRIVATE_KEY", "WIREGUARD_PRESHARED_KEY"))
if key:
    put(sys.argv[1] + "/wireguard_private_key", (key + "\n").encode(), 0o600)
else:
    drop(sys.argv[1] + "/wireguard_private_key", ".env holds no WIREGUARD_PRIVATE_KEY")
put(sys.argv[1] + "/wireguard_preshared_key", (shared + "\n").encode() if shared else b"", 0o600)
WGKEY

# --- gluetun's server list ----------------------------------------------------
# Where gluetun keeps the provider's servers and their WireGuard keys, which
# choose where the tunnel goes: root's, 0700, outside CONFIG_ROOT, whose
# folders the stack's account owns and could swap a list into. gluetun holds
# no DAC capability, so a folder of anyone else's it could not read. Missing,
# Podman refuses to create gluetun, and make up names this step.
install -d -o root -g root -m 0700 /var/lib/selfhost-media/gluetun

# --- qui's session secret ---------------------------------------------------------
# .env's QUI_SESSION_SECRET, written out where stacks/automation.yaml binds it,
# for qui to read through QUI__SESSION_SECRET_FILE: root's, 0440, its group
# PGID, which qui runs as, and never qui's environment, which inspect hands to
# whoever reads the API. Replaced by a rename, and only when it differs, so its
# date tells setup.sh's stack step when qui has to be recreated to read it.
# Without the qui profile, or without a secret, it goes, and Podman refuses
# to create qui rather than let it make a secret of its own at every start.
qui_file=/etc/selfhost-media/qui_session_secret
qui_on=0
profile_on qui && qui_on=1
# From the environment load_env exported, never an argument.
QUI_ON="${qui_on}" STACK_TOOLS="${STACK_TOOLS}" python3 -I -B - "${qui_file}" "${PGID}" <<'QUISECRET'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from secretfile import drop, put
secret = os.environ.get("QUI_SESSION_SECRET", "").strip() if os.environ["QUI_ON"] == "1" else ""
if secret:
    put(sys.argv[1], (secret + "\n").encode(), 0o440, int(sys.argv[2]))
else:
    drop(sys.argv[1], "the qui profile is off, or .env holds no QUI_SESSION_SECRET")
QUISECRET

# --- the operating system ----------------------------------------------------
# Security updates applied unattended, sudo-rs as sudo, and SSH installed if
# it is not, hardened, and by key alone once an account that can sudo holds
# one: the estate's baseline, which every host runs.
"${STACK_TOOLS}/host-baseline.sh" "${ROOT}"
