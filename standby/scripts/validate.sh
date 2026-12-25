#!/usr/bin/env bash
# Pre-flight checks for the standby. Run before every change, not just the first.
#
# Modelled on the gateway's validate.sh, and held to its rule: every check here
# enforces something recorded in AGENTS.md or has caught a real failure. Do not
# disable a check to make a change pass. Change the check, and say why.
#
# What it cannot see from here is the gateway. That the image pins, gateway.conf,
# dns-health.sh, lib.sh, render.sh and the VRRP parameters match the Pi 4's is
# checked by the gateway's own validate.sh, against this directory beside it
# in the same repository.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
fail=0

# make setup and make reload pass --install: this host's .env and what it
# makes are checked, and a check that passes is not printed. The tests of
# the repository itself that need no .env, which CI runs on a release
# candidate, are left out. make validate runs everything.
INSTALL=0
[[ "${1:-}" == --install ]] && INSTALL=1

pass() { ((INSTALL)) || printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }

# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/dns-clients.sh
source "${ROOT}/scripts/dns-clients.sh"
load_env "${ROOT}/.env"

# Every secret here is in .env. The env step makes it 600, but a copy, or one
# made by hand from .env.example, leaves it at the umask: readable by every
# local account, keepalived_script included, for the life of the install.
envmode="$(stat -L -c %a .env 2>/dev/null)"
if [[ -z "${envmode}" ]]; then
  bad "could not read the mode of .env"
elif (( 8#${envmode} & 8#077 )); then
  bad ".env is mode ${envmode}, so other local accounts can read every secret in it: chmod 600 .env"
else
  pass ".env is readable by its owner alone (mode ${envmode})"
fi

required=(
  TZ DOMAIN
  LAN_IF LAN_SUBNET ROUTER_IP PI_LAN_IP STANDBY_LAN_IP DNS_VIP ADMIN_SUBNET
  ADGUARD_USER ADGUARD_PASSWORD
)

# Tested against the FILE, not the environment: an exported value would
# otherwise satisfy this check while .env, the thing the stacks read, lacks it.
for var in "${required[@]}"; do
  if ! grep -qE "^[[:space:]]*${var}=." .env; then
    bad "${var} is missing or empty in .env"
  fi
done

for var in DOMAIN ADGUARD_USER ADGUARD_PASSWORD; do
  case "${!var:-}" in
    *example.com*|*generate-with*|*replace-with*|*change-me*|*changeme*)
      bad "${var} still holds a placeholder" ;;
  esac
done

# AdGuard's setup refuses a password under 8 characters (422), so adguard-setup.sh
# would stop with the wizard still open.
if [[ -n "${ADGUARD_PASSWORD:-}" && ${#ADGUARD_PASSWORD} -lt 8 ]]; then
  bad "ADGUARD_PASSWORD is ${#ADGUARD_PASSWORD} characters. AdGuard's setup requires at least 8"
fi
# This account is copied into the gateway's .env as STANDBY_ADGUARD_*, and the
# gateway's stacks interpolate '$' when they hand them to the sync, while the
# scripts on both hosts read them literally. The sync tool exits 0 on a refused
# login, so the mismatch would be silent.
for var in ADGUARD_USER ADGUARD_PASSWORD; do
  if [[ "${!var:-}" == *'$'* ]]; then
    bad "${var} contains '\$': the gateway's stacks interpolate it into the sync and the scripts do not, so the two would log in with different values"
  fi
done
# Basic authentication splits user from password at the first colon.
if [[ "${ADGUARD_USER:-}" == *:* ]]; then
  bad "ADGUARD_USER contains ':'. HTTP basic authentication cannot carry it, so no script could log in"
fi

# ---------------------------------------------------------------------------
# The addresses. These must agree with the gateway's .env, which applies the
# same rules from its side. A collision with a host that already exists is an
# ARP fight rather than an error, so what can be proved is proved here.
# ---------------------------------------------------------------------------
if ! addrs="$(LAN_SUBNET="${LAN_SUBNET:-}" DNS_VIP="${DNS_VIP:-}" STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" \
               PI_LAN_IP="${PI_LAN_IP:-}" ROUTER_IP="${ROUTER_IP:-}" ADMIN_SUBNET="${ADMIN_SUBNET:-}" \
               IOT_SUBNET="${IOT_SUBNET:-}" WORK_SUBNET="${WORK_SUBNET:-}" python3 - <<'ADDRPY'
import ipaddress, os, re

env = os.environ
out = []

def network(name):
    try:
        return ipaddress.ip_network(env.get(name, ""), strict=False)
    except ValueError:
        return None

lan = network("LAN_SUBNET")
if lan is None:
    out.append("FAIL LAN_SUBNET %r is not a network" % env.get("LAN_SUBNET", ""))
elif lan.version != 4 or lan.prefixlen != 24:
    # 12-lan.network gives STANDBY_LAN_IP a /24 and keepalived adds DNS_VIP as a
    # /24. Only inside the interface's own prefix is the VIP a secondary address,
    # which keeps it from becoming this host's source address.
    out.append("FAIL LAN_SUBNET is %s, not a /24: 12-lan.network and keepalived.conf write /24 "
               "for STANDBY_LAN_IP and DNS_VIP, and the VIP is a secondary only inside that prefix" % lan)
    lan = None

admin = network("ADMIN_SUBNET")
if admin is None:
    out.append("FAIL ADMIN_SUBNET %r is not a network: the firewall's SSH grant names it"
               % env.get("ADMIN_SUBNET", ""))

addr = {}
for name in ("STANDBY_LAN_IP", "DNS_VIP", "PI_LAN_IP", "ROUTER_IP"):
    raw = env.get(name, "")
    try:
        a = ipaddress.ip_address(raw)
    except ValueError:
        out.append("FAIL %s %r is not an address" % (name, raw))
        continue
    if a.version != 4:
        out.append("FAIL %s is %s: IPv6 is disabled end to end" % (name, a))
        continue
    addr[name] = a
    if lan is not None:
        if a not in lan:
            out.append("FAIL %s %s is outside LAN_SUBNET %s: it must be reachable on the link, with no "
                       "router in the path" % (name, a, lan))
        elif a in (lan.network_address, lan.broadcast_address):
            out.append("FAIL %s %s is the network or broadcast address of %s" % (name, a, lan))
    # PI_LAN_IP stands for every WireGuard peer and every masqueraded container
    # on the Pi as well as the Pi itself, so it must never carry admin trust.
    if name != "ROUTER_IP" and admin is not None and a in admin:
        out.append("FAIL %s %s is inside ADMIN_SUBNET %s: membership of that range is the credential "
                   "for SSH here and chain-admin on the gateway, and no node is an administrator"
                   % (name, a, admin))

names = [n for n in ("STANDBY_LAN_IP", "DNS_VIP", "PI_LAN_IP", "ROUTER_IP") if n in addr]
for i, a in enumerate(names):
    for b in names[i + 1:]:
        if addr[a] == addr[b]:
            out.append("FAIL %s and %s are the same address (%s): two hosts answering ARP for one address "
                       "is an outage, not an error" % (a, b, addr[a]))

# The gateway's IoT and work networks, when it has them (its docs/09-iot.md
# and docs/10-work-devices.md): the router routes each segment's queries here
# with their sources intact while this host holds DNS_VIP, and standby.nft
# admits them to AdGuard by these ranges. The gateway's validate.sh holds its
# own values to the same rules, and each pair must be one value. Python and
# nft read a range alike only as plain dotted quads, which ip_network insists
# on.
rfc1918 = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
bridges = []
block = re.search(r"^NETWORKS=\((.*?)^\)", open("scripts/host-prep.sh").read(), re.S | re.M)
for line in block.group(1).splitlines() if block else []:
    row = line.strip().strip('"').split("|")
    if len(row) in (3, 4):
        try:
            bridges.append((row[0], ipaddress.ip_network(row[1])))
        except ValueError:
            pass
segments = []
for name, example, label, room in (
        ("IOT_SUBNET", "192.168.30.0/24", "the IoT network", "an appliance"),
        ("WORK_SUBNET", "192.168.40.0/24", "the work network", "a work device")):
    raw, net = env.get(name, ""), None
    if raw:
        try:
            net = ipaddress.ip_network(raw)
        except ValueError:
            out.append("FAIL %s %r is not a network with its host bits clear, such as %s: standby.nft admits "
                       "%s to AdGuard by it" % (name, raw, example, label))
    if net is None:
        continue
    if net.version != 4:
        out.append("FAIL %s is %s: IPv6 is disabled end to end" % (name, net))
        continue
    if not any(net.subnet_of(r) for r in rfc1918):
        out.append("FAIL %s %s is not inside 10.0.0.0/8, 172.16.0.0/12 or 192.168.0.0/16: the router's "
                   "segment is private, and a public range is somebody's internet" % (name, net))
        continue
    if net.prefixlen > 30:
        out.append("FAIL %s %s holds no room for the router, an access point and %s" % (name, net, room))
        continue
    others = [("LAN_SUBNET", lan, "the router routes %s as a segment of its own, and nft refuses the two as "
               "conflicting intervals of AdGuard's set" % label),
              ("ADMIN_SUBNET", admin, "%s there would hold the credential for SSH here" % room)]
    others += [(seg, other, "the router keeps the two segments apart, and nft refuses them as conflicting "
                "intervals of AdGuard's set") for seg, other in segments]
    others += [(bridge, other, "this host would route AdGuard's answers to %s into that bridge" % label)
               for bridge, other in bridges]
    clash = [(other_name, other, why) for other_name, other, why in others
             if other is not None and net.overlaps(other)]
    for other_name, other, why in clash:
        out.append("FAIL %s %s overlaps %s %s: %s" % (name, net, other_name, other, why))
    if not clash and not bridges:
        out.append("FAIL could not read the container bridge's subnet from host-prep.sh's NETWORKS, so "
                   "whether %s overlaps it is unverified" % name)
    elif not clash and lan is not None and admin is not None:
        out.append("SEGOK %s %s is a private range apart from LAN_SUBNET, ADMIN_SUBNET, the other segment and "
                   "the container bridge, so AdGuard answers the gateway's %s while this host holds "
                   "DNS_VIP" % (name, net, label[4:]))
    segments.append((name, net))

print("\n".join(out))
ADDRPY
  )"; then
  addrs="FAIL the address check did not run to completion: unverified, not passed"
fi
segments_ok="$(sed -n 's/^SEGOK //p' <<<"${addrs}")"
addrs="$(sed '/^SEGOK /d' <<<"${addrs}")"
if [[ -z "${addrs//[[:space:]]/}" ]]; then
  pass "STANDBY_LAN_IP, DNS_VIP and PI_LAN_IP are distinct LAN addresses, none the router's or in ADMIN_SUBNET"
else
  while IFS= read -r line; do
    [[ -n "${line}" ]] && bad "${line#FAIL }"
  done <<<"${addrs}"
fi
while IFS= read -r line; do
  [[ -n "${line}" ]] && pass "${line}"
done <<<"${segments_ok}"
if [[ -z "${IOT_SUBNET:-}" ]]; then
  note "no IoT network is declared (IOT_SUBNET is empty): AdGuard here answers no IoT segment, so give it the gateway's IOT_SUBNET if the gateway has one"
fi
if [[ -z "${WORK_SUBNET:-}" ]]; then
  note "no work network is declared (WORK_SUBNET is empty): AdGuard here answers no work segment, so give it the gateway's WORK_SUBNET if the gateway has one"
fi

# Whom AdGuard answers is derived in dns-clients.sh alone, for every script
# that renders nftables, so the rendering below is what firewall-setup.sh
# would load. A second derivation would go unseen: render.sh fails a rendering
# that lacks the value, not one given it from somewhere else.
if ! refused="$(dns_clients 2>&1)"; then
  bad "${refused%.}: dns-clients.sh derives nothing from it, so standby.nft cannot render and firewall-setup.sh refuses it"
fi
dns_clients 2>/dev/null || true
derived="$(grep -nE '\bDNS_CLIENTS(\+|:)?=|-v +DNS_CLIENTS\b' scripts/*.sh Makefile 2>/dev/null |
           grep -v '^scripts/dns-clients\.sh:')"
if [[ -n "${derived}" ]]; then
  bad "DNS_CLIENTS is set outside scripts/dns-clients.sh, so what renders there can differ from what firewall-setup.sh loads:"
  printf '%s\n' "${derived}" | sed 's/^/      /'
else
  pass "whom AdGuard answers is derived in scripts/dns-clients.sh alone"
fi

# Some checks answer only about the machine they run on. They run on the
# standby itself, STANDBY_LAN_IP assigned here, and say "not checked"
# anywhere else rather than failing for reasons that say nothing about the files.
ON_TARGET=0
if command -v ip >/dev/null && [[ -n "${STANDBY_LAN_IP:-}" ]] &&
   [[ -n "$(ip -4 -o addr show to "${STANDBY_LAN_IP}" 2>/dev/null)" ]]; then
  ON_TARGET=1
fi

# ip_nonlocal_bind is what lets AdGuard publish DNS_VIP while the Pi 4 holds it:
# rootful Podman binds every published address, and a failed bind stops the
# whole container, STANDBY_LAN_IP:53 with it. On a fresh standby setup.sh runs
# this before the host step that sets it, so a 0 is a failure only once
# host-prep.sh has written its sysctl file. Before then make up still fails
# loudly, at that bind, and smoke.sh fails a 0 whenever it runs.
if [[ ${ON_TARGET} -eq 1 ]]; then
  nonlocal="$(cat /proc/sys/net/ipv4/ip_nonlocal_bind 2>/dev/null)"
  if [[ "${nonlocal}" == 1 ]]; then
    pass "net.ipv4.ip_nonlocal_bind is 1, so AdGuard can publish DNS_VIP while the Pi 4 holds it"
  elif [[ -n "$(ip -4 -o addr show to "${DNS_VIP:-}" 2>/dev/null)" ]]; then
    note "this standby holds DNS_VIP now, but net.ipv4.ip_nonlocal_bind is ${nonlocal:-unreadable}:"
    printf '      sb-adguardhome will fail to start once the Pi 4 takes it back. Run scripts/host-prep.sh\n'
  elif [[ ! -f /etc/sysctl.d/99-standby.conf ]]; then
    note "net.ipv4.ip_nonlocal_bind is ${nonlocal:-unreadable}. host-prep.sh (the host step, next) sets it:"
    printf '      required before make up\n'
  else
    bad "net.ipv4.ip_nonlocal_bind is ${nonlocal:-unreadable} and DNS_VIP is not on this host: the next"
    printf '      start of sb-adguardhome fails to bind it and takes %s:53 down too.\n' "${STANDBY_LAN_IP}"
    printf '      Run scripts/host-prep.sh before make up\n'
  fi
else
  note "ip_nonlocal_bind and keepalived -t not checked: this is not the standby (${STANDBY_LAN_IP:-STANDBY_LAN_IP} is not assigned here)"
fi

# The stacks strip a trailing ' # comment' and surrounding quotes from an
# unquoted value, as Compose did (tools/quadlet.py). load_env deliberately
# does not, so that secrets survive intact. A value where the two would
# disagree is rejected rather than silently meaning different things to the
# validator and to the containers.
while IFS= read -r line; do
  [[ "${line}" =~ ^[[:space:]]*(#|$) ]] && continue
  [[ "${line}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || continue
  value="${line#*=}"
  case "${value}" in
    *' #'*)  bad "${line%%=*} contains ' #': the stacks would truncate it there" ;;
    '"'*'"') bad "${line%%=*} is double-quoted: the stacks strip the quotes, the scripts do not" ;;
    "'"*"'") bad "${line%%=*} is single-quoted: the stacks strip the quotes, the scripts do not" ;;
  esac
done < .env

# ---------------------------------------------------------------------------
# The stacks, as tools/quadlet.py reads compose.yaml, as Compose did, and the
# units it renders them to.
# ---------------------------------------------------------------------------
RENDERED="$(mktemp -d)" || { echo "FAIL  cannot create a scratch directory" >&2; exit 1; }
[[ -d "${RENDERED}" ]] || { echo "FAIL  scratch directory missing" >&2; exit 1; }
trap 'rm -rf "${RENDERED}"' EXIT

# The model takes the shell environment over .env, as Compose's did, and
# load_env exported values it would otherwise read and unescape itself. Give
# it a clean one.
compose() {
  local sub="$1"
  shift
  env -i PATH="${PATH}" HOME="${HOME}" python3 -I "${STACK_TOOLS}/quadlet.py" "${sub}" "${ROOT}" "$@"
}

# Every image pulled is pinned by its tag and by the digest of the index that
# tag named when it was chosen: the tag says which release, the digest that
# every host runs the same bytes of it, whatever the registry later does with
# the tag. An image built here (none is, here) has no registry and no digest.
undigested="$(grep -hE '^[[:space:]]+image:' compose.yaml |
              sed -E 's/^[[:space:]]+image:[[:space:]]*//; s/[[:space:]]+#.*$//' |
              grep -vE '^sb-[a-z0-9-]+:' | grep -vE '@sha256:[0-9a-f]{64}$' | sort -u | xargs)"
if [[ -n "${undigested}" ]]; then
  bad "pulled with no digest: ${undigested}. Pin each as name:tag@sha256:<index digest>, the sha256 of what skopeo inspect --raw docker://name:tag prints"
else
  pass "every image pulled is pinned by its tag and its index digest"
fi

if ! compose config >/dev/null 2>&1; then
  bad "compose configuration invalid:"
  compose config 2>&1 | sed 's/^/      /' | head -n 20
else
  pass "compose configuration parses"
  # A port entry with no host address publishes on every address this host has,
  # and the stacks render an empty `${DNS_VIP:-}:53:53/udp` exactly that way. The
  # firewall filters published ports in forward, but a wider publish is still a
  # wider publish. Unbound is AdGuard's upstream by address, the same address on
  # both hosts, because AdGuard resolves an upstream NAME through its public
  # bootstrap servers and never through a network's name service. AdGuard's work
  # volume needs both host-prep.sh's chmod 0700 and the nocopy mount that keeps
  # it.
  compose config --format json >"${RENDERED}/.compose.json" 2>/dev/null
  svc="$(STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" DNS_VIP="${DNS_VIP:-}" \
         python3 - "${RENDERED}/.compose.json" config/static/unbound/unbound.conf 2>&1 <<'SVCPY'
import ipaddress, json, os, re, sys

UNBOUND = "172.28.1.53"
standby, vip = os.environ["STANDBY_LAN_IP"], os.environ["DNS_VIP"]
try:
    doc = json.load(open(sys.argv[1]))
    services = doc["services"]
except (OSError, ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)

def find(container, key):
    for name, s in services.items():
        if s.get("container_name") == container:
            return s
    return services.get(key)

agh, unbound = find("sb-adguardhome", "adguardhome"), find("sb-unbound", "unbound")
problems = []
if agh is None or unbound is None:
    print("no service with container_name sb-adguardhome and sb-unbound")
    sys.exit(0)

ports = agh.get("ports") or []
have = set()
for p in ports:
    host = p.get("host_ip") or ""
    have.add((host, int(p.get("target") or 0), p.get("protocol") or "tcp"))
    if host in ("", "0.0.0.0", "::"):
        problems.append("sb-adguardhome publishes %s/%s on every host address, each entry must name "
                        "STANDBY_LAN_IP or DNS_VIP" % (p.get("published"), p.get("protocol")))
    elif host not in (standby, vip):
        problems.append("sb-adguardhome publishes %s/%s on %s, which is neither STANDBY_LAN_IP nor DNS_VIP"
                        % (p.get("published"), p.get("protocol"), host))
    if int(p.get("target") or 0) in (3000, 3443) and host != standby:
        problems.append("sb-adguardhome's admin port %s is published on %s, only STANDBY_LAN_IP, where "
                        "the firewall admits the Pi to 3443 alone" % (p.get("target"), host or "every address"))
for want in ((standby, 53, "udp"), (standby, 53, "tcp"), (vip, 53, "udp"), (vip, 53, "tcp"),
             (standby, 3000, "tcp"), (standby, 3443, "tcp")):
    if want not in have:
        problems.append("sb-adguardhome does not publish %s:%d/%s" % want)

# Equal limits keep AdGuard out of zram: swapping, it slows until keepalived's
# probe times out, rather than being killed and restarted.
mem, swap = agh.get("mem_limit"), agh.get("memswap_limit")
if not mem:
    problems.append("sb-adguardhome has no mem_limit: a filter rebuild can take the whole host, keepalived included")
elif str(swap) != str(mem):
    problems.append("sb-adguardhome's memswap_limit (%s) differs from mem_limit (%s): it would swap into "
                    "zram and fail its probes slowly instead" % (swap, mem))
work = [v for v in agh.get("volumes") or [] if v.get("target") == "/opt/adguardhome/work"]
if not work or not (work[0].get("volume") or {}).get("nocopy"):
    problems.append("sb-adguardhome mounts /opt/adguardhome/work without nocopy: on a fresh volume Podman "
                    "copies the image's 0755 directory over the 0700 host-prep.sh sets, and AdGuard warns "
                    "about it at every start")
if work:
    vol = ((doc.get("volumes") or {}).get(work[0].get("source")) or {}).get("name") or work[0].get("source")
    try:
        prep = open("scripts/host-prep.sh").read()
    except OSError:
        prep = ""
    if not re.search(r'(?m)^[ \t]*chmod 0700 "\$\(volume_path %s\)"' % re.escape(str(vol)), prep):
        problems.append("scripts/host-prep.sh never makes %s 0700: nocopy keeps whatever mode it has, "
                        "and AdGuard warns at every start unless it is 0700" % vol)

nets = unbound.get("networks") or {}
got = [(n or {}).get("ipv4_address") for n in nets.values()]
if UNBOUND not in got:
    problems.append("sb-unbound's address is %r, not %s: AdGuard's upstream (%s:53, mirrored from the "
                    "gateway) and keepalived's probe both name that address" % (got, UNBOUND, UNBOUND))
if unbound.get("ports"):
    problems.append("sb-unbound publishes ports: it answers only AdGuard, never the LAN")

# unbound.conf includes gateway.conf by its path inside the container, so the
# include and the mount have to name the same file.
targets = {v.get("target"): v for v in unbound.get("volumes") or []}
try:
    conf = open(sys.argv[2]).read()
except OSError:
    conf = ""
includes = re.findall(r'(?m)^\s*include:\s*"?([^"\s]+)"?', conf)
if not includes:
    problems.append("config/static/unbound/unbound.conf has no include: line for gateway.conf")
for path in ["/etc/unbound/unbound.conf"] + includes:
    v = targets.get(path)
    if v is None:
        problems.append("sb-unbound does not mount %s" % path)
    elif not v.get("read_only"):
        problems.append("sb-unbound mounts %s read-write" % path)
    elif v.get("type") == "bind" and not os.path.isfile(v.get("source") or ""):
        problems.append("sb-unbound mounts %s from %s, which does not exist" % (path, v.get("source")))
print("\n".join(problems) if problems else "CLEAN")
SVCPY
)"
  if [[ "${svc}" == CLEAN ]]; then
    pass "AdGuard publishes only on STANDBY_LAN_IP and DNS_VIP, cannot swap, keeps its work volume's 0700, and Unbound sits at 172.28.1.53"
  elif [[ "${svc}" == UNREADABLE ]]; then
    bad "could not read the services from the stacks' model: their addresses and limits are unverified"
  else
    bad "the services are wrong, or the check itself failed:"
    printf '%s\n' "${svc}" | sed 's/^/      /'
  fi
  # Each service drops ALL and adds back exactly the set the gateway's
  # validate.sh holds for its twin, found by a run of each start (the
  # gateway's docs/decisions.md, its row). Each has a PID limit, at most
  # 2048, as every service on the Pi does.
  caps="$(python3 - "${RENDERED}/.compose.json" 2>&1 <<'CAPSPY'
import json, sys

try:
    services = json.load(open(sys.argv[1]))["services"]
except (OSError, ValueError, KeyError):
    print("UNREADABLE")
    sys.exit(0)
HELD = {"adguardhome": {"NET_BIND_SERVICE"}, "unbound": {"NET_BIND_SERVICE", "SETGID", "SETUID"}}
problems = []
for name, svc in sorted(services.items()):
    caps = {key: {str(c).upper().removeprefix("CAP_") for c in svc.get(key) or []} for key in ("cap_drop", "cap_add")}
    if "ALL" not in caps["cap_drop"]:
        problems.append("%s keeps its runtime's default capabilities: drop ALL, and add back what a run of its start"
                        " shows it needs" % name)
    for cap in sorted(caps["cap_add"] - HELD.get(name, set())):
        problems.append("%s adds %s, which no run of its start has needed" % (name, cap))
    for cap in sorted(HELD.get(name, set()) - caps["cap_add"]):
        problems.append("%s does not add %s, which its start needs" % (name, cap))
    if "no-new-privileges:true" not in (svc.get("security_opt") or []):
        problems.append("%s lacks no-new-privileges:true" % name)
    if svc.get("privileged"):
        problems.append("%s is privileged" % name)
    limit = svc.get("pids_limit")
    if not isinstance(limit, int) or isinstance(limit, bool) or not 0 < limit <= 2048:
        problems.append("%s has no PID limit from 1 to 2048, so a fork bomb or a thread leak in it could take every"
                        " process the Zero can start" % name)
print("\n".join(problems) if problems else "CLEAN")
CAPSPY
)"
  if [[ "${caps}" == CLEAN ]]; then
    pass "every service drops ALL and adds back only what its start needs, and has no-new-privileges and a PID limit of at most 2048"
  elif [[ "${caps}" == UNREADABLE ]]; then
    bad "could not read the services from the stacks' model: their capabilities are unverified"
  else
    bad "a service keeps or adds a capability it should not:"
    printf '%s\n' "${caps}" | sed 's/^/      /'
  fi
fi

units="$(stack_check_units)"
case "${units}" in
  "OK "*) pass "${units#OK }" ;;
  "NOTE "*) note "${units#NOTE }" ;;
  *) bad "${units#FAIL }" ;;
esac

# ---------------------------------------------------------------------------
# Rendering. Every template is rendered to a scratch directory with the real
# values, which catches a ${VAR} that render.sh does not know about, a variable
# missing from .env, and any template that stopped producing output.
# ---------------------------------------------------------------------------
if RENDER_SRC="${ROOT}/config/templates" RENDER_OUT="${RENDERED}" \
   RENDER_TREES="keepalived nftables network" \
   sh "${ROOT}/scripts/render.sh" >/dev/null 2>"${RENDERED}/.err"; then
  pass "every template renders with no unsubstituted variables"
else
  bad "template rendering failed:"
  sed 's/^/      /' "${RENDERED}/.err"
fi
for out in keepalived/keepalived.conf nftables/standby.nft network/12-lan.network; do
  [[ -s "${RENDERED}/${out}" ]] || bad "${out} did not render: the step that installs it has nothing to install"
done

# `nft -c` opens a netlink socket, so it needs root even to parse. setup.sh
# runs this script as the checkout owner, so "could not check" is its own
# outcome, never counted as "valid" or "invalid".
NFT="${RENDERED}/nftables/standby.nft"
if [[ ! -s "${NFT}" ]]; then
  :
elif command -v nft >/dev/null; then
  nft_out=""
  if [[ $EUID -eq 0 ]]; then
    nft_out="$(nft -c -f "${NFT}" 2>&1)"; nft_rc=$?
  elif sudo -n true 2>/dev/null; then
    nft_out="$(sudo -n nft -c -f "${NFT}" 2>&1)"; nft_rc=$?
  else
    nft_rc=200
  fi
  case "${nft_rc}" in
    0)   pass "standby.nft parses" ;;
    200) note "standby.nft syntax NOT checked: nft -c needs root and passwordless sudo is unavailable. Run 'sudo ./scripts/validate.sh' to include it" ;;
    *)   bad "standby.nft is invalid:"; printf '%s\n' "${nft_out}" | sed 's/^/      /' ;;
  esac
else
  note "standby.nft syntax NOT checked: nft is not installed"
fi

# ---------------------------------------------------------------------------
# What standby.nft must say, beyond parsing. netavark owns a table on this
# host too, so the file may touch only its own. VRRP from the Pi is judged before
# conntrack, or the Pi's adverts ride this host's own outbound ones back in and
# skip the source and TTL tests. A published port is DNAT'd before the routing
# decision, so a forward rule naming DNS_VIP or STANDBY_LAN_IP as its
# destination matches nothing and enforces nothing: grants are written on
# `ct status dnat` to the sb-dns bridge.
# ---------------------------------------------------------------------------
if [[ -s "${NFT}" ]]; then
  if ! rules="$(PI_LAN_IP="${PI_LAN_IP:-}" STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" DNS_VIP="${DNS_VIP:-}" \
                 LAN_IF="${LAN_IF:-}" LAN_SUBNET="${LAN_SUBNET:-}" IOT_SUBNET="${IOT_SUBNET:-}" \
                 WORK_SUBNET="${WORK_SUBNET:-}" python3 - "${NFT}" <<'NFTPY'
import ipaddress, os, re, socket, sys

pi, standby, vip, lan_if = (os.environ[k] for k in ("PI_LAN_IP", "STANDBY_LAN_IP", "DNS_VIP", "LAN_IF"))
out = []

# The file as nftables 1.0.9 reads it, through the gateway's scanner: a quoted
# string runs to the next double quote, newlines included. `#` outside one
# comments to the end of the line. A backslash before a newline joins two
# lines. A newline or `;` ends a statement, except inside braces, where a set
# may run over several lines. Each rule is judged as the one statement nft
# loads, however it is laid out. A statement this does not model: a command
# outside a table block, an include, a variable: leaves every result below
# unverified, which fails.
class Unread(Exception):
    pass

class Group(list):
    """A braced block: its statements, each a list of words and Groups."""

def scan(text):
    pattern = r'"[^"]*"|#[^\n]*|\\\n|\n|;|\{|\}|(?:[^\s{};"#\\]|\\(?!\n))+|\s'
    return [t for t in re.findall(pattern, text)
            if not (t.startswith("#") or t == "\\\n" or (t.isspace() and t != "\n"))]

def parse(toks, i=0, depth=0):
    stmts, cur = Group(), []
    while i < len(toks):
        t, i = toks[i], i + 1
        if t == "{":
            grp, i = parse(toks, i, depth + 1)
            cur.append(grp)
        elif t == "}":
            if not depth:
                raise Unread("closes a brace it never opened")
            break
        elif t in ("\n", ";"):
            if cur:
                stmts.append(cur)
            cur = []
        else:
            cur.append(t)
    else:
        if depth:
            raise Unread("leaves a brace open")
    if cur:
        stmts.append(cur)
    return stmts, i

def words(group):
    return [w for st in group for x in st for w in (words(x) if isinstance(x, Group) else [x])]

def render(items):
    def group(g):
        # A set's members run on after a comma. An anonymous chain's rules do not.
        sep = " " if all(str(st[-1]).endswith(",") for st in g[:-1]) else "; "
        return "{ %s }" % sep.join(render(st) for st in g)
    return " ".join(group(x) if isinstance(x, Group) else x for x in items).replace(" ,", ",")

def elements(group):
    # A set's members, comma-separated. One with more than a value (a
    # concatenation, a per-element timeout) stays whole and fails to parse.
    return [e.strip().strip('"') for e in " ".join(words(group)).replace(" ,", ",").split(",")
            if e.strip()]

def name_of(word):
    return word.strip('"')

TABLES, touched = {}, set()
FAMILIES = ("ip", "ip6", "inet", "arp", "bridge", "netdev")
BASE = ("type", "policy", "flags", "comment", "devices", "define", "redefine", "undefine")
OBJECTS = ("map", "flowtable", "counter", "quota", "limit", "secmark", "synproxy", "ct")

def read_chain(c, group):
    for st in group:
        if st[0] == "include":
            raise Unread("includes %s inside chain %s" % (render(st[1:]), c["name"]))
        if st[0] in BASE:
            if st[0] == "policy":
                c["policy"] = st[1] if len(st) == 2 else None
            elif st[0] == "type" and "hook" in st[:-1]:
                c["hook"] = st[st.index("hook") + 1]
            continue
        # A rule's comment is the last thing in it, and changes nothing.
        if len(st) > 2 and st[-2] == "comment" and isinstance(st[-1], str):
            st = st[:-2]
        c["rules"].append(render(st))

def read_set(s, group):
    for st in group:
        if st[0] == "elements" and len(st) == 3 and st[1] == "=" and isinstance(st[2], Group):
            s["elements"].extend(elements(st[2]))
        elif st[0] == "flags" and re.search(r"\b(dynamic|timeout)\b", " ".join(map(str, st))):
            s["filled"] = True
        elif st[0] == "timeout":
            s["filled"] = True

def read_table(t, group):
    for st in group:
        head = st[0]
        if head == "include":
            raise Unread("includes %s inside a table" % render(st[1:]))
        if head in ("chain", "set") and len(st) == 3 and isinstance(st[2], Group):
            name = name_of(st[1])
            if head == "chain":
                read_chain(t["chains"].setdefault(name, dict(name=name, policy="accept", rules=[])), st[2])
            else:
                read_set(t["sets"].setdefault(name, dict(elements=[], filled=False)), st[2])
        elif head in ("flags", "comment", "define", "redefine", "undefine") or \
                head in OBJECTS and isinstance(st[-1], Group):
            continue
        else:
            raise Unread("holds '%s' in a table, which this check does not model" % render(st))

def spec(parts):
    names = [name_of(p) for p in parts if isinstance(p, str)]
    if len(names) == 1:
        return ("ip", names[0])
    if len(names) == 2 and names[0] in FAMILIES:
        return tuple(names)
    raise Unread("names a table as '%s'" % " ".join(names))

def target(parts):
    # The table a command on a rule, chain, set, map or element names: an
    # optional family, then the table.
    names = [name_of(p) for p in parts if isinstance(p, str)]
    return (names[0], names[1]) if names[0] in FAMILIES and len(names) > 1 else ("ip", names[0])

def read(path):
    toks = scan(open(path).read())
    var = next((t for t in toks if t.startswith("$")), None)
    if var:
        raise Unread("uses the variable %s, which this check does not substitute" % var)
    stmts, _ = parse(toks)
    for st in stmts:
        head = st[0]
        if head in ("define", "redefine", "undefine"):
            continue
        if st[:2] == ["flush", "ruleset"]:
            out.append("FAIL standby.nft flushes the ruleset: netavark's table would go with it, and every "
                       "published port and container route with them")
            TABLES.clear()
            continue
        cmd = st[1:] if head in ("add", "create") and len(st) > 1 and st[1] == "table" else st
        if cmd[0] == "table":
            block = cmd[-1] if isinstance(cmd[-1], Group) else None
            key = spec(cmd[1:-1] if block is not None else cmd[1:])
            touched.add(key)
            table = TABLES.setdefault(key, dict(chains={}, sets={}))
            if block is not None:
                read_table(table, block)
        elif head in ("delete", "destroy") and len(st) > 2 and st[1] == "table":
            touched.add(spec(st[2:]))
            TABLES.pop(spec(st[2:]), None)
        elif head == "flush" and len(st) > 2 and st[1] == "table":
            # A flushed table keeps its chains and sets, and the sets' elements.
            touched.add(spec(st[2:]))
            for c in TABLES.get(spec(st[2:]), dict(chains={}))["chains"].values():
                c["rules"] = []
        elif head in ("add", "insert", "replace", "delete", "flush", "create", "destroy", "reset") and \
                len(st) > 2 and st[1] in ("rule", "chain", "set", "map", "element") and \
                target(st[2:]) != ("inet", "standby"):
            out.append("FAIL standby.nft runs '%s' on table %s %s: it may own only table inet standby. At boot, "
                       "before netavark has made its table, nft refuses the whole file for that command and leaves "
                       "no table inet standby at all" % ((render(st),) + target(st[2:])))
        else:
            raise Unread("runs '%s' outside a table block, which this check does not model" % render(st))

try:
    read(sys.argv[1])
except Unread as e:
    out.append("FAIL the rendered standby.nft %s, so what its chains admit is unverified, not passed" % e)
    print("\n".join(out))
    sys.exit(0)
except (IndexError, OSError) as e:
    out.append("FAIL the rendered standby.nft could not be read (%s), so what its chains admit is unverified, "
               "not passed" % e)
    print("\n".join(out))
    sys.exit(0)

if not touched:
    out.append("FAIL standby.nft declares no table")
for family, name in sorted(touched - {("inet", "standby")}):
    out.append("FAIL standby.nft touches table %s %s: it may own only table inet standby" % (family, name))

own = TABLES.get(("inet", "standby"), dict(chains={}, sets={}))
CHAINS = own["chains"]
# A set filled at run time, dynamic or with timeouts, holds what the file
# cannot say: a rule naming it is read as naming anything.
sets = {n: s["elements"] for n, s in own["sets"].items() if not s["filled"]}

def chain(name):
    if name not in CHAINS:
        out.append("FAIL chain %s not found in the rendered standby.nft" % name)
        return []
    return CHAINS[name]["rules"]

def first(rules, pred):
    return next((i for i, r in enumerate(rules) if pred(r)), None)

def number(v):
    # As nft's scanner reads one: hex after 0x, octal after any other leading
    # 0, decimal else. None for a name.
    if re.fullmatch(r"0[xX][0-9a-fA-F]+", v):
        return int(v, 16)
    if re.fullmatch(r"0[0-7]*|[1-9]\d*", v):
        return int(v, 8 if v.startswith("0") else 10)
    return None

def vrrp(r):
    # A protocol match that takes VRRP, however nft is given it (112, 0x70,
    # 0160 or vrrp, alone or in a set), and does not negate it.
    for m in re.finditer(r"\b(?:ip protocol|meta l4proto)\s+(?:(!=\s*|ne\s+)|(?:==\s*|eq\s+))?(\{[^}]*\}|\S+)", r):
        if not m.group(1) and any(v == "vrrp" or number(v) == 112 for v in re.split(r"[\s,{}]+", m.group(2)) if v):
            return True
    return False

def dport(r, port):
    return re.search(r"\bdport\s+(\{[^}]*\b%d\b[^}]*\}|%d\b)" % (port, port), r) is not None

def names(r, addr):
    return re.search(r"\bip daddr\s+(\{[^}]*(?<![\d.])%s(?![\d.])[^}]*\}|%s(?![\d./]))"
                     % (re.escape(addr), re.escape(addr)), r) is not None

def within(addr, e):
    """Whether addr is in one element of an address test: an address, a prefix or a range."""
    if "-" in e:
        lo, hi = e.split("-", 1)
        return ipaddress.ip_address(lo) <= ipaddress.ip_address(addr) <= ipaddress.ip_address(hi)
    return ipaddress.ip_address(addr) in ipaddress.ip_network(e, strict=False)

def admits(r, addr):
    """Whether the rule's source test lets addr through: no test, a literal, a range or a set holding it."""
    m = re.search(r"\bip saddr\s+(!=\s*)?(@\w+|\{[^}]*\}|[\d./-]+)", r)
    if not m:
        return True
    what = m.group(2)
    if what.startswith("@") and what[1:] not in sets:
        return True
    elems = sets[what[1:]] if what.startswith("@") else re.findall(r"[\d.]+(?:/\d+|-[\d.]+)?", what)
    try:
        inside = any(within(addr, e) for e in elems)
    except ValueError:
        return True
    return inside != bool(m.group(1))

def only_to(r, addr):
    m = re.search(r"\bip daddr\s+(!=\s*)?(\{[^}]*\}|[\d./-]+)", r)
    return bool(m) and not m.group(1) and re.findall(r"[\d.]+(?:/\d+|-[\d.]+)?", m.group(2)) == [addr]

inp, fwd = chain("input"), chain("forward")
for label in ("input", "forward"):
    if label in CHAINS and CHAINS[label]["policy"] != "drop":
        out.append("FAIL chain %s has no 'policy drop': every exception below it is advisory" % label)
# The checks below read the chains named input and forward, so each must be
# the one base chain on its namesake's hook: nft runs every base chain on a
# hook, and a drop in one this check does not read, such as of VRRP, is final.
for name, c in sorted(CHAINS.items()):
    hook = c.get("hook")
    if name in ("input", "forward") and hook != name:
        out.append("FAIL chain %s hooks %s, not %s, so the checks below read rules nft does not run there"
                   % (name, hook or "nothing", name))
    elif name not in ("input", "forward") and hook in ("input", "forward"):
        out.append("FAIL chain %s hooks %s beside chain %s, and this check does not read it, so what it drops "
                   "there, the Pi's VRRP adverts among them, is unverified" % (name, hook, hook))
# Nor does it follow input's verdict into another chain or a verdict map: an
# accept or a drop there decides VRRP and the Pi's SSH unseen.
for r in inp:
    if re.search(r"\b(jump|goto|vmap)\b", r):
        out.append("FAIL input hands its verdict to another chain or a verdict map, which this check does not "
                   "read for VRRP and the Pi's SSH: %s" % r)

accept = first(inp, lambda r: vrrp(r) and "ip saddr %s " % pi in r + " "
               and "ip ttl 255" in r and r.endswith("accept"))
established = first(inp, lambda r: r.startswith("ct state") and "established" in r and r.endswith("accept"))
if "input" in CHAINS and accept is None:
    out.append("FAIL input has no VRRP accept for ip saddr %s with ip ttl 255" % pi)
elif "input" in CHAINS and (established is None or accept > established):
    out.append("FAIL the VRRP accept comes after 'ct state established' in input, where the Pi's adverts "
               "are admitted as replies before the source and TTL are tested")
# Only the first rule that matches VRRP decides, as in failover-setup.sh: a
# drop above the accept takes every advert.
if accept is not None and first(inp, vrrp) != accept:
    out.append("FAIL the VRRP accept comes after another rule matching VRRP in input, which takes the Pi's "
               "adverts first, so both nodes claim DNS_VIP: %s" % inp[first(inp, vrrp)])
for r in inp:
    if vrrp(r) and r.endswith("accept") and ("ip saddr %s " % pi not in r + " " or "ip ttl 255" not in r):
        out.append("FAIL input accepts VRRP without both the Pi's source and TTL 255: %s" % r)

for r in fwd:
    if r.endswith("accept") and (names(r, vip) or names(r, standby)):
        out.append("FAIL forward grants by host destination, which after netavark's DNAT matches nothing: %s" % r)
dnat = [r for r in fwd if "ct status dnat" in r and r.endswith("accept")]
if "forward" in CHAINS and not any(dport(r, 53) for r in dnat):
    out.append("FAIL forward has no 'ct status dnat' accept for DNS (dport 53): the LAN cannot reach AdGuard")
for r in dnat:
    if 'iifname "%s"' % lan_if not in r:
        out.append("FAIL a published-port grant is not scoped iifname \"%s\": %s" % (lan_if, r))

# Whom AdGuard answers: LAN_SUBNET, with IOT_SUBNET and WORK_SUBNET when the
# gateway has those networks. dns-clients.sh derives the set, and each DNS
# grant is held to exactly those ranges, so neither the derivation nor the
# template can widen or drop one unseen. No source test, a negation or an
# unread set is no match.
def sources(r):
    m = re.search(r"\bip saddr\s+(!=\s*)?(@\w+|\{[^}]*\}|[\d./]+)", r)
    if not m or m.group(1) or (m.group(2).startswith("@") and m.group(2)[1:] not in sets):
        return None
    what = m.group(2)
    elems = sets[what[1:]] if what.startswith("@") else re.findall(r"[\d.]+(?:/\d+)?", what)
    try:
        return {ipaddress.ip_network(e, strict=False) for e in elems}
    except ValueError:
        return None

want = set()
for name in ("LAN_SUBNET", "IOT_SUBNET", "WORK_SUBNET"):
    try:
        if os.environ[name]:
            want.add(ipaddress.ip_network(os.environ[name], strict=False))
    except ValueError:
        pass
if want:
    for r in dnat:
        got = sources(r) if dport(r, 53) else want
        if got != want:
            out.append("FAIL forward admits DNS from %s, not %s alone: scripts/dns-clients.sh derives whom "
                       "AdGuard answers, as the set dns_clients: %s"
                       % (", ".join(map(str, sorted(got))) if got else "any source",
                          ", ".join(map(str, sorted(want))), r))

# AdGuard's API is the one grant whose port alone decides what crosses the LAN
# in clear, so its ports are read as nft reads them: hex, octal, ranges, sets,
# service names, negation, and no port test as every port (observed with nft
# 1.0.9: 0xbb8 lists as 3000, 03000 as 1536). Anything unreadable counts as
# admitting the port.
def port(v):
    n = number(v)
    return socket.getservbyname(v, "tcp") if n is None else n

def covers(r, n):
    m = re.search(r"\bdport\s+(!=\s*)?(\{[^}]*\}|\S+)", r)
    if not m:
        return True
    hit = False
    for v in re.split(r"[\s,{}]+", m.group(2)):
        if not v:
            continue
        lo, _, hi = v.partition("-")
        try:
            hit = hit or port(lo) <= n <= port(hi or lo)
        except (OSError, ValueError):
            return True
    return hit != bool(m.group(1))

def matches(r, key, want):
    """Whether the rule's test of key can pass want: no test, a wildcard or set reference, or a list naming it."""
    m = re.search(r'\b%s\s+(!=\s*)?("[^"]*"|\{[^}]*\}|\S+)' % key, r)
    if not m or re.search(r"[*@$]", m.group(2)):
        return True
    return bool(set(want) & set(re.findall(r"[\w.-]+", m.group(2)))) != bool(m.group(1))

def tcp(r):
    if re.search(r"\b(udp|icmp|icmpv6|sctp|dccp|udplite)\s+(dport|sport|type|code)\b", r):
        return False
    m = re.search(r"\b(?:meta l4proto|ip protocol)\s+(!=\s*)?(\{[^}]*\}|\S+)", r)
    vals = set(re.findall(r"\w+", m.group(2))) if m else set()
    if m and m.group(1):
        return not vals & {"tcp", "6"}
    return not (vals and vals <= {"udp", "17", "icmp", "1", "vrrp", "112"})

def opens(r, n):
    """Whether a forward accept can admit a new TCP connection from the LAN to published port n."""
    return (r.endswith("accept") and covers(r, n) and tcp(r) and matches(r, r"ct state", ["new"]) and
            matches(r, r"iif(?:name)?", [lan_if]) and matches(r, r"oif(?:name)?", ["sb-dns"]))

# A verdict map accepts as one rule per accept entry would, and a named map,
# being unread, as accepting everything. A jump or goto hands the verdict to a
# chain this check does not walk, so forward may have none.
def entries(r):
    m = re.search(r"\bvmap\s+(@\w+|\{([^}]*)\})", r)
    if not m:
        return [r]
    head = r[:m.start()].rstrip()
    if m.group(2) is None:
        return [head + " accept"]
    return ["%s %s accept" % (head, k.strip()) for k, _, v in
            (e.partition(":") for e in m.group(2).split(",")) if v.strip() == "accept"]

for r in fwd:
    if re.search(r"\b(jump|goto)\b", r):
        out.append("FAIL forward hands the verdict to another chain, whose accepts this check does not "
                   "read for AdGuard's ports: %s" % r)
    if any(opens(e, 3443) and "ip saddr %s " % pi not in e + " " for e in entries(r)):
        out.append("FAIL forward admits AdGuard's HTTPS API from more than the Pi (%s): %s" % (pi, r))
    if any(opens(e, 3000) for e in entries(r)):
        out.append("FAIL forward admits AdGuard's plain-HTTP port 3000, where the sync's Basic "
                   "authentication would cross the LAN in clear: %s" % r)
if "forward" in CHAINS and not any(dport(r, 3443) and "ip saddr %s " % pi in r + " " for r in dnat):
    out.append("FAIL forward has no 'ct status dnat' accept for tcp dport 3443 from %s: the gateway's "
               "sync cannot reach AdGuard's API" % pi)

# SSH from PI_LAN_IP means a jump through the Pi, which names STANDBY_LAN_IP.
# Without that destination the grant also admits PI_LAN_IP at DNS_VIP while this
# host holds it, and there PI_LAN_IP is every VPN peer and container the Pi
# masquerades, should its forward drop ever go. Port 22 is read as AdGuard's
# ports are, so ssh, a range, a set or no port test at all admits it too.
for r in inp:
    if any(e.endswith("accept") and covers(e, 22) and tcp(e) and matches(e, r"ct state", ["new"]) and
           matches(e, r"iif(?:name)?", [lan_if]) and admits(e, pi) and not only_to(e, standby)
           for e in entries(r)):
        out.append("FAIL input admits SSH from %s at more than 'ip daddr %s': at DNS_VIP that source is "
                   "every VPN peer and container the Pi masquerades: %s" % (pi, standby, r))
print("\n".join(out))
NFTPY
  )"; then
    rules="FAIL the standby.nft structure check did not run to completion: unverified, not passed"
  fi
  if [[ -z "${rules//[[:space:]]/}" ]]; then
    pass "standby.nft owns only its table, judges VRRP before conntrack, grants published ports on ct status dnat, admits DNS from ${DNS_CLIENTS:-${LAN_SUBNET}} alone, the Pi's SSH only at STANDBY_LAN_IP, and AdGuard's API only over HTTPS"
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line#FAIL }"
    done <<<"${rules}"
  fi
fi

# ---------------------------------------------------------------------------
# keepalived.conf: what this standby's instance must say that the gateway's does
# not. The shared parameters are compared from the gateway. These are the ones
# that would make this node fight the Pi rather than stand behind it.
# ---------------------------------------------------------------------------
KA_CONF="${RENDERED}/keepalived/keepalived.conf"
if [[ -s "${KA_CONF}" ]]; then
  ka="$(PI_LAN_IP="${PI_LAN_IP:-}" STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" DNS_VIP="${DNS_VIP:-}" \
        LAN_IF="${LAN_IF:-}" DOMAIN="${DOMAIN:-}" python3 - "${KA_CONF}" 2>&1 <<'KAPY'
import os, re, sys

env = os.environ
lines = []
for line in open(sys.argv[1]).read().splitlines():
    line = re.split(r"[#!]", line, maxsplit=1)[0].strip()
    if line:
        lines.append(re.sub(r"\s+", " ", line))
text = "\n".join(lines)
out = []

def has(pattern):
    return re.search(pattern, text, re.M) is not None

want = {
    r"^priority 100$": "priority 100: the Pi runs at 150, and the weights were chosen for that gap",
    r"^state BACKUP$": "state BACKUP",
    r"^virtual_router_id 53$": "virtual_router_id 53",
    r"^unicast_src_ip %s$" % re.escape(env["STANDBY_LAN_IP"]): "unicast_src_ip STANDBY_LAN_IP",
    r"^%s min_ttl 255( max_ttl 255)?$" % re.escape(env["PI_LAN_IP"]):
        "unicast_peer PI_LAN_IP min_ttl 255: without it neither the TTL nor the source of an advert is checked",
    r"^%s/24 dev %s$" % (re.escape(env["DNS_VIP"]), re.escape(env["LAN_IF"])): "DNS_VIP/24 dev LAN_IF",
    r"^enable_script_security$": "enable_script_security",
    r"^script_user keepalived_script$": "script_user keepalived_script",
}
for pattern, what in want.items():
    if not has(pattern):
        out.append("FAIL keepalived.conf lacks %s" % what)
refuse = {
    r"^preempt_delay\b": "preempt_delay - the standby takes DNS_VIP the moment it is higher, never later",
    r"^nopreempt\b": "nopreempt - a healthy standby would never take DNS_VIP from a failing Pi",
    r"^track_file\b": "track_file - the handover flag is the Pi's alone",
    r"^authentication\b": "authentication - v2 PASS is cleartext and adds nothing to the address and TTL",
    r"^vrrp_strict\b": "vrrp_strict - it forbids unicast",
    r"^priority (10[1-9]|1[1-9][0-9]|2[0-9][0-9])\b": "a priority above 100",
}
for pattern, what in refuse.items():
    if has(pattern):
        out.append("FAIL keepalived.conf sets %s" % what)
m = re.search(r"(?ms)^vrrp_script adguard \{\n(.*?)\n?\}", text)
body = m.group(1) if m else ""
probe = 'script "/etc/keepalived/dns-health.sh adguard %s vrrp-probe.%s %s"' % (
    env["STANDBY_LAN_IP"], env["DOMAIN"], env["PI_LAN_IP"])
if probe not in body:
    out.append("FAIL the adguard probe does not ask this standby's own address: want %s" % probe)
if not re.search(r"(?m)^weight -90$", body):
    out.append("FAIL the adguard probe's weight is not -90: with the Pi's -120 that keeps a Pi whose "
               "AdGuard is down (30) below a standby whose Unbound is down (40)")
print("\n".join(out))
KAPY
)"
  if [[ -z "${ka//[[:space:]]/}" ]]; then
    pass "keepalived.conf stands behind the Pi: priority 100, no preempt delay, peer pinned, own probe at -90"
  else
    while IFS= read -r line; do
      [[ -n "${line}" ]] && bad "${line#FAIL }"
    done <<<"${ka}"
  fi
fi

# keepalived -t resolves the interface and runs the script-security checks, so
# its answer is about the machine it runs on. failover-setup.sh runs it again
# on the staged copy before installing.
if [[ ! -s "${KA_CONF}" ]]; then
  :
elif [[ ${ON_TARGET} -ne 1 ]]; then
  note "keepalived.conf NOT tested with keepalived -t: that runs only on the standby itself"
elif ! command -v keepalived >/dev/null; then
  note "keepalived.conf NOT tested: keepalived is not installed yet (make failover installs it)"
elif [[ ! -f /etc/keepalived/dns-health.sh ]]; then
  note "keepalived.conf NOT tested: keepalived -t needs /etc/keepalived/dns-health.sh (make failover installs it)"
else
  ka_out=""
  if [[ $EUID -eq 0 ]]; then
    ka_out="$(keepalived --config-test -f "${KA_CONF}" 2>&1)"; ka_rc=$?
  elif sudo -n true 2>/dev/null; then
    ka_out="$(sudo -n keepalived --config-test -f "${KA_CONF}" 2>&1)"; ka_rc=$?
  else
    ka_rc=200
  fi
  case "${ka_rc}" in
    0)   pass "keepalived accepts the rendered keepalived.conf, interface and script security included" ;;
    200) note "keepalived.conf NOT tested: its script-security test needs root and passwordless sudo is unavailable" ;;
    *)   bad "keepalived rejects the rendered keepalived.conf (exit ${ka_rc}):"
         printf '%s\n' "${ka_out}" | sed 's/^/      /' | head -n 20 ;;
  esac
  # The installed probe is the one keepalived runs. The checkout's is the one
  # the gateway proves identical to its own.
  if cmp -s config/static/keepalived/dns-health.sh /etc/keepalived/dns-health.sh; then
    pass "the installed dns-health.sh is the checkout's"
  else
    bad "/etc/keepalived/dns-health.sh differs from the checkout's: run make failover"
  fi
fi

NETWORKD="${RENDERED}/network/12-lan.network"
if [[ -s "${NETWORKD}" ]]; then
  if ! grep -qx 'KeepConfiguration=static' "${NETWORKD}"; then
    bad "12-lan.network lacks KeepConfiguration=static: networkd deletes DNS_VIP whenever it reconfigures ${LAN_IF}"
  elif ! grep -qx "Address=${STANDBY_LAN_IP}/24" "${NETWORKD}"; then
    bad "12-lan.network does not give ${LAN_IF} Address=${STANDBY_LAN_IP}/24"
  else
    pass "12-lan.network pins ${STANDBY_LAN_IP}/24 and keeps keepalived's DNS_VIP across reconfiguration"
  fi
fi

# ---------------------------------------------------------------------------
# The firewall accepts container traffic by bridge NAME, so the name host-prep.sh
# gives sb_dns and the names standby.nft.tmpl matches must be the same. A name
# in one and not the other is not a syntax error and nft -c cannot see it: the
# ruleset loads, and AdGuard loses every forwarded packet. Unbound's fixed
# address must also sit inside the subnet host-prep.sh gives the network.
# ---------------------------------------------------------------------------
bridges="$(python3 - <<'BRIDGEPY'
import ipaddress, pathlib, re

try:
    prep = pathlib.Path("scripts/host-prep.sh").read_text()
    nft = pathlib.Path("config/templates/nftables/standby.nft.tmpl").read_text()
except OSError as exc:
    print("      %s" % exc)
    print("COUNT=0")
    raise SystemExit

assigned = dict(re.findall(r'(?m)^\s*(?:local\s+|readonly\s+)?([A-Z_][A-Z0-9_]*)=["\']?([A-Za-z0-9_./-]+)["\']?\s*$', prep))
def resolve(value):
    m = re.fullmatch(r"\$\{?([A-Z_][A-Z0-9_]*)\}?", value)
    return assigned.get(m.group(1), value) if m else value

# Rows of "name|subnet|bridge", or the gateway's "name|subnet|internal|bridge":
# the bridge is the last field either way. A literal --interface-name option
# counts too. One that names a shell variable is the loop over those rows.
declared = set()
block = re.search(r"^NETWORKS=\((.*?)^\)", prep, re.S | re.M)
if block:
    for line in block.group(1).splitlines():
        row = line.strip().strip('"')
        if row.count("|") in (2, 3):
            declared.add(resolve(row.split("|")[-1]))
for m in re.finditer(r'--interface-name[= ]["\']?(\$\{?\w+\}?|[A-Za-z0-9_.-]+)', prep):
    name = resolve(m.group(1))
    if not name.startswith("$"):
        declared.add(name)

nft = "\n".join(re.sub(r"#.*", "", l) for l in nft.splitlines())
named = set()
for m in re.finditer(r'(?:iif|oif)name\s*(?:!=\s*)?(\{[^}]*\}|"[^"]+")', nft):
    named |= set(re.findall(r'"([^"]+)"', m.group(1)))
named = {n for n in named if "${" not in n and n != "lo"}

problems = []
if not declared:
    problems.append("no bridge name found in host-prep.sh (a NETWORKS row or --interface-name)")
if not named:
    problems.append("standby.nft.tmpl matches no bridge by name")
for name in sorted(declared - named):
    problems.append("%s is created by host-prep.sh but never named in standby.nft.tmpl" % name)
for name in sorted(named - declared):
    problems.append("%s is matched in standby.nft.tmpl but host-prep.sh creates no such bridge" % name)
for name in sorted(declared):
    if len(name) > 15:
        problems.append("%s is %d characters. The kernel caps an interface name at 15" % (name, len(name)))

nets = []
for cidr in re.findall(r"\b\d{1,3}(?:\.\d{1,3}){3}/\d{1,2}\b", prep):
    try:
        nets.append(ipaddress.ip_network(cidr, strict=False))
    except ValueError:
        pass
if not any(ipaddress.ip_address("172.28.1.53") in n for n in nets):
    problems.append("no subnet in host-prep.sh contains 172.28.1.53, so Podman cannot give sb-unbound its address")
print("\n".join("      " + p for p in problems))
print("COUNT=%d" % len(declared))
BRIDGEPY
)"
bridge_count="${bridges##*COUNT=}"
bridge_problems="$(printf '%s' "${bridges%%COUNT=*}" | sed '/^[[:space:]]*$/d')"
if [[ -z "${bridge_problems}" ]]; then
  pass "${bridge_count} container bridge(s) named identically in host-prep.sh and standby.nft.tmpl, around 172.28.1.53"
else
  bad "the container bridge names or subnet disagree between host-prep.sh and standby.nft.tmpl:"
  printf '%s\n' "${bridge_problems}"
fi

# ---------------------------------------------------------------------------
# The files the containers and keepalived read as they are, never rendered.
# ---------------------------------------------------------------------------
# A malformed line drops that list silently: AdGuard simply never blocks what it
# would have blocked. Five lists is a ceiling for 512 MB. The rule budget itself
# is measured by smoke.sh once the lists have downloaded.
FILTERS=config/static/adguard/filters.tsv
if [[ ! -f "${FILTERS}" ]]; then
  bad "${FILTERS} is missing: adguard-setup.sh has no blocklists to apply, and the standby blocks nothing"
else
  filter_problems="$(awk -F'\t' '
    /^[[:space:]]*(#|$)/ { next }
    NF != 2       { printf "      not exactly one tab: %s\n", substr($0, 1, 60); next }
    $2 !~ /^https:\/\// { printf "      not an https URL: %s\n", $1 }
    { if (seen[$2]++) printf "      duplicate URL: %s\n", $1 }
  ' "${FILTERS}")"
  lists="$(grep -cvE '^[[:space:]]*(#|$)' "${FILTERS}")"
  if [[ -n "${filter_problems}" ]]; then
    bad "${FILTERS} has malformed entries:"
    printf '%s\n' "${filter_problems}"
  elif (( lists == 0 )); then
    bad "${FILTERS} lists no blocklists: the standby would block nothing"
  elif (( lists > 5 )); then
    bad "${FILTERS} lists ${lists} blocklists. At most 5 fit this standby's memory, and each is rebuilt in full"
  else
    pass "${lists} AdGuard blocklist(s) well formed, within the standby's limit of 5"
  fi
fi

HEALTH=config/static/keepalived/dns-health.sh
if [[ ! -f "${HEALTH}" ]]; then
  bad "${HEALTH} is missing: failover-setup.sh installs it as every keepalived probe"
elif [[ ! -x "${HEALTH}" ]]; then
  bad "${HEALTH} is not executable"
else
  pass "${HEALTH} is present and executable"
fi
for conf in config/static/unbound/gateway.conf config/static/unbound/unbound.conf; do
  if [[ ! -r "${conf}" ]]; then
    bad "${conf} is missing or unreadable: sb-unbound mounts it"
  fi
done
if [[ -r config/static/unbound/gateway.conf ]] &&
   ! grep -q 'alive\.gw-health\. 0 IN A 127\.0\.0\.53' config/static/unbound/gateway.conf; then
  bad "config/static/unbound/gateway.conf has no TTL-0 alive.gw-health record: keepalived's Unbound probe always fails"
elif [[ -r config/static/unbound/gateway.conf ]]; then
  pass "gateway.conf carries the TTL-0 alive.gw-health record the Unbound probe asks for"
fi

# ---------------------------------------------------------------------------
# ALERT_URL usually carries its own credential: an ntfy topic is the password.
# Over http that is readable by anything on the path, and the alert exists for
# the moment the Pi 4 is already down. So it is never a name under DOMAIN,
# such as the Pi's own ntfy: the Pi answers every such name, and its firewall
# answers this standby on none of its routes, so the alert that the Pi has
# stopped could never arrive (the gateway's docs/07-standby.md).
# ---------------------------------------------------------------------------
if [[ -n "${ALERT_URL:-}" ]]; then
  alert_host="${ALERT_URL#*://}"
  alert_host="${alert_host%%[/?#]*}"
  alert_host="${alert_host##*@}"
  alert_host="${alert_host%%:*}"
  alert_host="${alert_host,,}"
  case "${ALERT_URL}" in
    https://*)
      if [[ -n "${DOMAIN:-}" && ( "${alert_host}" == "${DOMAIN,,}" || "${alert_host}" == *".${DOMAIN,,}" ) ]]; then
        bad "ALERT_URL is under DOMAIN, the Pi's to answer, so the standby's alert that the Pi stopped could"
        printf '      never arrive: give it a topic of its own on a service outside the house, such as ntfy.sh\n'
      else
        pass "ALERT_URL is https, outside the house"
      fi ;;
    *) bad "ALERT_URL is not https: it usually carries a topic or token, which"
       printf '      would be sent in clear\n' ;;
  esac
else
  note "ALERT_URL unset: a takeover of DNS_VIP, and a failed smoke test, tell nobody"
fi

# ---------------------------------------------------------------------------
# HEARTBEAT_URL is a healthchecks ping URL, and the UUID or ping key in it is
# the credential: anyone holding it can report this standby healthy.
# heartbeat.sh adds /fail and /log to it, so it must end at the check itself
# (healthchecks v4.4 hc/api/urls.py), and hands it to curl's config on stdin
# inside quotes, where a quote or '#' in the host sends every ping to the
# server's root instead. An '@' is refused only before the path, where it
# would make what follows it the host. In the path curl sends it as path.
#
# It is the alert that does not depend on the house, so its host must not be in
# it (invariant 4): a name under DOMAIN is AdGuard's rewrite to the gateway,
# whose Traefik drops this host, and the gateway and every address on
# LAN_SUBNET go down with the power and the WAN the check is there to watch.
# ---------------------------------------------------------------------------
heartbeat_shape='^https://[^/?#@[:space:]"\]+(/[^/?#[:space:]"\]+)+/?$'
heartbeat_home=""
if [[ "${HEARTBEAT_URL:-}" =~ ${heartbeat_shape} ]]; then
  heartbeat_home="$(HEARTBEAT_URL="${HEARTBEAT_URL}" DOMAIN="${DOMAIN:-}" PI_LAN_IP="${PI_LAN_IP:-}" \
                    STANDBY_LAN_IP="${STANDBY_LAN_IP:-}" DNS_VIP="${DNS_VIP:-}" LAN_SUBNET="${LAN_SUBNET:-}" \
                    python3 - 2>/dev/null <<'HOMEPY'
import ipaddress, os, urllib.parse

env = os.environ
host = (urllib.parse.urlsplit(env["HEARTBEAT_URL"]).hostname or "").rstrip(".")
domain = env.get("DOMAIN", "").lower().rstrip(".")
try:
    addr = ipaddress.ip_address(host)
except ValueError:
    addr = None

def inside():
    for name in ("PI_LAN_IP", "STANDBY_LAN_IP", "DNS_VIP"):
        try:
            if addr == ipaddress.ip_address(env.get(name, "")):
                return name
        except ValueError:
            pass
    try:
        if addr in ipaddress.ip_network(env.get("LAN_SUBNET", ""), strict=False):
            return "on LAN_SUBNET"
    except ValueError:
        pass
    return None

where = inside() if addr is not None else None
if not host:
    print("could not be read")
elif domain and (host == domain or host.endswith("." + domain)):
    print("%s is under DOMAIN, which AdGuard answers with the gateway's address" % host)
elif host == "localhost" or (addr is not None and addr.is_loopback):
    print("%s is this host" % host)
elif where:
    print("%s is %s" % (host, where))
else:
    print("outside")
HOMEPY
)"
fi
# HEALTHCHECKS_API_KEY is read once, by setup's heartbeat step while
# HEARTBEAT_URL is empty (../tools/healthchecks.py). healthchecks reads a key of
# 32 characters alone, and its write API refuses a read-only one, hcr_
# (hc/api/decorators.py at v5.0.3).
hc_key_ok=0
if [[ -n "${HEALTHCHECKS_API_KEY:-}" ]]; then
  if [[ "${HEALTHCHECKS_API_KEY}" == hcr_* ]]; then
    bad "HEALTHCHECKS_API_KEY is a read-only key, which cannot make the heartbeat's check: give a read-write one"
  elif [[ ! "${HEALTHCHECKS_API_KEY}" =~ ^[A-Za-z0-9_-]{32}$ ]]; then
    bad "HEALTHCHECKS_API_KEY is not a healthchecks API key, which is 32 letters, digits, dashes and underscores"
  else
    hc_key_ok=1
    [[ -z "${HEARTBEAT_URL:-}" ]] ||
      note "HEALTHCHECKS_API_KEY goes unused while HEARTBEAT_URL is set: empty it, and revoke it in the project"
  fi
fi
if [[ -z "${HEARTBEAT_URL:-}" && -n "${HEALTHCHECKS_API_KEY:-}" ]]; then
  (( hc_key_ok == 0 )) ||
    note "HEARTBEAT_URL unset: setup's heartbeat step makes the check from HEALTHCHECKS_API_KEY, and stores it"
elif [[ -z "${HEARTBEAT_URL:-}" ]]; then
  note "HEARTBEAT_URL unset: this standby off, a power cut and a WAN outage tell nobody"
elif [[ "${HEARTBEAT_URL}" != https://* ]]; then
  bad "HEARTBEAT_URL is not https: the check's UUID would cross the internet in clear, and"
  printf '      anyone on the path could report this standby healthy with it\n'
elif [[ ! "${HEARTBEAT_URL}" =~ ${heartbeat_shape} ]]; then
  bad "HEARTBEAT_URL is not a ping URL heartbeat.sh can extend: it needs a path with no empty segment,"
  printf "      and no query, fragment, space, quote or backslash, nor an '@' before the path (https://hc-ping.com/<uuid>)\n"
elif [[ "${HEARTBEAT_URL%/}" =~ /(fail|start|log|[0-9]+)$ ]]; then
  bad "HEARTBEAT_URL ends in /${BASH_REMATCH[1]}, a healthchecks endpoint: give the check's own URL,"
  printf '      to which heartbeat.sh adds /fail and /log itself\n'
elif [[ "${heartbeat_home}" != outside ]]; then
  bad "HEARTBEAT_URL's host ${heartbeat_home:-could not be read}: a check in the house goes"
  printf '      down with the gateway, the power and the WAN it is there to report (invariant 4)\n'
else
  pass "HEARTBEAT_URL is an https ping URL, which standby-heartbeat.timer pings every five minutes"
fi

# ---------------------------------------------------------------------------
# The diagrams are documentation that can break silently. A mermaid block that
# does not parse renders as an error box, and a diagram naming a variable this
# deployment does not have is the same defect as a check that cannot fail.
# They are the repository's alone, so make setup leaves them out.
# ---------------------------------------------------------------------------
docs=()
for doc in README.md AGENTS.md docs/*.md; do
  [[ -f "${doc}" ]] && docs+=("${doc}")
done
if ((INSTALL)); then
  :
elif [[ ${#docs[@]} -eq 0 ]]; then
  note "no README.md, AGENTS.md or docs/ to check for diagrams"
else
  mermaid="$(python3 - "${docs[@]}" <<'MERMAIDPY'
import pathlib, re, sys

RENDERABLE = {
    "flowchart", "graph", "sequenceDiagram", "stateDiagram", "stateDiagram-v2",
    "classDiagram", "erDiagram", "journey", "gantt", "pie", "gitGraph",
    "mindmap", "timeline", "quadrantChart", "requirementDiagram", "C4Context",
    "sankey-beta", "block-beta", "xychart-beta",
}
known = set(re.findall(r"(?m)^([A-Za-z_][A-Za-z0-9_]*)=",
                       pathlib.Path(".env.example").read_text()))
problems, blocks = [], 0

for path in sys.argv[1:]:
    lines = pathlib.Path(path).read_text().splitlines()
    inside, start, buf = False, 0, []
    for n, line in enumerate(lines, 1):
        if not inside and re.match(r"^\s*```mermaid\s*$", line):
            inside, start, buf = True, n, []
            continue
        if inside and re.match(r"^\s*```\s*$", line):
            inside, blocks = False, blocks + 1
            body = [b for b in buf if b.strip() and not b.strip().startswith("%%")]
            where = "%s:%d" % (path, start)
            if not body:
                problems.append("%s: empty mermaid block" % where)
                continue
            kind = body[0].strip().split()[0].rstrip(";")
            if kind not in RENDERABLE:
                problems.append("%s: '%s' is not a diagram type GitHub renders" % (where, kind))
            for b in buf:
                # A hardcoded colour is chosen while looking at one GitHub theme
                # and is unreadable in the other.
                if re.search(r"(?:fill|stroke|color)\s*:\s*#", b):
                    problems.append("%s: hardcoded colour, unreadable in one theme: %s"
                                    % (where, b.strip()[:52]))
                for var in re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", b):
                    if var not in known:
                        problems.append("%s: ${%s} is not in .env.example" % (where, var))
            continue
        if inside:
            buf.append(line)
    if inside:
        problems.append("%s:%d: mermaid fence is never closed" % (path, start))

print("\n".join("      " + p for p in sorted(set(problems))))
print("COUNT=%d" % blocks)
MERMAIDPY
)"
  mermaid_count="${mermaid##*COUNT=}"
  mermaid_problems="$(printf '%s' "${mermaid%%COUNT=*}" | sed '/^[[:space:]]*$/d')"
  if [[ "${mermaid}" != *COUNT=* ]]; then
    bad "the diagram check itself failed:"
    printf '%s\n' "${mermaid}" | sed 's/^/      /'
  elif [[ -z "${mermaid_problems}" ]]; then
    pass "${mermaid_count} mermaid diagram(s) well formed and naming only real variables"
  else
    bad "the documentation diagrams have problems:"
    printf '%s\n' "${mermaid_problems}"
  fi
fi

# ---------------------------------------------------------------------------
# Every timer schedule.sh writes names TZ's zone, and systemd refuses one
# whose zone it cannot read, so systemd's own parser judges TZ.
# ---------------------------------------------------------------------------
if [[ -n "${TZ:-}" ]]; then
  if ! command -v systemd-analyze >/dev/null; then
    note "TZ NOT checked as a zone: systemd-analyze is not installed here"
  elif systemd-analyze calendar "daily ${TZ}" >/dev/null 2>&1; then
    pass "TZ=${TZ} is a zone systemd reads, which every timer here names"
  else
    bad "TZ=${TZ} is not a zone systemd reads, and every timer schedule.sh writes names it: pick one from timedatectl list-timezones"
  fi
fi

# ---------------------------------------------------------------------------
# OnFailure= belongs in [Unit]. Placed in [Service] systemd warns once and
# carries on, so a misplaced line looks installed and alerts about nothing.
# ---------------------------------------------------------------------------
onfail="$(python3 - scripts/schedule.sh <<'ONFAILPY'
import re, sys

text = open(sys.argv[1]).read()
problems = []
units = 0
for body in re.findall(r"<<'?[A-Z]+'?\n(.*?)\n[A-Z]+\n", text, re.S):
    if "OnFailure" not in body and "${ONFAILURE}" not in body:
        continue
    units += 1
    section = None
    for line in body.splitlines():
        line = line.strip()
        if line.startswith("[") and line.endswith("]"):
            section = line
        elif (line.startswith("OnFailure=") or line == "${ONFAILURE}") and section != "[Unit]":
            problems.append("OnFailure appears in %s, where systemd ignores it" % (section or "no section"))
if not units:
    problems.append("no unit in schedule.sh carries OnFailure: the scan is broken, or nothing alerts")
print("\n".join(problems))
ONFAILPY
)"
if [[ -z "${onfail//[[:space:]]/}" ]]; then
  pass "every OnFailure= schedule.sh writes is in [Unit]"
else
  bad "an OnFailure= would be silently ignored:"
  printf '%s\n' "${onfail}" | sed 's/^/      /'
fi

# ---------------------------------------------------------------------------
# scripts/setup.sh is the install order. A script that is not part of it, and
# not deliberately outside it, is a step someone will forget to run.
# ---------------------------------------------------------------------------
# Deliberately not setup steps: sourced or called by other scripts, and the
# work the timers run. standby-watch.sh from standby-watch.timer, heartbeat.sh
# from standby-heartbeat.timer, alert.sh from standby-alert@.service, smoke.sh
# from standby-smoke.timer and make smoke. validate.sh is a step of its own.
outside=(lib.sh dns-clients.sh render.sh setup.sh alert.sh standby-watch.sh heartbeat.sh smoke.sh)
uncovered=""
for script in scripts/*.sh; do
  base="$(basename "${script}")"
  [[ " ${outside[*]} " == *" ${base} "* ]] && continue
  grep -q "scripts/${base}" scripts/setup.sh || uncovered+="${base} "
done
if [[ -z "${uncovered}" ]]; then
  pass "setup.sh covers every installer script"
else
  bad "not referenced by setup.sh, and not listed as outside it: ${uncovered}"
fi

# And every script it names has to exist and be runnable, as does every script
# systemd runs directly.
while read -r referenced; do
  [[ -n "${referenced}" ]] || continue
  [[ -x "${referenced}" ]] || bad "setup.sh runs ${referenced}, which is missing or not executable"
done < <(grep -o 'scripts/[A-Za-z0-9_.-]*\.sh' scripts/setup.sh | sort -u)
for script in scripts/*.sh; do
  [[ "${script}" == scripts/lib.sh || -x "${script}" ]] || bad "${script} is not executable"
done

note "pin, gateway.conf, dns-health.sh, lib.sh, render.sh, VRRP and sync-port parity with the gateway is checked by the gateway's validate.sh, not here"

if [[ ${fail} -eq 0 ]]; then
  echo "All checks passed."
else
  echo "Validation failed."
fi
exit "${fail}"
