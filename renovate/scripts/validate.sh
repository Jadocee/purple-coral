#!/usr/bin/env bash
# Pre-flight checks. Run before every change, not just the first. setup.sh
# runs it before it touches the host.
#
# Every check here enforces something AGENTS.md records, and each one can
# fail: a check that could not run says so and never counts as a pass. Do not
# disable a check to make a change pass. Change the check, and say why in
# AGENTS.md.
#
# The apps VM's checks of .env and of the firewall, where this VM keeps the
# same guarantee, and what it adds: that Renovate's container holds no more
# than a run needs, and Trivy's no more than a scan, that the run falls where
# renovate.json5's schedule expects it and the scan an hour after it, that
# the scan's list is one it can take, that the workflow it replaces runs only
# by hand, and that the token is in .env alone.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
fail=0

# make setup and make reload pass --install, and a check that passes is
# then not printed.
INSTALL=0
[[ "${1:-}" == --install ]] && INSTALL=1

pass() { ((INSTALL)) || printf 'OK    %s\n' "$1"; }
bad()  { printf 'FAIL  %s\n' "$1"; fail=1; }
note() { printf 'note  %s\n' "$1"; }

# What a Python check printed, each line to its kind. A line of no kind, or
# nothing at all, is a check that did not finish, and fails.
report() {
  local what="$1" output="$2" line
  [[ -n "${output}" ]] || { bad "${what} printed nothing, so it was NOT checked"; return; }
  while IFS= read -r line; do
    case "${line}" in
      "OK "*) pass "${line#OK }" ;;
      "FAIL "*) bad "${line#FAIL }" ;;
      "NOTE "*) note "${line#NOTE }" ;;
      ?*) bad "${what}: ${line}" ;;
    esac
  done <<<"${output}"
}
nl=$'\n'

# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
[[ -f .env ]] || { bad ".env is missing: cp .env.example .env, then fill it in"; exit 1; }
load_env "${ROOT}/.env"
command -v python3 >/dev/null || { bad "python3 is required for the checks below"; exit 1; }

# --- .env as the stacks and the scripts both read it --------------------------
# The stacks read .env as Compose did (tools/quadlet.py), more than KEY=value,
# and load_env reads nothing else. A quoted value, whitespace around it or
# around '=', a ' #' comment, a carriage return or an 'export' is one value in
# every container and another, or none, in every script: the gateway's
# validate.sh makes the same check for the same reason. '$' is refused
# outright: the stacks interpolate it and load_env does not.
envsyntax="$(python3 -I - .env <<'ENVPY'
import re, sys
out = []
for n, raw in enumerate(open(sys.argv[1], newline=""), 1):
    line = raw.rstrip("\n")
    if line.endswith("\r"):
        out.append("line %d ends in a carriage return (CRLF): the stacks drop it, the scripts keep it" % n)
        line = line[:-1]
    if re.match(r"\s*(#|$)", line):
        continue
    m = re.match(r"(\s*)(export\s+)?([A-Za-z_][A-Za-z0-9_]*)(\s*)=(.*)$", line)
    if not m:
        out.append("line %d is not KEY=value, so the scripts skip it" % n)
        continue
    lead, export, key, gap, value = m.groups()
    skipped = [why for wrong, why in ((lead, "is indented"), (export, "starts with 'export'"),
                                      (gap, "has a space before '='")) if wrong]
    if skipped:
        out.append("%s (line %d) %s: the stacks read it, the scripts skip the line" % (key, n, " and ".join(skipped)))
    elif value[:1] in ('"', "'"):
        out.append("%s (line %d) is quoted: the stacks strip the quotes, the scripts keep them" % (key, n))
    elif value != value.strip():
        out.append("%s (line %d) has whitespace around its value: the stacks trim it, the scripts keep it" % (key, n))
    elif " #" in value:
        out.append("%s (line %d) has ' #' in it: the stacks read the rest as a comment, the scripts as the value" % (key, n))
    elif "$" in value:
        out.append("%s (line %d) contains '$': the stacks interpolate it, the scripts do not" % (key, n))
print("\n".join(out) if out else "CLEAN")
ENVPY
)" || envsyntax=STOPPED
if [[ "${envsyntax}" == CLEAN ]]; then
  pass ".env is plain KEY=value throughout, so the stacks and the scripts read the same values"
elif [[ "${envsyntax}" == STOPPED ]]; then
  bad "the check of .env's lines stopped on the error above, so they were NOT checked"
else
  bad ".env has lines the stacks and the scripts read differently: write each as KEY=value, unquoted:"
  printf '%s\n' "${envsyntax}" | sed 's/^/      /'
fi

# It holds the token, which pushes to the branch every host deploys.
mode="$(stat -c %a .env 2>/dev/null)"
if [[ "${mode}" == 600 || "${mode}" == 400 ]]; then
  pass ".env is the operator's alone (${mode})"
else
  bad ".env is mode ${mode:-unknown}, and holds RENOVATE_TOKEN: chmod 600 .env"
fi

# --- the values themselves ------------------------------------------------------
fw_values="$(firewall_values)" ||
  fw_values="firewall_values in scripts/lib.sh did not run: LAN_IF, PI_LAN_IP, ADMIN_SUBNET and DNS_SERVERS were NOT checked"
values="$(FIREWALL_VALUES="${fw_values}" RENOVATE_TOKEN_FORM="${RENOVATE_TOKEN_FORM}" \
          python3 -I - .env .env.example <<'VALUES'
import ipaddress, os, re, sys

env = {}
for raw in open(sys.argv[1]):
    m = re.match(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)$", raw.rstrip("\n"))
    if m:
        env[m.group(1)] = m.group(2)
out = ["FAIL " + line for line in os.environ["FIREWALL_VALUES"].splitlines()]
def fail(msg): out.append("FAIL " + msg)
def note(msg): out.append("NOTE " + msg)

required = "TZ LAN_IF VM_RENOVATE_HOST PI_LAN_IP ADMIN_SUBNET DNS_SERVERS RENOVATE_REPOSITORY RENOVATE_TOKEN".split()
for k in required:
    if not env.get(k):
        fail(f"{k} is empty or missing")

try:
    vm = ipaddress.IPv4Address(env.get("VM_RENOVATE_HOST", ""))
except ValueError:
    fail(f"VM_RENOVATE_HOST={env.get('VM_RENOVATE_HOST', '')!r} is not an IPv4 address")
else:
    if not vm.is_private or vm.is_unspecified or vm.is_loopback or vm.is_link_local or vm.is_reserved:
        fail(f"VM_RENOVATE_HOST {vm} is not a LAN host's private address")
    if str(vm) == env.get("PI_LAN_IP"):
        fail("VM_RENOVATE_HOST is the Pi's address")
    if str(vm) in [s.strip() for s in env.get("DNS_SERVERS", "").split(",")]:
        fail("VM_RENOVATE_HOST is one of DNS_SERVERS")
    try:
        if vm in ipaddress.IPv4Network(env.get("ADMIN_SUBNET", ""), strict=True):
            fail("VM_RENOVATE_HOST lies inside ADMIN_SUBNET, which every host lets in for SSH")
    except ValueError:
        pass

repo = env.get("RENOVATE_REPOSITORY", "")
if repo and not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/[A-Za-z0-9._-]{1,100}", repo):
    fail(f"RENOVATE_REPOSITORY={repo!r} is not owner/name as GitHub names a repository")

token = env.get("RENOVATE_TOKEN", "")
if token and not re.fullmatch(os.environ["RENOVATE_TOKEN_FORM"], token):
    fail("RENOVATE_TOKEN is not a GitHub token as GitHub writes one: github_pat_..., or ghp_... for a classic one")
elif token.startswith("ghp_"):
    note("RENOVATE_TOKEN is a classic token, which reaches every repository its account can. A fine-grained "
         "one on this repository alone is what docs/02-install.md asks for")

level = env.get("RENOVATE_LOG_LEVEL", "")
if level and level not in ("trace", "debug", "info", "warn", "error", "fatal"):
    fail(f"RENOVATE_LOG_LEVEL={level!r} is none of trace, debug, info, warn, error and fatal")

alert = env.get("ALERT_URL", "")
if alert and not re.fullmatch(r"https?://[^\s\"\\]+", alert):
    fail("ALERT_URL is not an http or https URL free of quotes, backslashes and whitespace, which alert.sh needs")
elif alert.startswith("http://"):
    note("ALERT_URL is plain http: its topic, which is the credential, crosses the internet readable on the way")
elif not alert:
    note("ALERT_URL is empty, so a failed run tells nobody until make smoke is read")

# The gateway's key, as an authorized_keys line takes one after its options:
# a key of ML-DSA-44 with Ed25519, the kind the gateway's make renovate-key
# makes, and a comment of one word. Anything more would be read
# by sshd as more options or keys, under the forced command or around it.
status_key = env.get("GATEWAY_STATUS_KEY", "")
if status_key and not re.fullmatch(r"ssh-mldsa44-ed25519 AAAAE3NzaC1tbGRzYTQ0LWVkMjU1MTkAAAVA[A-Za-z0-9+/]{1792}"
                                   r"( [A-Za-z0-9._@-]{1,64})?", status_key):
    fail("GATEWAY_STATUS_KEY is not one public key as the gateway's make renovate-key SHOW=1 prints it "
         "(ssh-mldsa44-ed25519 AAAA... gateway-renovate-status)")
elif not status_key:
    note("GATEWAY_STATUS_KEY is empty, so the gateway's dashboard shows nothing of this VM's runs")

for k in ("HEALTH_DISK_PCT", "HEALTH_MEM_PCT", "HEALTH_PIDS_PCT"):
    v = env.get(k, "")
    if v and not re.fullmatch(r"[0-9]{1,3}( /[^ =]+=[0-9]{1,3})*", v):
        fail(f"{k}={v!r} is not a whole per cent")

# A key .env.example lacks is read by nothing: a typo, or a setting retired.
try:
    shipped = {m.group(1) for m in (re.match(r"([A-Za-z_][A-Za-z0-9_]*)=", raw) for raw in open(sys.argv[2])) if m}
except OSError as e:
    note(f".env.example could not be read ({e.strerror}), so .env's keys were NOT compared with it")
else:
    for k in sorted(set(env) - shipped):
        note(f"{k} is in .env and not in .env.example, so nothing reads it: a typo, or a setting since retired")

ok = [] if any(o.startswith("FAIL ") for o in out) else ["OK addresses, the repository, the token's form and the alert are consistent"]
print("\n".join(ok + out))
VALUES
)" || values+="${nl}FAIL the values check stopped on the error above, so nothing after it was checked"
report "the values check" "${values}"

# --- rendering --------------------------------------------------------------
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
if render_out="$(render_trees "${ROOT}" "${work}/real" nftables 2>&1)"; then
  pass "the firewall renders with this .env"
else
  bad "the firewall does not render with this .env:"
  printf '%s\n' "${render_out}" | grep ERROR | sed 's/^/      /'
fi
# A template may only use what render.sh substitutes.
known="$(sed -n "/^VARS='/,/'/p" scripts/render.sh | tr -d "'" | sed 's/^VARS=//' | tr ' ' '\n' | sed '/^$/d' | sort -u)"
used="$(grep -rhoE '\$\{[A-Za-z_][A-Za-z0-9_]*\}' config/templates | tr -d '${}' | sort -u)"
unknown="$(comm -13 <(printf '%s\n' "${known}") <(printf '%s\n' "${used}"))"
if [[ -z "${unknown}" ]]; then
  pass "every variable the templates use is one render.sh substitutes"
else
  bad "the templates use variables render.sh does not substitute: ${unknown//$'\n'/ }"
fi

# --- the firewall -----------------------------------------------------------
# nft -c needs a netlink socket even to parse: an unprivileged user namespace
# on Debian 13, else root, or passwordless sudo, each in an empty network
# namespace, as the apps VM's validate.sh checks its own.
nft_file="${work}/real/nftables/renovate.nft"
: > "${work}/nft.json"
if [[ ! -f "${nft_file}" ]]; then
  bad "the firewall did not render: its syntax was NOT checked"
elif ! command -v nft >/dev/null; then
  note "nft is not installed here: the firewall's syntax was NOT checked"
else
  if [[ $EUID -eq 0 ]]; then
    scratch=(unshare --net)
  elif unshare -rn true 2>/dev/null; then
    scratch=(unshare -rn)
  elif sudo -n true 2>/dev/null; then
    scratch=(sudo -n unshare --net)
  else
    scratch=()
  fi
  nft_rc=200
  if (( ${#scratch[@]} )); then
    nft_out="$("${scratch[@]}" nft -c -f "${nft_file}" 2>&1)"; nft_rc=$?
  fi
  case "${nft_rc}" in
    0) pass "the firewall parses (nft -c)" ;;
    200) note "the firewall's syntax was NOT checked: nft -c needs root, a user namespace or sudo" ;;
    *) bad "the firewall does not parse:"; printf '%s\n' "${nft_out}" | sed 's/^/      /' ;;
  esac
  # The table as nft reads it, for the walk below, loaded in a scratch
  # namespace beside a stand-in for a table another tool keeps on the VM, and
  # the whole ruleset listed before the file and after it: the walk holds the
  # file to its own table.
  if [[ "${nft_rc}" -eq 0 ]]; then
    printf 'table inet other {\n  chain output {\n    type filter hook output priority filter; policy accept;\n    counter\n  }\n}\n' \
      > "${work}/other.nft"
    "${scratch[@]}" sh -c 'nft -f "$2" && nft -j list ruleset > "$3" && nft -f "$1" &&
      nft -j list ruleset > "$4" && nft -j list table inet renovate' sh "${nft_file}" "${work}/other.nft" \
      "${work}/before.json" "${work}/after.json" > "${work}/nft.json" 2>/dev/null || : > "${work}/nft.json"
  fi
fi

# --- the firewall, walked ---------------------------------------------------
# That nft reads the file says nothing of what it does, so the table it
# listed above is walked as the kernel evaluates it, through the walk the
# VMs share (../tools/nftwalk.py): every chain on a hook sees each new
# connection, the first verdict in each decides, else its policy, and a drop
# in any is final. In: SSH from the Pi and ADMIN_SUBNET on LAN_IF, and
# nothing else but the ICMP types the input chain lists, with its policy
# drop. Nothing is forwarded. Out: every account as before but the one
# Renovate runs as, by its UID, which reaches DNS_SERVERS' 53, then HTTPS on
# the internet over IPv4, and never home. Renovate runs on pasta, so its
# containers' connections are that account's own sockets, and no bridge of
# its own reaches the forward hook. Every address and port the table names
# is walked at its edges, and a rule the walk cannot read fails rather than
# passing unread. And the file is held to its own table: firewall.sh loads
# it whole, so another table in it would take effect unwalked.
if [[ -s "${work}/nft.json" ]]; then
  fwwalk="$(STACK_UID="${STACK_UID}" STACK_TOOLS="${STACK_TOOLS}" python3 -I - "${work}/nft.json" \
            "${work}/before.json" "${work}/after.json" "${nft_file}" <<'FWWALK'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from nftwalk import named_tables, DHCP, HOME, LISTED, Table, Walk, alone, edges, flows_for, home, ip, net
env, out = os.environ, []
def fail(msg): out.append("FAIL " + msg)
lan_if = env["LAN_IF"]
vm, pi = ip(env["VM_RENOVATE_HOST"]), ip(env["PI_LAN_IP"])
admin = net(env["ADMIN_SUBNET"], strict=False)
resolvers = {ip(s.strip()) for s in env["DNS_SERVERS"].split(",") if s.strip()}
account = int(env["STACK_UID"])

host = Table(sys.argv[1], "table inet renovate", fail)
for hook in sorted(set(host.hooks) - {"input", "forward", "output"}):
    fail(f"table inet renovate has a chain on the {hook} hook, which the walk does not model")
for hook in ("input", "forward", "output"):
    if hook not in host.hooks:
        fail(f"table inet renovate has no chain on the {hook} hook")
for chain in host.hooks.get("input", []) + host.hooks.get("forward", []):
    if chain.get("policy", "accept") != "drop":
        fail(f"table inet renovate's {chain['hook']} chain {chain['name']} has the policy"
             f" {chain.get('policy', 'accept')}, so whatever no rule names passes")

if not out:
    named, flows, others = flows_for((host,))
    lan = net(f"{vm}/24", strict=False)
    near = [pi, *sorted(resolvers), lan.network_address + 1, vm - 1, vm + 1, admin.network_address,
            admin.broadcast_address, lan.broadcast_address - 1, ip("1.1.1.1"), ip("8.8.8.8")]
    v4 = sorted(a for a in named if a.version == 4)
    sources = [a for a in dict.fromkeys(near + v4) if a != vm]
    targets = [a for a in dict.fromkeys(near + v4 + sorted(a for h in HOME for a in edges(h[0], h[-1]))) if a != vm]
    w = Walk()

    # The VM's input: SSH from the Pi and ADMIN_SUBNET on LAN_IF, DHCP's
    # answer and the ICMP listed, and nothing else to this VM, from the LAN.
    v6 = [ip("fe80::1"), ip("fd00::1"), ip("2606:4700:4700::1111"), *sorted(a for a in named if a.version == 6)]
    for src in sources + list(dict.fromkeys(v6)):
        for proto, sport, dport in flows + others[src.version]:
            if (proto, sport, dport) == DHCP or (proto, dport) in LISTED:
                continue
            ssh = proto == "tcp" and dport == 22 and src.version == 4 and (src == pi or src in admin)
            w.expect(host, "pass" if ssh else "drop", "input",
                     "SSH from the Pi and ADMIN_SUBNET" if ssh else "nothing else from the LAN reaches this VM",
                     lan_if, src, None, vm if src.version == 4 else ip("fe80::2"), proto, sport, dport)
    for src in (pi, admin.network_address):
        w.expect(host, "drop", "input", "SSH on LAN_IF alone", "wg0", src, None, vm, "tcp", 40000, 22)

    # The VM routes nothing.
    for src in sources:
        for dst in (lan.network_address + 1, ip("1.1.1.1")):
            for proto, sport, dport in flows + others[4]:
                w.expect(host, "drop", "forward", "this VM routes nothing", lan_if, src, lan_if, dst, proto, sport,
                         dport)

    # The VM's output: every account but Renovate's as before, and Renovate's,
    # by its UID, to DNS_SERVERS' 53, then HTTPS on the internet, and never
    # home.
    for uid in (0, 1000, account):
        for dst in targets + [ip("2606:4700:4700::1111")]:
            for proto, sport, dport in flows + others[dst.version]:
                if uid != account:
                    want, label = "pass", "every other account's traffic passes"
                elif dst.version == 6:
                    want, label = "drop", "Renovate's account has no IPv6"
                elif dst in resolvers and dport == 53 and proto in ("tcp", "udp"):
                    want, label = "pass", "Renovate's account to DNS_SERVERS' 53"
                elif home(dst):
                    want, label = "drop", "Renovate's account never home"
                elif not dst.is_global:
                    continue
                else:
                    want = "pass" if (proto, dport) == ("tcp", 443) else "drop"
                    label = "Renovate's account to HTTPS" if want == "pass" else "Renovate's account to nothing past HTTPS"
                w.expect(host, want, "output", label, None, vm if dst.version == 4 else ip("fe80::2"), lan_if, dst,
                         proto, sport, dport, uid=uid)

    if w.wrong():
        fail(f"the table decides {w.wrong()} of {w.total} walked flows against its model:")
        out.extend(w.report())
    else:
        out.append(f"OK the table holds its model, walked over {w.total} flows. In come SSH from the Pi and"
                   " ADMIN_SUBNET and the ICMP listed, alone. Nothing is routed. UID"
                   f" {account} reaches DNS_SERVERS and HTTPS on the internet, never home, and every other"
                   " account passes")

# The file holds its own table and nothing else, in its text as well: a
# table made and deleted within it leaves the namespace above as it found
# it, and on the VM would delete a table of that name.
own = "inet renovate"
beside, touched = alone(own, sys.argv[2], sys.argv[3])
named, flushes = named_tables(sys.argv[4])
others = sorted(named - {own})
if flushes:
    fail(f"table {own}'s file flushes the whole ruleset: on the VM that empties every other table")
if others:
    fail(f"table {own}'s file names table {', '.join(others)} beside its own: one made and deleted there"
         " leaves this check's namespace as it found it, and on the VM deletes that table")
if beside:
    fail(f"table {own}'s file defines table {', '.join(beside)} beside it: firewall.sh would load it, and"
         " nothing here walks it")
if touched:
    fail(f"table {own}'s file flushes, deletes or adds to table {', '.join(touched)}, standing here for"
         " another tool's: firewall.sh would do the same to it")
if not beside and not touched and not others and not flushes:
    out.append(f"OK table {own}'s file holds that table alone, names no other, and leaves the tables beside it as"
               " it found them")
print("\n".join(out))
FWWALK
)" || fwwalk+="${nl}FAIL the walk of the firewall stopped on the error above, so it was NOT held to its model"
  report "the walk of the firewall" "${fwwalk}"
else
  note "the firewall was NOT walked against its model: nft did not list it in a scratch namespace"
fi

# --- Proxmox's firewall around the VM ---------------------------------------
pve="$(proxmox_firewall 2>&1)" || pve="CANNOT: ${pve}"
if [[ "${pve}" == CANNOT:* ]]; then
  bad "Proxmox's firewall for this VM does not render: ${pve#CANNOT: }"
else
  pvecheck="$(PVE="${pve}" python3 -I - <<'PVE'
import ipaddress, os, re
text = os.environ["PVE"].splitlines()
out = []
opts = dict(l.split(": ", 1) for l in text if re.match(r"^[a-z_]+: ", l))
for k, v in (("enable", "1"), ("policy_in", "DROP"), ("policy_out", "DROP"), ("dhcp", "0"), ("ipfilter", "1")):
    if opts.get(k) != v:
        out.append(f"FAIL Proxmox's file sets {k} to {opts.get(k)!r}, not {v}")
rules = [l for l in text if re.match(r"^(IN|OUT) ", l)]
if not rules or rules[-2:] != ["IN DROP # everything else, whatever policy_in says",
                               "OUT DROP -log info # everything else, whatever policy_out says"]:
    out.append("FAIL Proxmox's file does not end in a drop each way")
home = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10")]
for l in rules:
    m = re.match(r"^IN ACCEPT -source (\S+)", l)
    if m and "-dport 22" not in l and "-p icmp" not in l:
        out.append("FAIL Proxmox's file lets something in other than SSH and ping: " + l)
    m = re.match(r"^OUT ACCEPT -dest (\S+)(.*)$", l)
    if m and "the internet" in l:
        for n in m.group(1).split(","):
            net = ipaddress.ip_network(n)
            if any(net.overlaps(h) for h in home):
                out.append(f"FAIL Proxmox's file grants {net}, which is home, as the internet")
print("\n".join(out) if out else "OK Proxmox's file for this VM drops by default each way, lets in SSH and ping "
      "alone, and grants the internet as public ranges only")
PVE
)" || pvecheck="FAIL the check of Proxmox's file stopped on the error above"
  report "the check of Proxmox's file" "${pvecheck}"
fi

# --- compose.yaml -------------------------------------------------------------
# The service as the run resolves it (../tools/quadlet.py, which reads
# compose.yaml as Compose did), and the line that keeps the token out of
# the file. Renovate needs no capability, no port, no socket and no file of
# the host's: its cache is a volume of its own, and its clone, which carries
# the token, a tmpfs over the volume's repos/, never on the disk.
if ! grep -qxE '      RENOVATE_TOKEN:' compose.yaml; then
  bad "compose.yaml does not take RENOVATE_TOKEN from run.sh's environment as a bare key, so the token would be written somewhere"
fi
if config="$(python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --profile job --format json 2>&1)"; then
  composecheck="$(python3 -I -c '
import json, re, sys
c = json.load(sys.stdin)
out = []
svcs = c.get("services", {})
if set(svcs) != {"renovate"}:
    out.append("FAIL compose.yaml declares %s, not Renovate alone" % ", ".join(sorted(svcs)))
s = svcs.get("renovate", {})
image = s.get("image", "")
if not re.fullmatch(r"[a-z0-9./-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}", image):
    out.append("FAIL Renovate'"'"'s image %r is not pinned as name:tag@sha256:<index digest>" % image)
if s.get("profiles") != ["job"]:
    out.append("FAIL Renovate does not carry the job profile alone, so a start of the stacks would start it")
if s.get("network_mode") != "pasta":
    out.append("FAIL Renovate is not on pasta, whose connections are the account'"'"'s own, which the firewall polices")
if "no-new-privileges:true" not in (s.get("security_opt") or []):
    out.append("FAIL Renovate lacks no-new-privileges")
if s.get("cap_drop") != ["ALL"] or s.get("cap_add"):
    out.append("FAIL Renovate does not drop every capability, or adds one")
if s.get("privileged"):
    out.append("FAIL Renovate is privileged")
if not isinstance(s.get("pids_limit"), int) or s.get("pids_limit", 0) <= 0:
    out.append("FAIL Renovate has no PID limit, as every service in the estate has")
if s.get("ports"):
    out.append("FAIL Renovate publishes a port")
clone_in_memory = False
for v in s.get("volumes") or []:
    if v.get("type") == "volume" and v.get("source") == "cache" and v.get("target") == "/tmp/renovate":
        continue
    if v.get("type") == "tmpfs" and v.get("target") == "/tmp/renovate/repos":
        clone_in_memory = True
        if (v.get("tmpfs") or {}).get("mode") != 0o1777:
            out.append("FAIL the clone'"'"'s tmpfs is not mode 1777: it then takes the root-owned mountpoint'"'"'s, and every run after the first is refused its clone")
        continue
    out.append("FAIL Renovate mounts %s at %s: its cache volume and its clone'"'"'s tmpfs are all it may hold" % (v.get("source") or v.get("type"), v.get("target")))
if s.get("tmpfs"):
    out.append("FAIL Renovate has tmpfs mounts outside its volumes, %s" % ", ".join(s["tmpfs"]))
if not clone_in_memory:
    out.append("FAIL Renovate'"'"'s clone, whose remote carries the token, is not on a tmpfs at /tmp/renovate/repos, so a run killed partway leaves the token on the disk")
env = s.get("environment") or {}
want = {"RENOVATE_PLATFORM": "github", "RENOVATE_ONBOARDING": "false", "RENOVATE_REQUIRE_CONFIG": "required",
        "RENOVATE_ALLOWED_COMMANDS": "[\"^python3 tools/estate\\\\.py (sync-local-tags|facts --write|vm-image --write)$\"]"}
# The model prints an escaped dollar as written, and the container gets one.
for k, v in want.items():
    if (env.get(k) or "").replace("$$", "$") != v:
        out.append("FAIL Renovate'"'"'s %s is %r, not %r" % (k, env.get(k), v))
if "RENOVATE_TOKEN" not in env:
    out.append("FAIL Renovate is not given RENOVATE_TOKEN")
# Any other setting could undo one of these, RENOVATE_EXPOSE_ALL_ENV among
# them, which hands the token to every command a move runs.
extra = sorted(set(env) - set(want) - {"RENOVATE_TOKEN", "RENOVATE_REPOSITORIES", "LOG_LEVEL", "TZ"})
if extra:
    out.append("FAIL Renovate is given %s, beyond the settings held here: name each here with its reason, or drop it"
               % ", ".join(extra))
print("\n".join(out) if out else "OK compose.yaml runs Renovate alone, pinned, as a job, on pasta, with no capability, port, socket or host file, its clone in memory, and with the workflow'"'"'s settings and no other")
' <<<"${config}" 2>&1)" || composecheck="FAIL the check of compose.yaml stopped: ${composecheck}"
  report "the check of compose.yaml" "${composecheck}"
  if args="$(python3 -I "${STACK_TOOLS}/quadlet.py" run-args "${ROOT}" renovate --env-file /dev/null --rootless 2>&1 | tr '\0' ' ')" &&
     [[ "${args}" == *"--network pasta "* ]]; then
    pass "run.sh's podman run renders from compose.yaml, rootless, on pasta"
  else
    bad "run.sh's podman run does not render from compose.yaml: ${args:0:300}"
  fi
else
  bad "compose.yaml cannot be read with this .env:"
  printf '%s\n' "${config}" | grep -v -i token | sed 's/^/      /' | head -5
fi

# Trivy, the scan's job, as tightly: no capability, port, socket or file of
# the host's, its own volume alone, for its databases and what it found in
# each layer, and no setting but where that volume is. A credential in its
# environment may make a registry refuse the anonymous pull every image here
# takes (docs/decisions.md).
if config="$(python3 -I "${STACK_TOOLS}/quadlet.py" config "${ROOT}" --profile scan --format json 2>&1)"; then
  scancheck="$(MODEL="${config}" python3 -I - <<'TRIVY'
import json, os, re
c = json.loads(os.environ["MODEL"])
out = []
svcs = c.get("services", {})
if set(svcs) != {"trivy"}:
    out.append("FAIL the scan profile holds %s, not Trivy alone" % ", ".join(sorted(svcs)))
s = svcs.get("trivy", {})
image = s.get("image", "")
if not re.fullmatch(r"[a-z0-9./-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}", image):
    out.append("FAIL Trivy's image %r is not pinned as name:tag@sha256:<index digest>" % image)
if s.get("profiles") != ["scan"]:
    out.append("FAIL Trivy does not carry the scan profile alone, so a start of the stacks would start it")
if s.get("network_mode") != "pasta":
    out.append("FAIL Trivy is not on pasta, whose connections are the account's own, which the firewall polices")
if "no-new-privileges:true" not in (s.get("security_opt") or []):
    out.append("FAIL Trivy lacks no-new-privileges")
if s.get("cap_drop") != ["ALL"] or s.get("cap_add"):
    out.append("FAIL Trivy does not drop every capability, or adds one")
if s.get("privileged"):
    out.append("FAIL Trivy is privileged")
if not isinstance(s.get("pids_limit"), int) or s.get("pids_limit", 0) <= 0:
    out.append("FAIL Trivy has no PID limit, as every service in the estate has")
if s.get("ports"):
    out.append("FAIL Trivy publishes a port")
for v in s.get("volumes") or []:
    if not (v.get("type") == "volume" and v.get("source") == "trivy" and v.get("target") == "/cache"):
        out.append("FAIL Trivy mounts %s at %s: its own volume at /cache is all it may hold"
                   % (v.get("source") or v.get("type"), v.get("target")))
if s.get("tmpfs"):
    out.append("FAIL Trivy has tmpfs mounts, %s" % ", ".join(s["tmpfs"]))
env = s.get("environment") or {}
if env != {"TRIVY_CACHE_DIR": "/cache"}:
    out.append("FAIL Trivy is given %s, where TRIVY_CACHE_DIR=/cache is all it takes"
               % (", ".join(sorted(env)) or "nothing"))
print("\n".join(out) if out else "OK compose.yaml runs Trivy alone in the scan profile, pinned, on pasta, with no "
      "capability, port, socket, host file or credential, and its own volume for its cache")
TRIVY
)" || scancheck="FAIL the check of Trivy stopped on the error above"
  report "the check of Trivy in compose.yaml" "${scancheck}"
  if args="$(python3 -I "${STACK_TOOLS}/quadlet.py" run-args "${ROOT}" trivy --env-file /dev/null --rootless 2>&1 | tr '\0' ' ')" &&
     [[ "${args}" == *"--network pasta "* && "${args}" == *"--volume renovate_trivy:/cache "* ]]; then
    pass "scan.sh's podman run renders from compose.yaml, rootless, on pasta, with Trivy's volume"
  else
    bad "scan.sh's podman run does not render from compose.yaml: ${args:0:300}"
  fi
else
  bad "compose.yaml's scan profile cannot be read with this .env:"
  printf '%s\n' "${config}" | grep -v -i token | sed 's/^/      /' | head -5
fi

# The list scan.sh falls back on, which tools/estate.py makes with
# docs/facts.md from every directory's stack files, none of which this
# checkout holds: CI fails it stale. Here, each line as scan.sh takes it.
if [[ ! -f estate-images.txt ]]; then
  bad "estate-images.txt is missing, so a scan GitHub cannot serve has no list: python3 tools/estate.py facts --write makes it"
elif listed="$(python3 -I scripts/findings.py plan estate-images.txt 2>&1)"; then
  pass "estate-images.txt names $(grep -c $'\t' <<<"${listed}") images, each pinned by digest, on its host's platform"
else
  bad "estate-images.txt holds lines scan.sh cannot take:"
  grep -v $'\t' <<<"${listed}" | sed 's/^/      /' | head -5
fi

# --- the schedule -----------------------------------------------------------
# Monday's first six hours in Sydney are when renovate.json5 lets the week's
# digest refresh be proposed. A run outside them never proposes it. The
# timer's time, its weekday and its zone are held to renovate.json5's.
json5=../renovate.json5
if [[ ! -f "${json5}" ]]; then
  note "../renovate.json5 is absent: the run's time was NOT checked against Renovate's schedule"
else
  sched="$(RUN_AT="${RENOVATE_RUN_AT}" python3 -I - "${json5}" <<'SCHED'
import os, re, sys
text = open(sys.argv[1]).read()
out = []
m = re.fullmatch(r"Mon \*-\*-\* (\d{2}):(\d{2}):(\d{2}) (\S+)", os.environ["RUN_AT"])
if not m:
    print("FAIL RENOVATE_RUN_AT in scripts/lib.sh is not Mon *-*-* HH:MM:SS <zone>")
    sys.exit()
hour, zone = int(m.group(1)), m.group(4)
tz = re.search(r'^\s*timezone:\s*"([^"]+)"', text, re.M)
if not tz:
    out.append("FAIL renovate.json5 names no timezone")
elif tz.group(1) != zone:
    out.append(f"FAIL the run is at {zone}'s time, and renovate.json5 reads its schedule in {tz.group(1)}'s")
rule = re.search(r'matchUpdateTypes:\s*\["digest"\][^}]*?schedule:\s*\["([^"]+)"\]', text, re.S)
if not rule:
    out.append("FAIL renovate.json5 has no schedule for its digest group, which the run's time is held to")
else:
    f = rule.group(1).split()
    lo, _, hi = f[1].partition("-")
    if len(f) != 5 or f[4] != "1" or not (int(lo) <= hour <= int(hi or lo)):
        out.append(f"FAIL the run, Monday at {hour:02d}:{m.group(2)}, falls outside the digest group's schedule, {rule.group(1)!r}")
print("\n".join(out) if out else f"OK Renovate runs on Mondays at {hour:02d}:{m.group(2)} in {zone}, inside the hours "
      "renovate.json5 gives the week's digest refresh")
SCHED
)" || sched="FAIL the check of the run's time stopped on the error above"
  report "the check of the run's time" "${sched}"
fi
# The scan, on the run's day and in its zone, an hour after it at least: the
# 45 minutes a run may take and the 15 its job may wait, so that the two
# never hold the VM's memory at once.
scanat="$(RUN_AT="${RENOVATE_RUN_AT}" SCAN_AT="${RENOVATE_SCAN_AT:-}" python3 -I - <<'SCANAT'
import os, re
def read(at):
    m = re.fullmatch(r"Mon \*-\*-\* (\d{2}):(\d{2}):(\d{2}) (\S+)", at)
    return (int(m.group(1)) * 3600 + int(m.group(2)) * 60 + int(m.group(3)), m.group(4)) if m else None
run, scan = read(os.environ["RUN_AT"]), read(os.environ["SCAN_AT"])
if not run or not scan:
    print("FAIL RENOVATE_SCAN_AT in scripts/lib.sh is not Mon *-*-* HH:MM:SS <zone>, as the run's time is")
elif scan[1] != run[1]:
    print(f"FAIL the scan is at {scan[1]}'s time and the run at {run[1]}'s, so in one season the two could meet")
elif scan[0] - run[0] < 3600:
    print("FAIL the scan starts less than an hour after the run, inside what a run and its wait may take")
else:
    print(f"OK the scan starts {(scan[0] - run[0]) // 60} minutes after the run, on its day and in its zone")
SCANAT
)" || scanat="FAIL the check of the scan's time stopped on the error above"
report "the check of the scan's time" "${scanat}"
if command -v systemd-analyze >/dev/null; then
  for at in "the run's time:${RENOVATE_RUN_AT}" "the scan's time:${RENOVATE_SCAN_AT:-}"; do
    if next="$(systemd-analyze calendar "${at#*:}" 2>&1)"; then
      pass "systemd reads ${at%%:*}. Next: $(sed -n 's/^ *Next elapse: //p' <<<"${next}" | head -n1)"
    else
      bad "systemd cannot read ${at%%:*} '${at#*:}':"
      printf '%s\n' "${next}" | sed 's/^/      /' | head -3
    fi
  done
else
  note "systemd-analyze is not on this machine, so the run's and the scan's times were read by their pattern only"
fi

# --- the workflow it replaces, and renovate.json5 ------------------------------
# GitHub's runner is the fallback, by hand alone: a schedule there would run
# a second Renovate beside this one's, each pushing over the other's work.
workflow=../.github/workflows/renovate.yml
if [[ ! -f "${workflow}" ]]; then
  note "${workflow} is absent: that it runs by hand alone was NOT checked"
else
  wf="$(python3 -I - "${workflow}" "${json5}" <<'WF'
import os, re, sys
text = open(sys.argv[1]).read()
out = []
on = re.search(r"^on:\s*\n((?:[ \t]+.*\n|\s*\n)+)", text, re.M)
if not on:
    out.append("FAIL the workflow has no on: block")
else:
    if re.search(r"^\s+schedule:", on.group(1), re.M):
        out.append("FAIL the workflow still runs on a schedule, beside this VM's run")
    if not re.search(r"^\s+workflow_dispatch:", on.group(1), re.M):
        out.append("FAIL the workflow cannot be started by hand, so there is no fallback")
if "renovate/scripts/run.sh" not in text:
    out.append("FAIL the workflow does not run renovate/scripts/run.sh, so its run is not this VM's")
if "ghcr.io/renovatebot/renovate:" in text:
    out.append("FAIL the workflow names Renovate's image itself: compose.yaml is its one pin")
if "secrets.RENOVATE_TOKEN" not in text:
    out.append("FAIL the workflow does not take RENOVATE_TOKEN from the repository's secrets")
if os.path.isfile(sys.argv[2]):
    j = open(sys.argv[2]).read()
    if "renovate\\\\.yml" in j:
        out.append("FAIL renovate.json5 still has a manager for Renovate's image in renovate.yml")
    if "compose\\\\.yaml$/" not in j:
        out.append("FAIL renovate.json5's docker-compose manager does not read compose.yaml, so Renovate would not move its own pin")
    for cmd in re.findall(r'"(python3 tools/estate\.py [^"]+)"', j):
        if not re.fullmatch(r"python3 tools/estate\.py (sync-local-tags|facts --write|vm-image --write)", cmd):
            out.append(f"FAIL renovate.json5 runs {cmd!r} after a move, which RENOVATE_ALLOWED_COMMANDS refuses")
    # Renovate's image has no Python, and installs a tool for a task only
    # when the task names it, so a task running python3 without it fails.
    for task in re.finditer(r"postUpgradeTasks\s*:\s*\{", j):
        depth, end = 1, task.end()
        while depth and end < len(j):
            depth += {"{": 1, "}": -1}.get(j[end], 0)
            end += 1
        block = j[task.end():end]
        if "python3 " in block and not re.search(r"installTools\s*:\s*\{[^}]*\bpython\s*:", block):
            out.append("FAIL a postUpgradeTasks block in renovate.json5 runs python3 without installTools naming python, which Renovate's image lacks")
    # What facts --write makes must ride the move's branch, or the move
    # leaves it stale and CI fails the pull request.
    kept = re.search(r"fileFilters\s*:\s*\[([^\]]*)\]", j)
    for made in ("docs/facts.md", "renovate/estate-images.txt"):
        if not kept or f'"{made}"' not in kept.group(1):
            out.append(f"FAIL renovate.json5 keeps {made} out of a move's branch, so a move leaves it stale")
    # What makes a move safe to take: a release three days old at least, so
    # one its publisher pulls back is never proposed, images and Actions
    # pinned by digest, and a person merging each one.
    body = re.sub(r"^\s*//.*$", "", j, flags=re.M)
    hours = {"minute": 1 / 60, "hour": 1, "day": 24, "week": 168, "month": 720}
    if not re.search(r"^  minimumReleaseAge\s*:", body, re.M):
        out.append("FAIL renovate.json5 sets no minimumReleaseAge at its top, so a release is proposed as it appears")
    for age in re.findall(r"""["']?minimumReleaseAge["']?\s*:\s*([^,\n}]*)""", body):
        m = re.fullmatch(r"""\s*["'](\d+)\s*(minute|hour|day|week|month)s?["']\s*""", age)
        if not m or int(m.group(1)) * hours[m.group(2)] < 72:
            out.append(f"FAIL renovate.json5 waits {age.strip()} for a release, under the three days every pin waits")
    ext = re.search(r"^\s*extends\s*:\s*\[([^\]]*)\]", body, re.M)
    for preset in ("docker:pinDigests", "helpers:pinGitHubActionDigests"):
        if not ext or f'"{preset}"' not in ext.group(1):
            out.append(f"FAIL renovate.json5 does not extend {preset}, so a pin it proposes may name a tag alone")
    if re.search(r"""["']?automerge["']?\s*:\s*true|:automerge""", body, re.I):
        out.append("FAIL renovate.json5 merges a move by itself, where a person merges each one")
print("\n".join(out) if out else "OK the workflow runs by hand alone, through run.sh and compose.yaml, and "
      "renovate.json5 moves compose.yaml's pin, runs only the commands the run allows, keeps what they make on "
      "the move's branch, waits three days for a release, pins by digest and merges nothing")
WF
)" || wf="FAIL the check of the workflow stopped on the error above"
  report "the check of the workflow" "${wf}"
fi

# --- no secret in anything git holds ------------------------------------------
if [[ -n "${RENOVATE_TOKEN:-}" && ${#RENOVATE_TOKEN} -ge 16 ]]; then
  held="$(grep -rlF -- "${RENOVATE_TOKEN}" compose.yaml config docs scripts README.md AGENTS.md .env.example 2>/dev/null)"
  if [[ -n "${held}" ]]; then
    bad "RENOVATE_TOKEN's value is in ${held//$'\n'/, }: it belongs in .env alone, which git never sees"
  else
    pass "RENOVATE_TOKEN's value is in .env alone"
  fi
fi

# --- the scripts ------------------------------------------------------------
for f in scripts/*.sh; do
  if [[ "$(head -c 2 "${f}")" == '#!' ]] || [[ "${f}" == scripts/lib.sh ]]; then
    bash -n "${f}" || bad "${f} does not parse"
  fi
done
for f in scripts/*.py; do
  [[ -e "${f}" ]] || continue
  python3 -I -c 'import sys; compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec")' "${f}" ||
    bad "${f} does not parse"
done
if command -v shellcheck >/dev/null; then
  # One process a script, as many at once as there are processors: run as one,
  # ShellCheck was this check's slowest part, and so takes half the time or less.
  if sc="$(printf '%s\0' scripts/*.sh | xargs -0 -P "$(nproc)" -n 1 shellcheck -x -S warning 2>&1)"; then
    pass "shellcheck finds nothing at warning level"
  else
    bad "shellcheck:"; printf '%s\n' "${sc}" | sed 's/^/      /'
  fi
else
  note "shellcheck is not installed: the scripts were only parsed"
fi
# Every timer schedule.sh writes names TZ's zone, and systemd refuses one
# whose zone it cannot read, so systemd's own parser judges TZ.
if [[ -n "${TZ:-}" ]]; then
  if ! command -v systemd-analyze >/dev/null; then
    note "TZ NOT checked as a zone: systemd-analyze is not installed here"
  elif systemd-analyze calendar "daily ${TZ}" >/dev/null 2>&1; then
    pass "TZ=${TZ} is a zone systemd reads, which every timer here names"
  else
    bad "TZ=${TZ} is not a zone systemd reads, and every timer schedule.sh writes names it: pick one from timedatectl list-timezones"
  fi
fi
# A script nobody runs is worse than none: each is a setup.sh step, a unit
# schedule.sh installs, or a tool listed here as run by hand.
outside=(lib.sh render.sh validate.sh proxmox-firewall.sh)
for f in scripts/*.sh; do
  base="$(basename "${f}")"
  [[ " ${outside[*]} " == *" ${base} "* ]] && continue
  grep -qF "${base}" scripts/setup.sh scripts/schedule.sh ||
    bad "${base} is neither a setup.sh step, a scheduled unit nor listed as run by hand"
done

if [[ ${fail} -eq 0 ]]; then
  echo "All checks passed."
else
  echo "Validation failed."
fi
exit "${fail}"
