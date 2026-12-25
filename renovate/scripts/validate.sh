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
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/validate-lib.sh
source "${STACK_TOOLS}/validate-lib.sh"
env_checks

# --- the values themselves ------------------------------------------------------
RENOVATE_TOKEN_FORM="${RENOVATE_TOKEN_FORM}" values_check <<'VALUES'
import os, re, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from envcheck import Values
v = Values(".env")
env, fail, note = v.env, v.fail, v.note
v.required("""TZ LAN_IF VM_RENOVATE_HOST PI_LAN_IP ADMIN_SUBNET DNS_SERVERS RENOVATE_REPOSITORY
RENOVATE_TOKEN""".split())
v.placeholders()
v.vm("VM_RENOVATE_HOST")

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

v.alert()
if not v.get("ALERT_URL"):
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
    if v.get(k) and not re.fullmatch(r"[0-9]{1,3}( /[^ =]+=[0-9]{1,3})*", v.get(k)):
        fail(f"{k}={v.get(k)!r} is not a whole per cent")

v.strangers()
v.finish("addresses, the repository, the token's form and the alert are consistent")
VALUES

# --- rendering --------------------------------------------------------------
render_checks nftables

# --- the firewall -----------------------------------------------------------
nft_file="${work}/real/nftables/renovate.nft"
: > "${work}/nft.json"
if nft_parses "${nft_file}"; then
  nft_listing renovate "${nft_file}" nft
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
  STACK_UID="${STACK_UID}" python_check "the walk of the firewall" "${work}" "${nft_file}" <<'FWWALK'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from nftwalk import DHCP, HOME, LISTED, Table, Walk, edges, flows_for, held_alone, home, ip, net
env, out = os.environ, []
def fail(msg): out.append("FAIL " + msg)
lan_if = env["LAN_IF"]
vm, pi = ip(env["VM_RENOVATE_HOST"]), ip(env["PI_LAN_IP"])
admin = net(env["ADMIN_SUBNET"], strict=False)
resolvers = {ip(s.strip()) for s in env["DNS_SERVERS"].split(",") if s.strip()}
account = int(env["STACK_UID"])

host = Table(sys.argv[1] + "/nft.json", "table inet renovate", fail)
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
            to = vm if src.version == 4 else ip("fe80::2")
            if (proto, sport, dport) == DHCP or (proto, dport) in LISTED:
                w.expect(host, "pass", "input", "DHCP's answer and the ICMP listed", lan_if, src, None, to, proto, sport,
                         dport)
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
        for dst in targets + list(dict.fromkeys(v6)):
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

    # What smoke.sh's ping of ff02::1 needs to hear an answer, and no more.
    w.pinged(host, lan_if, vm, (pi, admin.network_address), list(dict.fromkeys(v6)), flows, others)

    for t in (host,):
        for line in t.untried():
            fail(line)
    if w.wrong():
        fail(f"the table decides {w.wrong()} of {w.total} walked flows against its model:")
        out.extend(w.report())
    else:
        out.append(f"OK the table holds its model, walked over {w.total} flows. In come SSH from the Pi and"
                   " ADMIN_SUBNET and the ICMP listed, alone. Nothing is routed. UID"
                   f" {account} reaches DNS_SERVERS and HTTPS on the internet, never home, and every other"
                   " account passes")

out += held_alone("inet renovate", sys.argv[2], sys.argv[1] + "/nft")
print("\n".join(out))
FWWALK
else
  note "the firewall was NOT walked against its model: nft did not list it from a scratch namespace"
fi

# --- Proxmox's firewall around the VM ---------------------------------------
# What make proxmox-firewall prints, held to docs/01-proxmox.md section 5
# (../tools/pvewalk.py). This VM publishes nothing, and the Pi opens its SSH
# alone.
proxmox_check <<'PVEWALK'
import os, sys
sys.path.insert(0, os.environ["STACK_TOOLS"])
from pvewalk import walk
print("\n".join(walk("VM_RENOVATE_HOST", "config/templates/nftables/renovate.nft.tmpl", from_pi=(("tcp", 22),))))
PVEWALK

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
want = {"RENOVATE_PLATFORM": "github", "RENOVATE_EXIT_CODE_FOR_ERRORS": "true", "RENOVATE_ONBOARDING": "false", "RENOVATE_REQUIRE_CONFIG": "required",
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
# Monday in Sydney is when renovate.json5 lets the week's digest refresh be
# proposed. A run on another day never proposes it. The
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
    lo, _, hi = ("0-23" if f[1] == "*" else f[1]).partition("-")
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
    # A registry that dates no tag would have its moves held for good.
    dateless = [r for r in re.findall(r"\{[^{}]*\}", body) if "timestamp-optional" in r and '"docker"' in r]
    named = set(re.findall(r'"([a-z0-9.-]+)/\*\*"', " ".join(dateless)))
    for line in open("estate-images.txt", encoding="utf-8"):
        host = line.split()[1].split("/")[0] if line and line[0] != "#" else ""
        if "." in host and host != "docker.io" and host not in named:
            named.add(host)
            out.append(f"FAIL renovate.json5 has no rule for {host}, which may date no tag, so a move from it may never be proposed")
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

# --- scripts ----------------------------------------------------------------
scripts_check
timezone_check
run_by_something
validate_end
