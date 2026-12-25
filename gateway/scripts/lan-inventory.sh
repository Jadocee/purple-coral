#!/usr/bin/env bash
# Who is on the LAN, and what does being there grant them.
#
#   sudo ./scripts/lan-inventory.sh              report, and diff against the baseline
#   sudo ./scripts/lan-inventory.sh --baseline   record the current set as the baseline,
#                                                refused while a source did not run
#   sudo ./scripts/lan-inventory.sh --baseline --force   record it anyway
#   sudo ./scripts/lan-inventory.sh --strict     a new address, or a source that
#                                                could not run, exits non-zero
#
# AGENTS.md §5: eight rendered enumerations treat presence on ${LAN_SUBNET}
# as a credential, and nothing recorded who held it or could notice a new
# holder. This is the record. It does not decide membership: the router's DHCP
# does that: it reports it, and says what each address is thereby entitled to.
#
# The grants are PARSED from the templates, never hardcoded here. A second copy
# of that list would drift from the first, which is the failure this repository
# keeps finding. If someone widens `lan-only`, the next run says so because it
# read the file. The firewall's are every rule in the nftables ruleset that
# admits by source, so a new one is listed without an edit here. They are read
# as render.sh renders them with this .env, so a new variable or a literal
# range counts like any other, rather than being resolved by a substitution of
# this script's own. A template whose shape changed enough to break the parse,
# or a member that is not an address range, is reported as a failure rather
# than an understated grant list.
#
# WHAT IT CANNOT SEE, and why that is not fixable here: the Pi is not the LAN's
# default gateway, so LAN traffic never crosses it. A device that never queries
# AdGuard and never addresses the Pi leaves no trace on this host at all. Every
# source below is a device volunteering something, not the Pi observing the
# segment. docs/02-networking.md records the same limit for DNS.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=scripts/trusted-admin.sh
source "${ROOT}/scripts/trusted-admin.sh"
load_env "${ROOT}/.env"

MODE=report
STRICT=0
FORCE=0
for arg in "$@"; do
  case "${arg}" in
    --baseline) MODE=baseline ;;
    --strict) STRICT=1 ;;
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# *//'; exit 0 ;;
    *) echo "Unknown argument: ${arg}" >&2; exit 1 ;;
  esac
done
require_pyyaml "$(basename "$0")" || exit 2

STATE_DIR=/var/lib/gateway-inventory
BASELINE="${STATE_DIR}/baseline.tsv"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

fail=0
skipped=()
pass() { printf 'ok    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }
# A source that could not run is not a source that found nothing: with AdGuard
# unreachable this reports an empty LAN and exits 0, which reads as "no new
# devices" and is vacuously true. Under --strict that is a failure, the same
# rule smoke.sh applies.
skip() { printf 'SKIP  %s\n' "$1"; skipped+=("$1"); return 0; }
need() { command -v "$1" >/dev/null 2>&1; }

# One line per sighting: address <TAB> source <TAB> detail. The same address
# from several sources is several lines. The report merges them, and keeping
# them separate is what lets it say HOW a device was seen.
SIGHTINGS="${WORK}/sightings.tsv"
: > "${SIGHTINGS}"

# ---------------------------------------------------------------------------
# AdGuard. The richest source by far: it is the one thing on this host that
# every compliant device talks to, and the one most likely to be unreachable,
# since it needs the admin credentials. It is asked at the address AdGuard
# fixes on gw_dns, as adguard-filters.sh explains: through Traefik, lan-only
# judges whatever address this host's connection is given on its way in.
# ---------------------------------------------------------------------------
if [[ -z "${ADGUARD_URL:-}" ]]; then
  agh_ip="$(stack_fixed_address adguardhome gw_dns 2>/dev/null)"
  [[ "${agh_ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && ADGUARD_URL="http://${agh_ip}:3000"
fi

if [[ -z "${ADGUARD_USER:-}" || -z "${ADGUARD_PASSWORD:-}" ]]; then
  if [[ -t 0 ]]; then
    echo "AdGuard's admin credentials are not in .env (ADGUARD_USER, ADGUARD_PASSWORD)."
    read -r -p "AdGuard username (blank to skip): " ADGUARD_USER
    [[ -n "${ADGUARD_USER}" ]] && { read -r -s -p "AdGuard password: " ADGUARD_PASSWORD; echo; }
  fi
fi

if [[ -z "${ADGUARD_USER:-}" || -z "${ADGUARD_PASSWORD:-}" ]]; then
  skip "AdGuard: no credentials, so the devices that only ever resolve are invisible to this run"
elif ! need curl; then
  skip "AdGuard: curl is not installed"
elif [[ -z "${ADGUARD_URL:-}" ]]; then
  bad "AdGuard: gw-adguardhome is not running on gw_dns, so the inventory below is missing its main source"
else
  COOKIES="${WORK}/cookies"
  # The credentials travel through the environment and a pipe, never argv, where
  # every local user could read them from the process list.
  export ADGUARD_USER ADGUARD_PASSWORD
  login_code="$(python3 -c 'import json, os
print(json.dumps({"name": os.environ["ADGUARD_USER"], "password": os.environ["ADGUARD_PASSWORD"]}))' |
    curl -sS --max-time 30 -o /dev/null -w '%{http_code}' -c "${COOKIES}" \
      -H 'Content-Type: application/json' --data-binary @- \
      "${ADGUARD_URL}/control/login" 2>/dev/null)"
  if [[ "${login_code}" != "200" ]]; then
    bad "AdGuard login returned ${login_code} (403: wrong ADGUARD_USER or ADGUARD_PASSWORD, 429: blocked after five failures). The inventory below is missing its main source"
  else
    agh() { curl -sS --max-time 30 -b "${COOKIES}" "${ADGUARD_URL}$1" 2>/dev/null; }
    agh /control/clients > "${WORK}/clients.json"
    agh /control/stats   > "${WORK}/stats.json"
    # Or AdGuard keeps the session for 30 days.
    agh /control/logout > /dev/null
    if python3 - "${WORK}/clients.json" "${WORK}/stats.json" >> "${SIGHTINGS}" <<'AGHPY'
import json, sys

clients_raw, stats_raw = sys.argv[1], sys.argv[2]

def load(path):
    try:
        with open(path) as fh:
            return json.load(fh)
    except Exception as exc:                       # noqa: BLE001 - reported by rc
        sys.exit("could not parse %s: %s" % (path, exc))

clients = load(clients_raw)
stats = load(stats_raw)

# Persistent clients: the ones an operator deliberately named. `ids` may hold an
# address, a CIDR, a MAC or a ClientID, only an address identifies a host here.
for c in clients.get("clients") or []:
    for ident in c.get("ids") or []:
        print("%s\tadguard-client\t%s" % (ident, c.get("name") or "-"))

# Auto-clients: what AdGuard worked out for itself, from rDNS or /etc/hosts.
for c in clients.get("auto_clients") or []:
    ip = c.get("ip")
    if ip:
        print("%s\tadguard-auto\t%s" % (ip, c.get("name") or c.get("source") or "-"))

# top_clients is an array of single-key maps, address -> query count. This is
# the only source that proves a device actually RESOLVED, rather than merely
# being known about.
for entry in stats.get("top_clients") or []:
    for ip, count in (entry or {}).items():
        print("%s\tadguard-stats\t%s queries" % (ip, count))
AGHPY
    then
      pass "AdGuard answered: $(grep -c 'adguard-' "${SIGHTINGS}") sightings across clients, auto-clients and stats"
    else
      bad "AdGuard answered but its response could not be parsed: see the error above"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# The Pi's own neighbour table. Only devices that have exchanged traffic with
# the Pi appear, which is a small set by design, but it is the only source
# that yields a MAC, and a MAC survives a DHCP lease changing.
# ---------------------------------------------------------------------------
if ! need ip; then
  skip "neighbour table: iproute2 is not installed"
else
  ip -4 neigh show 2>/dev/null |
    awk '/lladdr/ {print $1 "\tneighbour\t" $5}' >> "${SIGHTINGS}"
  pass "neighbour table: $(grep -c 'neighbour' "${SIGHTINGS}") addresses the Pi has spoken to"
fi

# ---------------------------------------------------------------------------
# WireGuard peers. They are not on ${LAN_SUBNET}. ${WG_SUBNET} is in the grants
# the household's routes need, and in admin-only only as WG_ADMIN_SUBNET.
# ---------------------------------------------------------------------------
# wg-easy runs in the host's network namespace, so the wg in its own image reads
# the same wg0. Nothing here installs wireguard-tools on the host, and wg-easy
# 15.5.0's image carries it: its Dockerfile adds the package, and its
# healthcheck runs /usr/bin/wg.
wg_show=()
if [[ ${EUID} -eq 0 ]] && need wg; then
  wg_show=(wg show wg0 allowed-ips)
elif [[ ${EUID} -eq 0 ]] && need podman; then
  wg_show=(timeout 20 podman exec gw-wg-easy wg show wg0 allowed-ips)
fi
if [[ ${#wg_show[@]} -eq 0 ]]; then
  skip "WireGuard peers: needs root, and the wg tool or root's podman to ask gw-wg-easy"
# A failed read is not an empty one: with wg-easy down there is no wg0, and
# reading that as "no peers configured" would drop every peer from the report.
elif ! wg_out="$("${wg_show[@]}" 2>"${WORK}/wg.err" </dev/null)"; then
  wg_err="$(head -n1 "${WORK}/wg.err")"
  skip "WireGuard peers: '${wg_show[*]}' failed${wg_err:+: ${wg_err}}"
else
  peers="$(printf '%s\n' "${wg_out}" |
           awk '{for (i=2; i<=NF; i++) if ($i ~ /\//) {split($i, a, "/"); print a[1] "\twireguard\tpeer " substr($1,1,8) "..."}}')"
  if [[ -n "${peers}" ]]; then
    printf '%s\n' "${peers}" >> "${SIGHTINGS}"
    pass "WireGuard: $(printf '%s\n' "${peers}" | wc -l) configured peers"
  else
    note "WireGuard: no peers configured on wg0"
  fi
fi

# A baseline from a run whose sources did not all answer lists less than the
# LAN holds, and every later run that does reach them then reports what they
# see as NEW, burying a real arrival among devices that were always there.
if [[ ${MODE} == baseline && ${FORCE} -eq 0 ]] && (( fail || ${#skipped[@]} )); then
  echo
  echo "FAIL  no baseline written: not every source answered, so it would understate the LAN."
  [[ ${#skipped[@]} -gt 0 ]] && printf '      - %s\n' "${skipped[@]}"
  [[ ${fail} -ne 0 ]] && echo "      - a source failed above"
  echo "      Fix the source and run it again, or record what was seen with --force"
  echo "      (make inventory-baseline FORCE=1), knowing later runs will report the rest as NEW."
  exit 1
fi

# ---------------------------------------------------------------------------
# The report. Grants are read out of the templates so this stays a mirror of
# the configuration rather than a second copy of it.
# ---------------------------------------------------------------------------
mkdir -p "${STATE_DIR}" 2>/dev/null || true

RENDERED="${WORK}/rendered"
{ trusted_admin_lan && admin_peers && render_trees "${ROOT}" "${RENDERED}" nftables traefik crowdsec squid; } > "${WORK}/render.log" 2>&1
render_rc=$?
# render.sh writes a credential at 0600 and everything else at 0644. Nothing
# here reads one, so none is left on disk for the length of the run.
find "${RENDERED}" -type f ! -perm -o=r -delete 2>/dev/null
if [[ ${render_rc} -ne 0 ]]; then
  bad "the templates did not render with this .env, so no grant can be read:"
  grep -v '^rendered \|^skipped ' "${WORK}/render.log" | sed 's/^/      /'
  report_rc=1
else
  LAN_SUBNET="${LAN_SUBNET}" ADMIN_SUBNET="${ADMIN_SUBNET}" WG_SUBNET="${WG_SUBNET}" \
  DMZ_SUBNET="${DMZ_SUBNET}" DOCKER_SUBNET="${DOCKER_SUBNET}" IOT_SUBNET="${IOT_SUBNET:-}" MODE="${MODE}" \
  python3 - "${RENDERED}" "${SIGHTINGS}" "${BASELINE}" <<'REPORTPY'
import ipaddress, os, pathlib, re, sys
import yaml

rendered, sightings_path, baseline_path = sys.argv[1], sys.argv[2], sys.argv[3]
mode = os.environ["MODE"]
# These only name the zone an address sits in, IOT_SUBNET's when the IoT
# network is declared. What it is GRANTED comes from the rendered files below,
# whatever variables or literals they hold.
subnets = {k: os.environ[k] for k in
           ("LAN_SUBNET", "ADMIN_SUBNET", "WG_SUBNET", "DMZ_SUBNET", "DOCKER_SUBNET", "IOT_SUBNET")}

def net(var):
    try:
        return ipaddress.ip_network(subnets[var], strict=False)
    except Exception:                              # noqa: BLE001
        return None

# --- the grants, parsed from the files that actually impose them -------------
# Each extractor returns the members its file lists, as written after
# rendering, or raises Unread. A grant with no members, or with one that is not
# an address range, is a PARSE FAILURE and is reported as such: a grant read
# short would otherwise tell an address it holds less than it does, and an empty
# one that it is entitled to nothing, the opposite of the truth.
class Unread(Exception):
    pass

def read(rel):
    p = pathlib.Path(rendered) / rel
    if not p.exists():
        raise Unread("%s was not rendered" % rel)
    return p.read_text()

def dig(doc, *keys):
    for k in keys:
        if not isinstance(doc, dict) or k not in doc:
            raise Unread("no %s" % ".".join(keys))
        doc = doc[k]
    return doc

def as_list(value, what):
    if not isinstance(value, list):
        raise Unread("%s is not a list" % what)
    return [str(v) for v in value]

def nft_set(text, name):
    # The set's own elements, and any `add element ... NAME { }` beside it.
    n = re.escape(name)
    lists = re.findall(r"\bset\s+%s\s*\{[^{}]*?\belements\s*=\s*\{([^{}]*)\}" % n, text)
    if not lists:
        raise Unread("no elements in set %s" % name)
    lists += re.findall(r"\b(?:add|create)\s+element\s+(?:\S+\s+)?\S+\s+%s\s*\{([^{}]*)\}" % n, text)
    return [e.strip() for l in lists for e in l.split(",") if e.strip()]

def nft_grants():
    # Every rule in the ruleset dmz-setup.sh loads that admits by source: an
    # accept naming one, and a drop or reject of every source outside one,
    # which leaves the rules after it to that range. The LAN's gate on
    # Traefik. Each is listed by the set it names, or by its chain where the
    # rule lists the addresses itself. A hand-kept list of sets missed
    # lan_nets. Any other rule naming a source must drop, reject or masquerade
    # it. One this cannot read: a negated accept, a jump, a verdict map, a
    # comparison by order, a rule split over lines or added from outside its
    # chain: could hide a grant, so it fails the parse. An accept by interface
    # names no range and is not listed, so a peer's line omits what wg0's own
    # accepts give it: AdGuard, Traefik and the internet. Nor is a drop
    # of every source outside a range that matches nothing but the interface,
    # DMZ_IF's on the DMZ's own addresses: it says which addresses arrive
    # there, and what they reach is granted by the interface.
    texts = {}
    for f in ("gateway.nft", "standby.nft", "iot.nft", "geo.nft"):
        if f == "gateway.nft" or (pathlib.Path(rendered) / "nftables" / f).exists():
            # As nftables 1.1.3 reads it (src/scanner.l:132-135): a quoted
            # string is one token, so a # in a log prefix comments nothing out,
            # and a commented-out line is no part of a rule or a set.
            texts[f] = re.sub(r'\bcomment\s+"[^"]*"|("[^"]*")|#[^\n]*',
                              lambda m: m.group(1) or "", read("nftables/" + f))
    found, every = {}, "\n".join(texts.values())
    for f, text in texts.items():
        chain = None
        try:
            for line in re.split(r"[\n;]", text):
                line = line.strip()
                if re.match(r"chain\s", line):
                    chain = line.split()[1]
                if not re.search(r"\bsaddr\b", line) or re.match(r"typeof\s", line):
                    continue
                # The geoblock only narrows the WireGuard port, which input
                # grants to any source: a country admitted there gains nothing.
                if chain == "geo_input":
                    continue
                verdict = (re.findall(r"\b(accept|drop|reject|masquerade)(?:\s+with\s.*)?$", line) or [None])[0]
                negated = re.search(r"\bsaddr\s+(?:!=|ne\b)", line) is not None
                if verdict == "masquerade" or (verdict in ("drop", "reject") and not negated):
                    continue
                src = re.findall(r"\bip6?\s+saddr\s+(?:==|eq\b|!=|ne\b)?\s*(?!(?:lt|gt|le|ge)\b)"
                                 r"(@\S+|\{[^{}]*\}|[^\s{}<>=!]+)", line)
                if (len(src) != 1 or len(re.findall(r"\bsaddr\b", line)) != 1
                        or line.split()[0] in ("add", "insert", "replace")
                        or verdict not in (("drop", "reject") if negated else ("accept",))):
                    raise Unread("cannot tell what this rule grants: %s" % line)
                if negated and not re.sub(r"\biif(?:name)?\s+\S+|\bip6?\s+saddr\s+(?:!=|ne\b)\s*(?:\{[^{}]*\}|\S+)"
                                          r"|\b(?:drop|reject)(?:\s+with\s.*)?$", "", line).strip():
                    continue
                if src[0].startswith("@"):
                    if src[0][1:] not in found:
                        found[src[0][1:]] = nft_set(every, src[0][1:])
                else:
                    found.setdefault(chain, []).extend(e for e in src[0].strip("{}").split(",") if e.strip())
        except Unread as exc:
            raise Unread("%s (%s)" % (f, exc))
    return found

def ip_allow_list(rel, name):
    return as_list(dig(yaml.safe_load(read(rel)), "http", "middlewares", name,
                       "ipAllowList", "sourceRange"), name)

def crowdsec_option(rel, option):
    plugin = dig(yaml.safe_load(read(rel)), "http", "middlewares", "crowdsec", "plugin", "crowdsec")
    return as_list(dig(plugin, option), option)

def whitelist(rel):
    wl = dig(yaml.safe_load(read(rel)), "whitelist")
    if not isinstance(wl, dict):
        raise Unread("whitelist is not a mapping")
    if wl.get("expression"):
        raise Unread("an expression whitelist names no address range")
    return [v for key in ("ip", "cidr") if key in wl for v in as_list(wl[key], key)]

def squid_allowed(rel):
    # Every `acl NAME src` line adds to NAME, and one line may list several
    # ranges. An allow line that names no such acl admits by something other
    # than source address, which cannot be expressed as a range here.
    text = read(rel)
    acls = {}
    for name, values in re.findall(r"^acl\s+(\S+)\s+src\s+(.*)$", text, re.M):
        acls.setdefault(name, []).extend(values.split())
    members = []
    for line in re.findall(r"^http_access\s+allow\s+(.*)$", text, re.M):
        named = [n for n in line.split() if n in acls]
        if not named:
            raise Unread("`http_access allow %s` names no src acl" % line.strip())
        for n in named:
            members.extend(acls[n])
    return members

def networks(members):
    nets, unread = [], []
    for m in members:
        s = m.strip().strip("\"'")
        try:
            if "-" in s:                           # an nft or Squid range, a-b
                lo, hi = (ipaddress.ip_address(x.strip()) for x in s.split("-", 1))
                nets.extend(ipaddress.summarize_address_range(lo, hi))
            else:
                nets.append(ipaddress.ip_network(s, strict=False))
        except (TypeError, ValueError):
            unread.append(s)
    return nets, unread

GRANTS, broken = [], []
try:
    SOURCES = [(label, "the firewall admits it by source", lambda m=members: m)
               for label, members in nft_grants().items()]
except Unread as exc:
    SOURCES = []
    broken.append(str(exc))
SOURCES += [
    ("lan-only",          "every chain-internal route",           lambda: ip_allow_list("traefik/dynamic/middlewares.yaml", "lan-only")),
    ("home-only",         "the recovery tools, with no session",  lambda: ip_allow_list("traefik/dynamic/middlewares.yaml", "home-only")),
    ("admin-only",        "chain-admin routes, with a session",   lambda: ip_allow_list("traefik/dynamic/middlewares.yaml", "admin-only")),
    ("crowdsec-whitelist","never earns a CrowdSec decision",      lambda: whitelist("crowdsec/whitelists.yaml")),
    ("clientTrustedIPs",  "skips the IP bouncer AND the WAF",     lambda: crowdsec_option("traefik/dynamic/crowdsec.yaml", "clientTrustedIPs")),
    ("squid",             "the forward proxy is offered",         lambda: squid_allowed("squid/gateway.conf")),
]

for label, what, extract in SOURCES:
    try:
        members = extract()
    except (Unread, yaml.YAMLError) as exc:
        broken.append("%s (%s)" % (label, (str(exc).splitlines() or [type(exc).__name__])[0]))
        continue
    nets, unread = networks(members)
    if unread:
        broken.append("%s (not an address range: %s)" % (label, ", ".join(unread)))
    elif not nets:
        broken.append("%s (no members)" % label)
    else:
        GRANTS.append((label, what, nets))

if broken:
    print("FAIL  could not read the membership of:")
    for b in broken:
        print("        %s" % b)
    print("      The grant columns below would understate what an address holds, so they are")
    print("      not printed. A template's shape changed. Fix the parse in this script.")
    sys.exit(1)

# --- merge the sightings ------------------------------------------------------
seen = {}
for line in pathlib.Path(sightings_path).read_text().splitlines():
    parts = line.split("\t")
    if len(parts) != 3:
        continue
    addr, source, detail = parts
    addr = addr.strip()
    try:
        ipaddress.ip_address(addr)                 # CIDRs, MACs and ClientIDs are not hosts
    except ValueError:
        continue
    rec = seen.setdefault(addr, {"sources": {}, "names": set()})
    rec["sources"][source] = detail
    if source in ("adguard-client", "adguard-auto") and detail not in ("-", ""):
        rec["names"].add(detail)

def where(addr):
    ip = ipaddress.ip_address(addr)
    for var in ("ADMIN_SUBNET", "LAN_SUBNET", "WG_SUBNET", "DMZ_SUBNET", "DOCKER_SUBNET", "IOT_SUBNET"):
        n = net(var)
        if n and ip.version == n.version and ip in n:
            return var
    return None

def grants_for(addr):
    ip = ipaddress.ip_address(addr)
    return [label for label, _, nets in GRANTS
            if any(ip.version == n.version and ip in n for n in nets)]

# --- baseline -----------------------------------------------------------------
current = set(seen)
if mode == "baseline":
    try:
        pathlib.Path(baseline_path).parent.mkdir(parents=True, exist_ok=True)
        pathlib.Path(baseline_path).write_text("".join(sorted(a + "\n" for a in current)))
        print("\nBaseline written: %d addresses at %s" % (len(current), baseline_path))
        print("Later runs report what has appeared or gone since.")
    except Exception as exc:                       # noqa: BLE001
        print("FAIL  could not write the baseline (%s): run with sudo" % exc)
        sys.exit(1)
    sys.exit(0)

# --- report -------------------------------------------------------------------
def order(addr):
    # IPv4 and IPv6 addresses do not compare, and both kinds can sit outside
    # every declared subnet, so they are ordered by version before value.
    ip = ipaddress.ip_address(addr)
    return (where(addr) or "zz", ip.version, int(ip))

label_w = max((len(a) for a in current), default=8)
print("\nInventory: %d addresses" % len(current))
if not current:
    print("  nothing was seen at all. With AdGuard skipped above that is expected, not reassuring.")

for addr in sorted(current, key=order):
    rec = seen[addr]
    zone = where(addr)
    name = sorted(rec["names"])[0] if rec["names"] else "-"
    print("\n  %-*s  %-22s %s" % (label_w, addr, name[:22], "in ${%s}" % zone if zone else "outside every declared subnet"))
    print("      seen by: %s" % ", ".join("%s (%s)" % (s, d) for s, d in sorted(rec["sources"].items())))
    held = grants_for(addr)
    print("      grants:  %s" % (", ".join(held) if held else "none: no grant's range contains it"))

# --- what changed -------------------------------------------------------------
baseline = pathlib.Path(baseline_path)
if not baseline.exists():
    print("\nNo baseline yet. Record one with --baseline, and later runs will report")
    print("what has appeared since, which a list alone cannot show.")
else:
    known = {l.strip() for l in baseline.read_text().splitlines() if l.strip()}
    new, gone = sorted(current - known), sorted(known - current)
    print("\nSince the baseline (%d addresses):" % len(known))
    if not new and not gone:
        print("  no change.")
    for addr in new:
        held = grants_for(addr)
        print("  NEW   %-*s  %s" % (label_w, addr,
              "holds " + ", ".join(held) if held else "holds no grant"))
    for addr in gone:
        print("  GONE  %-*s" % (label_w, addr))
    if new:
        print("\n  A new address is not necessarily a new device: the router serves DHCP, so a")
        print("  renewed lease reads as one arrival and one departure. Reserving the addresses")
        print("  that matter (docs/05-router.md §1) is what makes this signal trustworthy.")
        sys.exit(2)
REPORTPY
  report_rc=$?
fi
[[ ${report_rc} -eq 1 ]] && fail=1

echo
echo "What this cannot see"
echo "  The Pi is not the LAN's default gateway, so LAN traffic never crosses it."
echo "  Every source above is a device volunteering something: a DNS query, a packet"
echo "  addressed to the Pi, a VPN handshake. A device that does none of those is"
echo "  absent from this list and present on the LAN, holding every grant shown above."
echo "  Nothing on this host can close that gap. Only the router sees the segment."

if [[ ${#skipped[@]} -gt 0 ]]; then
  echo
  echo "${#skipped[@]} source(s) did not run: the inventory is narrower than it looks:"
  printf '  - %s\n' "${skipped[@]}"
fi

if [[ ${STRICT} -eq 1 ]]; then
  [[ ${report_rc} -eq 2 ]] && fail=1
  [[ ${#skipped[@]} -gt 0 ]] && fail=1
fi
exit "${fail}"
