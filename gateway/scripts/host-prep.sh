#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"
command -v podman >/dev/null || { echo "Podman is missing: the packages step installs it." >&2; exit 1; }

# name | subnet | dynamic range | internal | bridge interface name
#
# The bridge name is pinned rather than left to Podman, whose podman<n>
# follows the order networks are made in. gateway.nft accepts container
# traffic by interface NAME, so the name has to be a declared fact in two
# places that validate.sh can compare, not a value derived at runtime. Keep
# them under 15 characters: that is IFNAMSIZ-1, and the kernel refuses
# anything longer. The dynamic range leaves the bottom of each subnet for
# fixed addresses, so no container Podman addresses itself can take one:
# Unbound's 172.28.1.53, and each a neighbour finds by its hosts lines. No
# network has a name service, for the reason the Podman step below gives.
NETWORKS=(
  "gw_edge|172.28.0.0/24|172.28.0.128/25|false|gw-edge"
  "gw_dns|172.28.1.0/24|172.28.1.128/25|false|gw-dns"
  "gw_identity|172.28.2.0/24|172.28.2.128/25|true|gw-identity"
  "gw_socket|172.28.3.0/24|172.28.3.128/25|true|gw-socket"
  "gw_security|172.28.4.0/24|172.28.4.128/25|false|gw-security"
  "gw_ddns|172.28.5.0/24|172.28.5.128/25|false|gw-ddns"
  "gw_logs|172.28.6.0/24|172.28.6.128/25|true|gw-logs"
  "gw_dozzle|172.28.7.0/24|172.28.7.128/25|false|gw-dozzle"
)

VOLUMES=(
  gw_traefik_conf
  gw_traefik_acme
  gw_traefik_logs
  gw_crowdsec_config
  gw_crowdsec_data
  gw_squid_conf
  gw_squid_cache
  gw_adguard_work
  gw_adguard_conf
  gw_authentik_db
  gw_authentik_media
  gw_authentik_templates
  gw_wg_easy
  gw_vector_conf
  gw_vector_data
  gw_logs_archive
  gw_uptime_kuma
  gw_ntfy
  gw_dashboard_socket
  gw_dashboard_security
  gw_dashboard_hardware
  gw_dashboard_updates
  gw_dozzle_socket
)

# --- Podman -------------------------------------------------------------------
# Root's settings, where every podman it runs reads them (../tools/podman.sh).
# Changing them restarts nothing: a running container keeps what it started
# with until the stack step restarts it, as it does every container started
# before the file last changed.
#
# Containers get resolvers of their own, the public ones. Left to this host's
# they would inherit 'timeout:1 attempts:1' from the file below and give up
# after one, and ask AdGuard first, which serves nothing on a fresh install
# until its wizard is done: CrowdSec's first start failed on that. No
# container needs the *.DOMAIN rewrite, and Squid pins AdGuard itself. No
# network has a name service: Podman's, aardvark-dns, answers NXDOMAIN on an
# internal network for any name but its containers', which ends the lookup for
# Traefik, on four networks, three of them internal, and on any other network
# asks upstream from this host, where the firewall cannot tell which container
# asked. So each container asks these from its own address, through the
# forward chain, and finds the neighbours it dials by the hosts lines its
# stack gives it. netavark writes its rules as nftables, beside table inet
# gateway, and the containers log to the journal, capped below.
STACK_DNS_SERVERS=1.1.1.1,9.9.9.9 STACK_DNS_OPTIONS=edns0,timeout:5,attempts:2 stack_host_prepare
# Its API, which speaks Docker's, and which the socket proxies serve:
# Traefik's provider and Vector through docker-socket-proxy, Homepage and
# Dozzle through their own.
systemctl enable --now --quiet podman.socket

# What every container writes, in the journal, which Vector reads through the
# API and archives, held near what Docker's json-file gave them together:
# 10 MB three times each. The cap counts on the disk alone, where the baseline
# at the end of this script keeps the journal, as Raspberry Pi OS would not.
mkdir -p /etc/systemd/journald.conf.d
cat >/etc/systemd/journald.conf.d/60-gateway.conf <<'JOURNAL'
[Journal]
SystemMaxUse=512M
JOURNAL
systemctl restart systemd-journald 2>/dev/null || true

# Each network as NETWORKS says, and one that exists held to it: Podman
# changes none of these on a network that has been made (../tools/podman.sh).
# IPv4 alone: a network Podman makes has IPv6 only when asked.
# Each network's default route ranked by name, so a container on two that
# are not internal leaves by the first, as it did under Docker
# (../tools/podman.sh, stack_route_metric).
names=()
for entry in "${NETWORKS[@]}"; do names+=("${entry%%|*}"); done
for entry in "${NETWORKS[@]}"; do
  IFS='|' read -r name subnet range internal bridge <<<"$entry"
  stack_network "${name}" "${subnet}" "${range}" "${internal}" "${bridge}" false \
    "$(stack_route_metric "${name}" "${names[@]}")"
done

# AdGuard's two are root's from the start. It runs as root with no capability
# but binding 53, and its image's directories are nobody's, so a volume
# Podman gave their owner would stop it at its first start
# (../tools/podman.sh, stack_volume). ntfy's is 2586's, the account it runs
# as, which its image has no directory for.
for vol in "${VOLUMES[@]}"; do
  case "${vol}" in
    gw_adguard_work|gw_adguard_conf) stack_volume "${vol}" 0:0 ;;
    gw_ntfy) stack_volume "${vol}" 2586:2586 ;;
    *) stack_volume "${vol}" ;;
  esac
done

# AdGuard checks its work directory at every start and warns unless it is 0700
# (v1.0.3 internal/permcheck), but never tightens it on a fresh install, so
# this does. stacks/dns.yaml mounts the volume with nocopy so that it survives
# the first start.
chmod 0700 "$(volume_path gw_adguard_work)"

# Authentik keeps uploads below /data/media, and its image links that to /media
# (2026.11.1's lifecycle/container/Dockerfile), outside the volume.
# stacks/identity.yaml mounts gw_authentik_media nocopy so the link is never
# copied in, which also leaves the volume's root to root: it is given to the
# image's user, 1000, which creates /data/media itself.
authentik_media="$(volume_path gw_authentik_media)"
chown 1000:1000 "${authentik_media}"

# The admin dashboard's Security group reads a summary of CrowdSec that
# Homepage serves itself from gw_dashboard_security. Homepage serves only the
# files that directory held when it started, and answers 404 for one written
# later, so a placeholder is there before the stack step starts it, until
# gateway-crowdsec-summary.timer writes the first real summary.
"${ROOT}/scripts/crowdsec-summary.sh" --seed
# The same for the Hardware group's summary of the Pi's temperature and
# throttling, in gw_dashboard_hardware, until gateway-hardware-summary.timer
# writes it, and for the Updates group's summary of the pins, in
# gw_dashboard_updates, until gateway-updates-summary.timer writes it.
"${ROOT}/scripts/hardware-summary.sh" --seed
"${ROOT}/scripts/updates-summary.sh" --seed

# AdGuard's look (stacks/dns.yaml, adguard-theme): the directory
# gw-adguard-theme serves, which it binds with create_host_path off, holding
# the theme under its own name, which its health check asks for. Root's,
# readable by all, since busybox serves it as nobody. adguard-setup.sh adds
# it under the names of AdGuard's two stylesheets once AdGuard answers.
# Replaced by a rename, and only when it differs.
theme_dir=/var/lib/gateway-adguard-theme
install -d -o root -g root -m 0755 "${theme_dir}"
if ! cmp -s "${ROOT}/config/static/adguard/theme/adguard-theme.css" "${theme_dir}/adguard-theme.css"; then
  install -o root -g root -m 0644 "${ROOT}/config/static/adguard/theme/adguard-theme.css" \
    "${theme_dir}/.adguard-theme.css.new"
  mv -f "${theme_dir}/.adguard-theme.css.new" "${theme_dir}/adguard-theme.css"
fi

# Where gw-waker's page leaves its request to wake the Proxmox host, which
# gateway-wake.path watches (scripts/schedule.sh): nobody's, as the page runs,
# and 0700. The file is made here too, so that the path unit has a file to
# watch from the start. The waker binds the directory with create_host_path off.
# It is made through the folder's descriptor and given its owner and mode
# through its own, never by install, which sets the mode by path once the file
# is made: a link the waker put in its place meanwhile would take that mode to
# the file it names.
install -d -o 65534 -g 65534 -m 0700 /var/lib/gateway-wake
python3 -I - <<'REQUEST'
import os
folder = os.open("/var/lib/gateway-wake", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
try:
    fd = os.open("request", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
except FileExistsError:
    pass
else:
    os.fchown(fd, 65534, 65534)
    os.fchmod(fd, 0o600)
    os.close(fd)
finally:
    os.close(folder)
REQUEST

# The pair Dozzle and its agents authenticate each other with
# (scripts/dozzle-pair.sh), from .env's DOZZLE_AGENT_CERT and DOZZLE_AGENT_KEY,
# each the base64 of its DER, written out as PEM where stacks/observability.yaml
# binds it: root's, the key 0600 in a directory 0700, never Dozzle's
# environment, which Traefik and Vector read through container inspect. Each
# file is replaced by a rename, and only when it differs. With no pair in .env
# both go, and Dozzle presents its image's own pair, which no agent accepts.
# The directory is made either way: Dozzle binds it with create_host_path off.
pair_dir=/etc/selfhost-gateway/dozzle-pair
install -d -o root -g root -m 0755 "$(dirname "${pair_dir}")"
install -d -o root -g root -m 0700 "${pair_dir}"
# From the environment load_env exported, which only root can read in /proc,
# never an argument, which every local user can.
python3 -I - "${pair_dir}" <<'PAIR'
import base64, os, sys
folder = sys.argv[1]
cert, key = os.environ.get("DOZZLE_AGENT_CERT", ""), os.environ.get("DOZZLE_AGENT_KEY", "")
modes = {"cert.pem": 0o644, "key.pem": 0o600}
if not (cert and key):
    for name in modes:
        path = os.path.join(folder, name)
        if os.path.lexists(path):
            os.unlink(path)
            print("Removed %s: .env holds no pair." % path)
    sys.exit(0)
def pem(value, kind):
    body = base64.b64encode(base64.b64decode(value, validate=True)).decode()
    lines = "\n".join(body[i:i + 64] for i in range(0, len(body), 64))
    return ("-----BEGIN %s-----\n%s\n-----END %s-----\n" % (kind, lines, kind)).encode()
want = {"cert.pem": pem(cert, "CERTIFICATE"), "key.pem": pem(key, "PRIVATE KEY")}
for name, mode in modes.items():
    path = os.path.join(folder, name)
    try:
        with open(path, "rb") as fh:
            if fh.read() == want[name] and os.lstat(path).st_mode & 0o7777 == mode:
                continue
    except OSError:
        pass
    staged = path + ".writing"
    if os.path.lexists(staged):
        os.unlink(staged)
    with os.fdopen(os.open(staged, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode), "wb") as fh:
        fh.write(want[name])
    os.chmod(staged, mode)
    os.replace(staged, path)
    print("Wrote %s." % path)
PAIR

# The secrets Authentik, its Postgres and Traefik read from files, so that
# whatever starts them next finds them (scripts/secret-files.sh).
"${ROOT}/scripts/secret-files.sh"

# CrowdSec bind-mounts its rendered whitelist as a single file, so the file has
# to exist before anything creates that container: Podman refuses a bind whose
# source is missing, and config-render only runs at start. It is re-rendered
# on every up regardless.
#
# Rendered aside and installed only where it differs. The stack step takes a
# reader started after its files were last written to have read them, so an
# identical file rewritten here, on every reload, had it recreate CrowdSec at
# the first reload after each reboot or restart, for nothing.
mkdir -p "${ROOT}/config/rendered/crowdsec"
whitelist="$(mktemp -d "${ROOT}/config/rendered/.crowdsec.XXXXXX")"
trap 'rm -rf "${whitelist}"' EXIT
# Explicit, not left to set -e: the prune below would take the live whitelist
# with it if a failed render ever carried on.
render_trees "${ROOT}" "${whitelist}" crowdsec >/dev/null || exit 1
# What render.sh would have pruned first: a file with no template behind it.
for existing in "${ROOT}/config/rendered/crowdsec"/*; do
  if [[ -f "${existing}" && "${existing}" != *.rendering && ! -e "${whitelist}/crowdsec/${existing##*/}" ]]; then
    rm -f "${existing}"
  fi
done
for staged in "${whitelist}"/crowdsec/*; do
  [[ -f "${staged}" ]] || continue
  dest="${ROOT}/config/rendered/crowdsec/${staged##*/}"
  if ! cmp -s "${staged}" "${dest}" || [[ "$(stat -c %a "${staged}")" != "$(stat -c %a "${dest}")" ]]; then
    mv -f "${staged}" "${dest}"
  fi
done
rm -rf "${whitelist}"

# ip_nonlocal_bind is load-bearing with failover on: AdGuard publishes on
# DNS_VIP, which the standby holds whenever this Pi is not MASTER, and rootful
# Podman binds every published address, so that nothing else can take it.
# Without it that bind fails and the container, PI_LAN_IP:53 included, does
# not start. Set with failover off too, so turning
# it on is not a trap. The cost is that a mistyped address in a publish no
# longer fails loudly. make smoke checks PI_LAN_IP is really on LAN_IF for that.
#
# IPv6 is off end to end (AGENTS.md §5), and gateway.nft's rules were written
# for IPv4 though its table sees both, so the Pi routes none. Nothing here
# needs it: wg-easy runs with DISABLE_IPV6, and netavark turns it on only for
# a network with IPv6, which none here has. Setting all sets default too
# (addrconf_fixup_forwarding, Linux 6.12).
cat >/etc/sysctl.d/99-gateway.conf <<'SYSCTL'
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=0
net.ipv4.conf.all.src_valid_mark=1
net.ipv4.ip_nonlocal_bind=1
net.core.rmem_max=2500000
net.core.wmem_max=4194304
SYSCTL
sysctl --system >/dev/null

# Where systemd-resolved runs, its stub is switched off so that this host
# resolves through the file below and nothing else. Debian has shipped it as a
# package of its own since bookworm and Raspberry Pi OS does not install it, so
# there it is skipped, and a drop-in left by an earlier run is removed rather
# than kept as configuration for a service that does not exist.
RESOLVED_DROPIN=/etc/systemd/resolved.conf.d/99-gateway.conf
if [[ "$(systemctl show -p LoadState --value systemd-resolved.service 2>/dev/null)" == loaded ]]; then
  mkdir -p "$(dirname "${RESOLVED_DROPIN}")"
  printf '[Resolve]\nDNSStubListener=no\n' >"${RESOLVED_DROPIN}"
  systemctl try-restart systemd-resolved ||
    echo "WARNING: systemd-resolved did not restart; /etc/resolv.conf is written below regardless" >&2
else
  rm -f "${RESOLVED_DROPIN}"
fi

# NetworkManager, Raspberry Pi OS's default, rewrites /etc/resolv.conf on every
# lease or link event unless told the file is not its own.
if [[ -d /etc/NetworkManager ]]; then
  mkdir -p /etc/NetworkManager/conf.d
  printf '[main]\ndns=none\n' >/etc/NetworkManager/conf.d/90-gateway-dns.conf
  systemctl reload NetworkManager 2>/dev/null || true
fi

# The Pi resolves through its own AdGuard, then, when failover is configured,
# the standby's, which holds the same rewrite, so an AdGuard restart here costs
# one second rather than every internal name. The public line is the last
# resort and it is load-bearing, not optional: before the stack exists the Pi
# cannot pull the images that would answer it, and after a long power cut a
# stale clock fails DNSSEC on every resolver here, so only this line lets
# anything resolve until NTP (by address, below) catches up. 'timeout:1' keeps
# it out of normal operation, where it would resolve internal names to public
# addresses. It is this host's list only: containers never see it or its
# options, since Podman's settings above give them their own.
rm -f /etc/resolv.conf
{
  echo "nameserver ${PI_LAN_IP}"
  if [[ -n "${STANDBY_LAN_IP:-}" ]]; then
    echo "nameserver ${STANDBY_LAN_IP}"
  fi
  echo "nameserver 1.1.1.1"
  echo "options edns0 trust-ad timeout:1 attempts:1"
} >/etc/resolv.conf

# NTP by address, so the clock recovers without DNS: Unbound validates DNSSEC,
# and after a long power-off its signatures fail against the stale clock until
# NTP has run. time.cloudflare.com and time.google.com, resolved 2026-09-26.
mkdir -p /etc/systemd/timesyncd.conf.d
cat >/etc/systemd/timesyncd.conf.d/60-gateway.conf <<'NTP'
[Time]
FallbackNTP=162.159.200.1 162.159.200.123 216.239.35.0 216.239.35.4
NTP
systemctl restart systemd-timesyncd 2>/dev/null || true

modprobe wireguard || true
echo wireguard >/etc/modules-load.d/wireguard.conf

# --- the radios ---------------------------------------------------------------
# The Pi serves the LAN by its cable, LAN_IF, alone. Wi-Fi, which the Imager
# offers to set up, would put a second interface in LAN_SUBNET that answers ARP
# for the Pi's addresses where gateway.nft grants nothing, and Bluetooth has no
# job here. Both draw power at idle. Under an explicit [all], as an overlay
# after a model filter such as [cm5] applies to that model alone.
CONFIG=/boot/firmware/config.txt
if [[ "${LAN_IF}" == wl* ]]; then
  echo "note: LAN_IF is ${LAN_IF}, the Wi-Fi, so the radios are left on."
elif [[ -f "${CONFIG}" ]]; then
  radios=()
  for overlay in dtoverlay=disable-wifi dtoverlay=disable-bt; do
    grep -qx "${overlay}" "${CONFIG}" || radios+=("${overlay}")
  done
  if (( ${#radios[@]} > 0 )); then
    cp "${CONFIG}" "${CONFIG}.$(date +%Y%m%d%H%M%S).bak"
    printf '\n[all]\n' >>"${CONFIG}"
    printf '%s\n' "${radios[@]}" >>"${CONFIG}"
    echo "Wi-Fi and Bluetooth go off at the Pi's next boot (${CONFIG}). Reboot it when the household can spare DNS for a minute."
  fi
else
  echo "note: there is no ${CONFIG}, so Wi-Fi and Bluetooth are left as they are."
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

echo "Host preparation complete."
