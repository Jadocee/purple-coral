# shellcheck shell=bash
# Shared helpers for the host-side scripts. Sourced, never executed.

# Debian gives /usr/sbin, where nft is, to root's PATH alone, in a login and
# in a command ssh runs alike. Steps run as root find it through sudo's
# secure_path, and the operator's checks find it here.
case ":${PATH}:" in *:/usr/sbin:*) ;; *) PATH="${PATH}:/usr/sbin" ;; esac

# .env is a Compose env file, not a shell script. Sourcing it would execute
# anything it contains and expand a doubled '$$' into a process ID, so every
# script parses it literally through here. The gateway's scripts/lib.sh
# carries the same function without the test for '=', so it still exports a
# bare NAME line as NAME=NAME.
load_env() {
  local file="${1:?load_env needs a path}" line key value
  [[ -f "${file}" ]] || { echo "Missing ${file}: copy .env.example" >&2; exit 1; }
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ "${line}" =~ ^[[:space:]]*(#|$) ]] && continue
    [[ "${line}" == *=* ]] || continue
    key="${line%%=*}"
    value="${line#*=}"
    [[ "${key}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    export "${key}=${value}"
  done < "${file}"
}

# The stacks run under root's Podman, each service a unit Quadlet makes from
# the one tools/quadlet.py renders, its environment kept apart
# (../tools/podman.sh). config-render's output, under CONFIG_ROOT/rendered,
# is read by each reader as it starts, so a reader started before its
# render last changed is restarted at the next up (STACK_RENDERED).
# shellcheck disable=SC2034  # read by ../tools/podman.sh
STACK_PROJECT=media STACK_ROOTLESS=0 STACK_ENV_DIR=/etc/selfhost-media/env STACK_RENDERED=1
# shellcheck source=../../tools/podman.sh
source "${ROOT}/../tools/podman.sh" 2>/dev/null || {
  echo "tools/ is not checked out beside this directory, and the stacks run through it:" >&2
  echo "  git -C ${ROOT}/.. sparse-checkout add tools" >&2
  exit 1
}

# Every substitution goes through scripts/render.sh, so the host-side scripts
# and the config-render container cannot drift apart on what a variable means.
render_trees() {
  local root="${1:?}" out="${2:?}"
  shift 2
  RENDER_SRC="${root}/config/templates" RENDER_OUT="${out}" RENDER_TREES="$*" \
    sh "${root}/scripts/render.sh"
}

# The values render.sh writes into table inet media as they stand, and nft -c
# takes a port range or a second address where one belongs: a wider kill
# switch, another host admitted to every published port and to SSH. Their
# rules live here alone, so validate.sh, which fails each line printed, and
# firewall.sh, which refuses to render while there is one, cannot drift
# apart. Reads the environment load_env exported. Prints nothing when all
# five hold.
firewall_values() {
  python3 - <<'FWPY'
import ipaddress, os, re
env, out = os.environ, []
container_range = ipaddress.ip_network("172.30.0.0/16")
def address(name, value, shown):
    try:
        a = ipaddress.IPv4Address(value)
    except ValueError:
        out.append(f"{shown} is not an IPv4 address")
        return
    if a in container_range:
        out.append(f"{name} {a} is inside 172.30.0.0/16, the stack's container networks")
    if not a.is_private:
        out.append(f"{name} {a} is not a private address")
    elif a.is_unspecified or a.is_loopback or a.is_link_local or a.is_reserved:
        out.append(f"{name} {a} is not a LAN host's address: it is unspecified, loopback, link-local or reserved")
if not re.fullmatch(r"[A-Za-z0-9_.-]{1,15}", env.get("LAN_IF", "")):
    out.append(f"LAN_IF={env.get('LAN_IF', '')!r} is not an interface name")
address("PI_LAN_IP", env.get("PI_LAN_IP", ""), f"PI_LAN_IP={env.get('PI_LAN_IP', '')!r}")
for s in env.get("DNS_SERVERS", "").split(","):
    address("DNS_SERVERS", s.strip(), f"DNS_SERVERS entry {s!r}")
try:
    admin = ipaddress.IPv4Network(env.get("ADMIN_SUBNET", ""), strict=True)
    if admin.prefixlen < 24:
        out.append(f"ADMIN_SUBNET {admin} is wider than a /24: SSH would be open to most of the LAN")
except ValueError:
    out.append(f"ADMIN_SUBNET={env.get('ADMIN_SUBNET', '')!r} is not an IPv4 network with its host bits clear")
port = env.get("VPN_ENDPOINT_PORT", "")
if not re.fullmatch(r"[1-9][0-9]{0,4}", port) or int(port) > 65535:
    out.append(f"VPN_ENDPOINT_PORT={port!r} is not a port")
elif port in ("53", "853"):
    out.append(f"VPN_ENDPOINT_PORT {port} is a DNS port: the second kill switch would then let DNS off the VPN bridge")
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
# no accept at all. Reads the environment load_env exported, once
# firewall_values passed. Prints the reason and fails on a value it cannot use.
proxmox_firewall() {
  python3 - <<'PVEFW'
import ipaddress, os, sys
env = os.environ
try:
    vm = ipaddress.IPv4Address(env.get("VM_MEDIA_HOST", ""))
    pi = ipaddress.IPv4Address(env.get("PI_LAN_IP", ""))
    admin = ipaddress.IPv4Network(env.get("ADMIN_SUBNET", ""), strict=True)
    resolvers = [ipaddress.IPv4Address(s.strip()) for s in env.get("DNS_SERVERS", "").split(",") if s.strip()]
except ValueError as e:
    sys.exit(f"cannot render Proxmox's firewall for this VM: {e}")
if not resolvers:
    sys.exit("cannot render Proxmox's firewall for this VM: DNS_SERVERS is empty")
reserved = [ipaddress.ip_network(n) for n in ("0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8",
            "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4", "240.0.0.0/4")]
public = [ipaddress.ip_network("0.0.0.0/0")]
for r in reserved:
    public = [p for n in public
              for p in (n.address_exclude(r) if r.subnet_of(n) else () if n.subnet_of(r) else (n,))]
public = sorted(ipaddress.collapse_addresses(public))
dns = ",".join(map(str, resolvers))
lines = ["[OPTIONS]", "enable: 1", "dhcp: 0", "ipfilter: 1", "macfilter: 1", "ndp: 0", "radv: 0",
         "policy_in: DROP", "policy_out: DROP", "log_level_in: nolog", "log_level_out: info",
         "", "[IPSET ipfilter-net0]", str(vm),
         "", "[RULES]",
         f"IN ACCEPT -source {pi} # the Pi: Traefik, Uptime Kuma, Dozzle and SSH",
         f"IN ACCEPT -source {admin} -p tcp -dport 22 # SSH from the admin range",
         f"IN ACCEPT -source {admin} -p icmp # ping from the admin range",
         f"OUT ACCEPT -dest {dns} -p udp -dport 53 # DNS",
         f"OUT ACCEPT -dest {dns} -p tcp -dport 53 # DNS",
         f"OUT ACCEPT -dest {pi} -p tcp -dport 443 # Authentik through Traefik",
         f"OUT ACCEPT -dest {pi} -p tcp -dport 3128 # Squid, which refuses every destination at home"]
chunks = [public[i:i + 10] for i in range(0, len(public), 10)]
for n, chunk in enumerate(chunks, 1):
    lines.append(f"OUT ACCEPT -dest {','.join(map(str, chunk))} # the internet, {n} of {len(chunks)}")
lines += ["IN DROP # everything else, whatever policy_in says",
          "OUT DROP -log info # everything else, whatever policy_out says"]
print("\n".join(lines))
PVEFW
}

require_root() {
  [[ $EUID -eq 0 ]] || { echo "Run as root." >&2; exit 1; }
}

# A finished archive's name, as backup.sh writes it: never a .partial, a
# staging directory or a file of the operator's. A find -name pattern.
# shellcheck disable=SC2034  # read by backup.sh and backup-push.sh
MEDIA_ARCHIVE='media-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].tar.gz'

# restore.sh writes this when it moves CONFIG_ROOT aside and removes it once
# the stack is back, its databases loaded. In between, the tree is half a
# restore, and its archive would become the newest and, night by night,
# prune the good ones, so backup.sh refuses while it stands and smoke.sh
# names it. A restore that failed leaves it, and running it again finishes.
# shellcheck disable=SC2034  # read by backup.sh, restore.sh and smoke.sh
MEDIA_RESTORE_STATE=/var/lib/selfhost-media/restore-unfinished

# Refuses a BACKUP_DEST whose filesystem /etc/fstab mounts and is not mounted
# now. Its disk missing at boot, nofail leaves the empty directory beneath it,
# on the VM's own disk: the timer's archives would fill that disk, and a drill
# or a restore would find none there (docs/decisions.md).
require_backup_dest() {
  local target
  while read -r target; do
    [[ "${target}" == /* && "${target}" != / && "${BACKUP_DEST%/}/" == "${target%/}/"* ]] || continue
    mountpoint -q "${target}" ||
      { echo "${target}, where /etc/fstab mounts BACKUP_DEST's filesystem, is not mounted. Nothing was done: make storage mounts it." >&2; exit 1; }
  done < <(findmnt -s -n -l -o TARGET 2>/dev/null)
  return 0
}

# One backup, drill or restore at a time, and what a run killed outright left
# in BACKUP_DEST removed once the lock is held. Each makes its working files
# there, a backup its .staging-* and media-*.tar.gz.partial and a drill or a
# restore its .unpack-*, and removes them in an EXIT trap, which a run ended
# by SIGKILL or a power cut never reaches. The lock is held while any process
# that inherited it runs, a tar outliving its killed script included, so a
# file found while holding it is no live run's. Under /run, at 0700, where
# only root can make anything: an account that could open the file could
# hold the lock. Waits up to $1 minutes for the run that holds it. 0 refuses
# at once.
backup_lock() {
  local minutes="$1" dir=/run/selfhost-media f why
  local -a left
  install -d -m 0700 "${dir}" 2>/dev/null ||
    { echo "Cannot create ${dir} for the lock a backup, a drill and a restore share. Nothing was written." >&2; exit 1; }
  exec 8>"${dir}/backup.lock"
  if ! flock -n 8; then
    (( minutes > 0 )) ||
      { echo "A backup, a drill or another restore holds ${dir}/backup.lock. Try again once it has finished." >&2; exit 1; }
    echo "A backup, a drill or a restore holds ${dir}/backup.lock. Waiting up to ${minutes} minutes for it to finish."
    flock -w $(( minutes * 60 )) 8 ||
      { echo "${dir}/backup.lock is still held after ${minutes} minutes. Nothing was written." >&2; exit 1; }
  fi
  [[ -d "${BACKUP_DEST}" ]] || return 0
  mapfile -d '' -t left < <(find "${BACKUP_DEST}" -mindepth 1 -maxdepth 1 \
    \( -name '.staging-*' -o -name 'media-*.tar.gz.partial' -o -name '.unpack-*' \) -printf '%f\0')
  for f in "${left[@]}"; do
    why="left by a run killed outright"
    [[ ! -L "${BACKUP_DEST}/${f}" ]] || why="a link, removed as one: no run makes a link there"
    rm -rf -- "${BACKUP_DEST:?}/${f}"
    echo "swept ${f}, ${why}"
  done
}

# The declared networks: name | subnet | dynamic range | internal | bridge.
#
# The bridge name is pinned because the firewall accepts and drops container
# traffic by interface name, and Podman's own podman<n> follows the order
# networks are made in. Bridge names stay under 15 characters, the kernel's
# limit. The dynamic range leaves the bottom of each subnet for fixed
# addresses, so no container Podman addresses itself can inherit one: the
# firewall's Authentik exceptions are keyed on Jellyfin's 172.30.1.96,
# Aurral's 172.30.1.97, Audiobookshelf's 172.30.1.98 and Homarr's and qui's
# 172.30.2.75 and .76. Each service on media_apps holds one there too, the
# address the stacks' extra_hosts give its name.
#
# None has a name service. Podman's, aardvark-dns, answers on an internal
# network for its containers alone, and NXDOMAIN for any other name, which
# ends the lookup for an app that also asks the internet's names, Jellyfin's
# metadata among them. On any other network it asks upstream from the host,
# where the firewall cannot tell which container asked. So each container
# asks DNS_SERVERS from its own address, through the forward chain, as under
# Docker, and finds its neighbours by the hosts lines stacks/vpn.yaml
# explains. validate.sh compares this list with the stacks, with each network
# Podman holds and with the firewall template.
# shellcheck disable=SC2034  # read by every script that sources this file
MEDIA_NETWORKS=(
  "media_vpn|172.30.0.0/24|172.30.0.128/25|false|media-vpn"
  "media_direct|172.30.1.0/24|172.30.1.128/25|false|media-direct"
  "media_ingress|172.30.2.0/24|172.30.2.128/25|false|media-ingress"
  "media_apps|172.30.3.0/24|172.30.3.128/25|true|media-apps"
  "media_db|172.30.4.0/24|172.30.4.128/25|true|media-db"
)

# The services that talk to indexers, trackers, subtitle sites or IPTV
# providers, and so belong in gluetun's namespace (AGENTS.md, invariant 3): out
# of it, one reaches them from the home address. Dispatcharr's Postgres and
# Valkey are there too, where its web container and Celery reach them on
# loopback. Named here because membership read from the stacks alone cannot
# miss a service moved out of it: validate.sh compares this list with the
# namespace both ways, and smoke.sh fails one running outside it.
# shellcheck disable=SC2034  # read by validate.sh and smoke.sh
MEDIA_TUNNELLED=(qbittorrent sabnzbd slskd prowlarr flaresolverr sonarr radarr lidarr bookshelf bazarr autobrr
                 dispatcharr dispatcharr-celery dispatcharr-db dispatcharr-cache)

# Every Compose profile a service carries. validate.sh refuses any other name
# in COMPOSE_PROFILES, where a typo starts nothing and says nothing, and holds
# the invariants to the model with all of these on. homarr.sh refuses a
# declared entry whose profile is not here.
# shellcheck disable=SC2034  # read by validate.sh and homarr.sh
KNOWN_PROFILES="flaresolverr subtitles requests unpack declutter music books autobrr stats profilarr tdarr iptv janitorr homarr logs qui usenet soulseek aurral ollama audiobooks"

# What qBittorrent.conf would not keep in QBITTORRENT_USER as written, as a
# Python pattern. seed.sh says why. Here so that validate.sh, the gate, refuses
# what the seed step refuses in every mode.
# shellcheck disable=SC2034  # read by validate.sh and seed.sh
QBT_USER_REFUSED='[,;="\\\x00-\x1f]|^[@\s]|\s$'

# The trees every container expects to find. Podman refuses a bind-mount
# source that does not exist, so host-prep.sh makes each, config-render's
# output among them, as it could make none in a folder root owns.
media_dirs() {
  printf '%s\n' \
    "${DATA_ROOT}/torrents/tv" "${DATA_ROOT}/torrents/movies" \
    "${DATA_ROOT}/torrents/music" "${DATA_ROOT}/torrents/books" \
    "${DATA_ROOT}/torrents/manual" "${DATA_ROOT}/torrents/aurral" \
    "${DATA_ROOT}/usenet/incomplete" "${DATA_ROOT}/usenet/complete" \
    "${DATA_ROOT}/usenet/complete/aurral" \
    "${DATA_ROOT}/soulseek/incomplete" "${DATA_ROOT}/soulseek/downloads" \
    "${DATA_ROOT}/media/tv" "${DATA_ROOT}/media/movies" \
    "${DATA_ROOT}/media/music" "${DATA_ROOT}/media/books" \
    "${DATA_ROOT}/media/aurral" \
    "${DATA_ROOT}/transcode" "${DATA_ROOT}/recordings"
  local app
  for app in qbittorrent sabnzbd slskd soularr prowlarr sonarr radarr lidarr \
             bookshelf bazarr autobrr dispatcharr jellyfin seerr homarr profilarr qui \
             decluttarr/logs janitorr/logs tdarr/server tdarr/configs tdarr/logs \
             jellystat-db aurral audiobookshelf/config audiobookshelf/metadata ollama \
             rendered/decluttarr rendered/unpackerr \
             rendered/janitorr rendered/slskd rendered/soularr; do
    printf '%s\n' "${CONFIG_ROOT}/${app}"
  done
}

# Whether a Compose profile is in COMPOSE_PROFILES, as Compose would read it.
# validate.sh allows the variable to be absent, which means none.
profile_on() {
  local enabled="${COMPOSE_PROFILES:-}"
  [[ ",${enabled// /}," == *",${1:?},"* ]]
}

# The keys Janitorr's configuration needs and .env does not hold yet, one a
# line: the jellyfin and firstrun steps make them, after the stack step.
janitorr_waits() {
  local k
  profile_on janitorr || return 0
  for k in JELLYFIN_API_KEY SEERR_API_KEY JELLYSTAT_API_KEY; do
    [[ "${k}" != SEERR_API_KEY ]] || profile_on requests || continue
    [[ "${k}" != JELLYSTAT_API_KEY ]] || profile_on stats || continue
    [[ -n "${!k:-}" ]] || echo "${k}"
  done
}

# Jellyfin back from a restart: its healthcheck passing, within five minutes.
jellyfin_wait_healthy() {
  local _
  for _ in $(seq 1 60); do
    [[ "$(pm inspect -f '{{.State.Health.Status}}' media-jellyfin 2>/dev/null)" == healthy ]] && return 0
    sleep 5
  done
  echo "FAIL  media-jellyfin did not come back healthy within five minutes: ../tools/stack.sh . logs jellyfin" >&2
  return 1
}

# One SHA-256 over every assembly in a plugin's directory, each with its path,
# and over every link there, by where it points. Jellyfin's account owns the
# directory and can change it while it is read, so nothing in it is followed
# or waited on: each entry is opened from its directory's descriptor, never
# through a link and without blocking, and read only if it is then a regular
# file, to the size it had then and no more than 64 MiB. Jellyfin loads every
# .dll in the tree, not only the plugin's own (PluginManager.cs,
# TryGetPluginDlls), and reports the version the assembly itself declares.
# Given a base, root's, the path below it is walked a directory at a time,
# following no link either: a link in the middle, data or plugins replaced
# by one, would have root read a tree Jellyfin does not load, and reads as
# unreadable, so no pin matches it.
#   plugin_assemblies <dir> [base]
plugin_assemblies() {
  python3 - "$1" "${2:-}" <<'PY'
import hashlib, os, stat, sys
flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
def kind(mode):
    return {stat.S_IFDIR: b"d", stat.S_IFCHR: b"c", stat.S_IFBLK: b"b", stat.S_IFIFO: b"p",
            stat.S_IFSOCK: b"s", stat.S_IFREG: b"f"}.get(stat.S_IFMT(mode), b"U")
def walk_down(path, base):
    rel = os.path.relpath(path, base)
    if rel == os.pardir or rel.startswith(os.pardir + os.sep):
        raise OSError("outside its base")
    fd = os.open(base, os.O_RDONLY | os.O_DIRECTORY)
    for part in ([] if rel == os.curdir else rel.split(os.sep)):
        try:
            down = os.open(part, flags | os.O_DIRECTORY, dir_fd=fd)
        finally:
            os.close(fd)
        fd = down
    return fd
listed, summed = [], []
try:
    if sys.argv[2]:
        todo = [(walk_down(sys.argv[1], sys.argv[2]), b".")]
    else:
        todo = [(os.open(sys.argv[1], flags | os.O_DIRECTORY), b".")]
except OSError:
    todo, listed = [], [b"? . "]
while todo:
    fd, top = todo.pop()
    try:
        names = os.listdir(fd)
    except OSError:
        names = []
        listed.append(b"? " + top + b" ")
    for name in names:
        path = top + b"/" + os.fsencode(name)
        dll = path[-4:].lower() == b".dll"
        try:
            mode = os.lstat(name, dir_fd=fd).st_mode
            if stat.S_ISLNK(mode):
                listed.append(b"l " + path + b" " + os.fsencode(os.readlink(name, dir_fd=fd)))
            elif stat.S_ISDIR(mode):
                todo.append((os.open(name, flags | os.O_DIRECTORY, dir_fd=fd), path))
                if dll:
                    listed.append(b"d " + path + b" ")
            elif dll and not stat.S_ISREG(mode):
                listed.append(kind(mode) + b" " + path + b" ")
            elif dll:
                f = os.open(name, flags, dir_fd=fd)
                try:
                    st = os.fstat(f)
                    if not stat.S_ISREG(st.st_mode) or st.st_size > 64 << 20:
                        listed.append(b"%s %s %d" % (kind(st.st_mode), path, st.st_size))
                        continue
                    digest, left = hashlib.sha256(), st.st_size
                    while left > 0 and (chunk := os.read(f, min(left, 1 << 20))):
                        digest.update(chunk)
                        left -= len(chunk)
                    summed.append((path, digest.hexdigest().encode()))
                finally:
                    os.close(f)
        except OSError:
            listed.append(b"? " + path + b" ")
    os.close(fd)
# In the form the pins were taken in: find's '%y %p %l' lines, then sha256sum's.
lines = [line + b"\n" for line in sorted(listed)] + [h + b"  " + p + b"\n" for p, h in sorted(summed)]
print(hashlib.sha256(b"".join(lines)).hexdigest())
PY
}

# A Jellyfin plugin from its release archive at the pinned version, refused
# unless the archive matches the pinned SHA-256: a plugin runs inside Jellyfin
# with all of its access, and a catalogue checks only an MD5 from a manifest
# its own publisher writes. What is installed is held to a second pin, its
# assemblies' (plugin_assemblies), on every run, since the archive's is
# checked only as it is downloaded. Every other version of the plugin is
# removed. Returns 0 when the pinned build is in place, 10 when it was
# installed now and Jellyfin must restart to load it, and 1 when it is missing
# or another build (check) or could not be installed.
#   jellyfin_plugin <check|converge> <plugins dir> <name> <version> <sha256> <url> <dll> <assemblies sha256>
jellyfin_plugin() {
  local mode="$1" plugins="$2" name="$3" version="$4" sha256="$5" url="$6" dll="$7" assemblies="$8"
  local dir="${plugins}/${name}_${version}" tmp got other="" base="" at part link=""
  local -a parts=()
  # Below CONFIG_ROOT, Jellyfin's account owns every directory on the way,
  # and could make one a link: each is looked at, none followed.
  if [[ "${dir}" == "${CONFIG_ROOT%/}"/* ]]; then
    base="${CONFIG_ROOT%/}"
    at="${base}"
    IFS=/ read -ra parts <<< "${dir#"${base}"/}"
    for part in "${parts[@]}"; do
      at+="/${part}"
      if [[ -L "${at}" ]]; then link="${at}"; break; fi
    done
  elif [[ -L "${dir}" ]]; then
    link="${dir}"
  fi
  if [[ -n "${link}" ]]; then
    echo "FAIL  ${link} is a link, which Jellyfin's account could point at a tree Jellyfin does not load: nothing under it" \
         "was read or installed. Make it a directory again, then sudo ./scripts/${0##*/}"
    return 1
  fi
  if [[ -f "${dir}/${dll}" ]]; then
    if [[ "$(plugin_assemblies "${dir}" "${base}")" == "${assemblies}" ]]; then
      echo "OK    the ${name} plugin ${version} is installed, its assemblies the pinned build's"
      return 0
    fi
    other="its assemblies are not the pinned build's"
  fi
  if [[ "${mode}" == check ]]; then
    echo "FAIL  the ${name} plugin ${version} ${other:+is installed, but }${other:-is not installed}: sudo ./scripts/${0##*/}"
    return 1
  fi
  [[ -z "${other}" ]] || echo "      the ${name} plugin ${version} in place: ${other}. Installing it again"
  tmp="$(mktemp -d)"
  if ! curl -fsSL --max-time 120 -o "${tmp}/plugin.zip" "${url}"; then
    echo "FAIL  the ${name} plugin ${version} could not be downloaded from ${url}" >&2
  elif ! printf '%s  %s\n' "${sha256}" "${tmp}/plugin.zip" | sha256sum -c --status; then
    echo "FAIL  the ${name} plugin download does not match the pinned SHA-256. Nothing was installed" >&2
  elif python3 - "${tmp}/plugin.zip" "${tmp}/plugin" "${dll}" <<'PY'
import sys, zipfile
archive = zipfile.ZipFile(sys.argv[1])
for name in archive.namelist():
    if name.startswith("/") or ".." in name.split("/"):
        sys.exit("FAIL  refusing to extract %s" % name)
if sys.argv[3] not in archive.namelist():
    sys.exit("FAIL  the archive holds no %s. Nothing was installed" % sys.argv[3])
archive.extractall(sys.argv[2])
PY
  then
    got="$(plugin_assemblies "${tmp}/plugin")"
    if [[ "${got}" != "${assemblies}" ]]; then
      echo "FAIL  the ${name} plugin archive matches its pinned SHA-256, but its assemblies hash to ${got}," \
           "not the pinned ${assemblies}, so nothing was installed" >&2
      rm -rf "${tmp}"
      return 1
    fi
    # Owner and modes are set here, where only root can reach. The rest runs
    # as Jellyfin's account, which owns the plugins directory and so whatever
    # is planted there: a link it planted leads nowhere it could not already
    # write. It starts in the plugins directory's parent, so it needs no way
    # through the directories above. A step that fails takes the half-copied
    # plugin with it, since the next run takes the DLL's presence as the
    # install, and as the callers test this function's status, errexit is
    # off in here.
    chown -R "${PUID}:${PGID}" "${tmp}"
    chmod -R u=rwX,g=rX,o= "${tmp}/plugin"
    # shellcheck disable=SC2016  # the inner shell's $1 to $4
    if (cd -- "${plugins%/*}" && setpriv --reuid="${PUID}" --regid="${PGID}" --clear-groups -- sh -c '
          install -d -m 0750 "$1" &&
          find "$1" -mindepth 1 -maxdepth 1 -name "$2_*" -exec rm -rf {} + &&
          mv -T "$3" "$1/$4" || { rm -rf "$1/$4"; exit 1; }' sh "${plugins##*/}" "${name}" "${tmp}/plugin" "${dir##*/}"); then
      rm -rf "${tmp}"
      echo "SET   the ${name} plugin ${version}, checked against its pinned SHA-256"
      return 10
    fi
    echo "FAIL  the ${name} plugin ${version} could not be put in ${plugins}, so nothing was installed" >&2
  fi
  rm -rf "${tmp}"
  return 1
}
