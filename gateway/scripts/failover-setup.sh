#!/usr/bin/env bash
# Installs keepalived, which holds DNS_VIP on this Pi while its AdGuard, Unbound
# and clock pass their probes, and lets the standby (a Pi Zero 2 W running
# standby/) take it when they do not. docs/07-standby.md has
# the mechanism, the weights and the acceptance drills.
#
# Failover is optional. With DNS_VIP and STANDBY_LAN_IP both empty it is off:
# the router advertises PI_LAN_IP, and this removes whatever an earlier run
# installed, so no keepalived is left holding an address nothing advertises.
#
# keepalived drops a track script that is missing, or that its script user
# cannot run, and carries on with no health check at all: running, holding the
# VIP, and wrong. So a configuration that does not test clean is never
# installed, and the journal is read afterwards for the complaints that do not
# stop it.
#
# Idempotent: safe to re-run after changing .env or the template.
#
#   ./scripts/failover-setup.sh --check   changes nothing, and says how what is
#                                         installed differs from what .env and
#                                         this checkout give, exiting 1
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/in-force.sh
source "${STACK_TOOLS}/in-force.sh"
# shellcheck source=../tools/keepalived-log.sh
source "${STACK_TOOLS}/keepalived-log.sh"

require_root
load_env "${ROOT}/.env"

CONF_DIR=/etc/keepalived
CONF="${CONF_DIR}/keepalived.conf"
CANDIDATE="${CONF_DIR}/keepalived.conf.candidate"
HEALTH="${CONF_DIR}/dns-health.sh"
FLAG="${CONF_DIR}/handover"
DROPIN_DIR=/etc/systemd/system/keepalived.service.d
DROPIN="${DROPIN_DIR}/60-gateway.conf"
MARKER='^# Rendered by scripts/failover-setup.sh'

if [[ -z "${DNS_VIP:-}" && -z "${STANDBY_LAN_IP:-}" ]]; then
  [[ "${1:-}" != --check ]] || { echo "failover is off"; exit 0; }
  # A configuration this script did not write is someone else's to remove.
  if [[ -f "${CONF}" ]] && ! grep -qE "${MARKER}" "${CONF}"; then
    echo "Failover is off, but ${CONF} was not written by this script: keepalived left as it is."
    exit 0
  fi
  removed=()
  if systemctl is-active --quiet keepalived 2>/dev/null; then
    # Stopping releases DNS_VIP if this Pi held it.
    systemctl stop keepalived
    removed+=("the running keepalived")
  fi
  systemctl disable --quiet keepalived 2>/dev/null || true
  for f in "${CONF}" "${HEALTH}" "${FLAG}" "${DROPIN}"; do
    if [[ -e "${f}" ]]; then
      rm -f "${f}"
      removed+=("${f}")
    fi
  done
  if [[ " ${removed[*]} " == *" ${DROPIN} "* ]]; then
    systemctl daemon-reload
  fi
  if [[ ${#removed[@]} -gt 0 ]]; then
    echo "Failover is off. Removed what an earlier run installed:"
    printf '  %s\n' "${removed[@]}"
    echo "The keepalived package stays installed ('apt remove keepalived' drops it)."
  else
    echo "Failover is off (DNS_VIP and STANDBY_LAN_IP are empty in .env). Nothing to install."
  fi
  cat <<'OFF'

The router advertises PI_LAN_IP as the LAN's only resolver, and nothing covers
DNS while this Pi's AdGuard is down. To turn failover on, set DNS_VIP and
STANDBY_LAN_IP in .env and run, on this Pi first:

  make reload     (validate, up, dmz, failover and the rest, in that order)

then build the standby and install the sync, and change the router's DHCP DNS
to DNS_VIP alone last. docs/07-standby.md section 8 has the whole order.
OFF
  exit 0
fi

for var in DNS_VIP STANDBY_LAN_IP LAN_IF PI_LAN_IP DOMAIN; do
  [[ -n "${!var:-}" ]] ||
    { echo "${var} is unset in .env. Failover needs DNS_VIP and STANDBY_LAN_IP both, or neither." >&2; exit 1; }
done

PROBE_NAMES="vrrp-probe.${DOMAIN} alive.gw-health"

# What it installs, made before anything changes.
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT
render_trees "${ROOT}" "${STAGE}" keepalived >/dev/null
[[ -s "${STAGE}/keepalived/keepalived.conf" ]] ||
  { echo "The keepalived template rendered nothing." >&2; exit 1; }
cat >"${STAGE}/60-gateway.conf" <<'DROPIN'
# Written by scripts/failover-setup.sh. A filter rebuild or a runaway container
# must cost the kernel a container, never the process holding DNS_VIP. Should it
# end all the same, it is started again, or DNS_VIP would stay with the standby
# until somebody ran make failover. At 10 s a try, systemd's limit of 5 starts in
# 10 s never ends that.
[Service]
OOMScoreAdjust=-900
Restart=on-failure
RestartSec=10
DROPIN

if [[ "${1:-}" == --check ]]; then
  rc=0
  same_file "${STAGE}/keepalived/keepalived.conf" "${CONF}" || rc=1
  same_file "${ROOT}/config/static/keepalived/dns-health.sh" "${HEALTH}" || rc=1
  same_file "${STAGE}/60-gateway.conf" "${DROPIN}" || rc=1
  ((rc)) || echo "keepalived's configuration, its probes and its unit are as .env and this checkout give them"
  exit "${rc}"
fi

command -v nft >/dev/null ||
  { echo "Install nftables first: apt install nftables" >&2; exit 1; }

# Without the VRRP accept the standby's adverts get in only as replies to this
# Pi's own, so each node would take the other for dead and both would claim
# DNS_VIP. That rule comes from the firewall step, never from here, and sits in
# standby_vrrp, which input jumps to. It is read in place of the jump, as nft
# evaluates it. Only the first VRRP rule counts: a drop above the accept takes
# every advert.
table="$(nft list table inet gateway 2>/dev/null)" || table=""
chain_rules() {
  sed -n "/^\tchain $1 {\$/,/^\t}\$/p" <<<"${table}" | sed '1d;$d'
}
rules="$(chain_rules input | while IFS= read -r rule; do
  if [[ "${rule}" =~ ^[[:space:]]*jump\ (standby_[a-z_]+)([[:space:]]|$) ]]; then
    chain_rules "${BASH_REMATCH[1]}"
  else
    printf '%s\n' "${rule}"
  fi
done)"
vrrp_ok=0
while IFS= read -r rule; do
  [[ "${rule}" == *"ip protocol vrrp"* || "${rule}" == *"ip protocol 112"* ||
     "${rule}" == *"meta l4proto vrrp"* || "${rule}" == *"meta l4proto 112"* ]] || continue
  if [[ "${rule}" == *"ip saddr ${STANDBY_LAN_IP} "* && "${rule}" == *"ip daddr ${PI_LAN_IP} "* &&
        "${rule}" == *" accept"* ]]; then
    vrrp_ok=1
  fi
  break
done <<<"${rules}"
if [[ "${vrrp_ok}" -ne 1 ]]; then
  cat >&2 <<ERR
The loaded firewall does not admit VRRP from the standby (${STANDBY_LAN_IP}):
'nft list table inet gateway' has no accept for it in standby_vrrp, or another
VRRP rule comes before that accept.

Apply the current firewall first, then re-run this script:

  make dmz
ERR
  exit 1
fi

# A broken third-party source: packagecloud's empty trixie index is the one
# seen here (AGENTS.md §8): makes apt-get update fail for every source. That
# is no reason to stop while the Debian archive can still supply these two.
missing=()
# iputils-arping, not another arping: smoke.sh's duplicate-VIP test relies on
# its -D, which other implementations read differently.
for pkg in keepalived bind9-dnsutils iputils-arping; do
  grep -q 'install ok installed' < <(dpkg-query -W -f='${Status}' "${pkg}" 2>/dev/null) ||
    missing+=("${pkg}")
done
if [[ ${#missing[@]} -gt 0 ]]; then
  if ! apt-get update; then
    echo "WARNING: apt-get update reported errors. Continuing if ${missing[*]} can still be installed." >&2
  fi
  for pkg in "${missing[@]}"; do
    candidate="$(apt-cache policy "${pkg}" 2>/dev/null | sed -n 's/^[[:space:]]*Candidate:[[:space:]]*//p')"
    if [[ -z "${candidate}" || "${candidate}" == "(none)" ]]; then
      echo "${pkg} has no installable candidate. Repair the apt sources, then re-run." >&2
      exit 1
    fi
  done
  DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing[@]}"
fi

# The probes run as this user. The package does not create it, and under
# enable_script_security a missing user is no fallback to root: every script is
# removed and the instance runs unchecked.
if ! id -u keepalived_script >/dev/null 2>&1; then
  useradd --system --no-create-home --home-dir /nonexistent \
    --shell /usr/sbin/nologin keepalived_script
fi

# Copies, root-owned all the way down, never symlinks into the checkout: the
# script runs as keepalived_script, and a path it could write would let it
# rewrite the probe that decides who answers the LAN's DNS. keepalived 2.3.3
# checks a script's permissions only when it would run it as root
# (lib/notify.c), so these modes, set again at every run, are the only check.
mkdir -p "${CONF_DIR}"
chown root:root "${CONF_DIR}"
chmod 0755 "${CONF_DIR}"
health_changed=0
cmp -s "${ROOT}/config/static/keepalived/dns-health.sh" "${HEALTH}" 2>/dev/null || health_changed=1
install -m 0755 -o root -g root "${ROOT}/config/static/keepalived/dns-health.sh" "${HEALTH}"

# Tested where it will live, beside the scripts and user it names, and moved
# into place only once it passes, so a bad render never replaces a good file.
# The test needs both: it resolves the interface and runs the script checks.
trap 'rm -rf "${STAGE}"; rm -f "${CANDIDATE}"' EXIT
install -m 0644 -o root -g root "${STAGE}/keepalived/keepalived.conf" "${CANDIDATE}"
ka_version="$(keepalived -v 2>&1 | head -n 1)" || true
test_rc=0
test_out="$(keepalived -t -f "${CANDIDATE}" 2>&1)" || test_rc=$?
if [[ ${test_rc} -ne 0 ]] || grep -qE "${KA_DROPPED}" <<<"${test_out}"; then
  echo "${ka_version:-keepalived} rejected the rendered configuration (exit ${test_rc}), so ${CONF} is unchanged:" >&2
  printf '%s\n' "${test_out:-(no output)}" | sed 's/^/  /' >&2
  exit 1
fi
conf_changed=0
if cmp -s "${CANDIDATE}" "${CONF}" 2>/dev/null; then
  rm -f "${CANDIDATE}"
else
  mv -f "${CANDIDATE}" "${CONF}"
  conf_changed=1
fi

mkdir -p "${DROPIN_DIR}"
unit_changed=0
if ! cmp -s "${STAGE}/60-gateway.conf" "${DROPIN}" 2>/dev/null; then
  install -m 0644 -o root -g root "${STAGE}/60-gateway.conf" "${DROPIN}"
  systemctl daemon-reload
  unit_changed=1
fi

# A reload keeps each script's last result and this Pi's state, so a changed
# configuration costs nothing. A restart releases DNS_VIP for a few seconds and
# resets the handover flag. It happens only when keepalived is not running, or
# when the drop-in changed, which applies only to a new process.
systemctl enable --quiet keepalived
since="$(date +%s)"
if ! systemctl is-active --quiet keepalived || [[ ${unit_changed} -eq 1 ]]; then
  systemctl restart keepalived
  echo "keepalived (re)started."
elif [[ ${conf_changed} -eq 1 || ${health_changed} -eq 1 ]]; then
  systemctl reload-or-restart keepalived
  echo "keepalived reloaded with the new configuration."
else
  # Nothing changed, but its start-up lines may have rotated out of the journal
  # since. A reload re-runs the script checks and logs them again. It keeps the
  # handover flag, which only a start resets.
  systemctl reload keepalived
  echo "keepalived already running this configuration. Reloaded to re-check its track scripts."
fi
sleep 5

if ! systemctl is-active --quiet keepalived; then
  echo "keepalived is not running. Recent log:" >&2
  journalctl -u keepalived -n 30 --no-pager >&2
  exit 1
fi

# is-active proves only that the process is alive. The ways this goes wrong
# quietly are all in its log, so the log has to have something in it.
journal="$(journalctl -u keepalived -b --since "@${since}" --no-pager -o cat 2>&1)" || journal=""
if [[ -z "${journal//[[:space:]]/}" || "${journal}" == "-- No entries --" ]]; then
  echo "keepalived has logged nothing readable since this run started or reloaded it, so" >&2
  echo "its track scripts cannot be confirmed. Check 'journalctl -u keepalived -b' by hand." >&2
  exit 1
fi
if refusal="$(grep -E "${KA_REFUSED}" <<<"${journal}")"; then
  echo "keepalived refused the reload, and runs on with the configuration it had before:" >&2
  printf '%s\n' "${refusal}" | sed 's/^/  /' >&2
  echo "That change takes a restart, which releases DNS_VIP for a few seconds: run" >&2
  echo "'systemctl restart keepalived', then re-run this script." >&2
  exit 1
fi
if complaints="$(grep -E "${KA_DROPPED}" <<<"${journal}")"; then
  echo "keepalived is running without some of its health checks:" >&2
  printf '%s\n' "${complaints}" | sed 's/^/  /' >&2
  echo "Fix the cause, then re-run this script. DNS_VIP is not safe to rely on until then." >&2
  exit 1
fi
state="$(grep -E 'Entering [A-Z]+ STATE' <<<"${journal}" | tail -n1 || true)"
echo "keepalived running, every track script kept.${state:+ Last transition: ${state}}"
echo "${ka_version}"

# keepalived asks both names every few seconds. Left in AdGuard's query log they
# are most of what it writes to the SD card, and they make this Pi its busiest
# client. The standby's adguard-setup.sh sets the same two on its side.
if [[ -n "${ADGUARD_USER:-}" && -n "${ADGUARD_PASSWORD:-}" ]]; then
  agh_ip="$(stack_fixed_address adguardhome gw_dns 2>/dev/null)" || agh_ip=""
  if [[ -z "${agh_ip}" ]]; then
    echo "keepalived is done, but the stacks give gw-adguardhome no address on gw_dns, so" >&2
    echo "the probe names could not be kept out of its query log. make validate says why." >&2
    exit 1
  fi
  agh_rc=0
  AGH_URL="http://${agh_ip}:3000" PROBE_NAMES="${PROBE_NAMES}" python3 - <<'IGNOREPY' || agh_rc=$?
import base64, json, os, sys, urllib.error, urllib.request

base = os.environ["AGH_URL"]
names = os.environ["PROBE_NAMES"].split()
# Credentials come from the environment load_env exported, never from argv.
auth = "Basic " + base64.b64encode(
    ("%s:%s" % (os.environ["ADGUARD_USER"], os.environ["ADGUARD_PASSWORD"])).encode()).decode()
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

def call(method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data=data, method=method)
    req.add_header("Authorization", auth)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with opener.open(req, timeout=15) as resp:
            raw = resp.read()
    except urllib.error.HTTPError as exc:
        sys.exit("%s %s: HTTP %d %s" % (method, path, exc.code,
                 exc.read(200).decode(errors="replace").strip()))
    except (urllib.error.URLError, OSError) as exc:
        sys.exit("%s %s: %s" % (method, path, getattr(exc, "reason", exc)))
    if method != "GET":
        return None
    try:
        return json.loads(raw)
    except ValueError:
        # Before the wizard every path redirects to install.html. That is a
        # fresh install, not a fault: exit 3 tells the caller to leave a note.
        print("GET %s did not return JSON: AdGuard's setup wizard has not been run." % path,
              file=sys.stderr)
        sys.exit(3)

# Read, merge, write back whole: the PUT replaces the configuration, and
# enabled and anonymize_client_ip are required (null is a 422), so everything
# the operator set survives and only the two names are added.
for kind, required in (("querylog", ("enabled", "anonymize_client_ip", "interval")),
                       ("stats", ("enabled", "interval"))):
    current = call("GET", "/control/%s/config" % kind)
    absent = [k for k in required if current.get(k) is None]
    if absent:
        sys.exit("/control/%s/config lacks %s. Not writing a partial configuration"
                 % (kind, ", ".join(absent)))
    ignored = list(current.get("ignored") or [])
    have = {n.lower() for n in ignored}
    ignored += [n for n in names if n.lower() not in have]
    body = dict(current)
    body.update(ignored=ignored, ignored_enabled=True)
    call("PUT", "/control/%s/config/update" % kind, body)

    after = call("GET", "/control/%s/config" % kind)
    kept = {n.lower() for n in after.get("ignored") or []}
    lost = [n for n in names if n.lower() not in kept]
    if lost or after.get("ignored_enabled") is not True:
        sys.exit("%s: AdGuard accepted the update but does not ignore %s"
                 % (kind, ", ".join(lost) or "anything (ignored_enabled is off)"))
    print("OK    %s ignores %s" % ("query log" if kind == "querylog" else "statistics",
                                 ", ".join(names)))
IGNOREPY
  if [[ ${agh_rc} -eq 3 ]]; then
    # setup.sh runs this step before the operator can reach the wizard, so a
    # fresh install must not stop here. The lists are applied on the next run.
    echo "NOTE  AdGuard's wizard is not done yet, so the probe names are not yet kept out"
    echo "      of its query log. Re-run 'make failover' after the wizard."
  elif [[ ${agh_rc} -ne 0 ]]; then
    echo "keepalived is done, but AdGuard's ignore lists could not be set (above)." >&2
    echo "Re-run this script once AdGuard answers with ADGUARD_USER and ADGUARD_PASSWORD." >&2
    exit 1
  fi
else
  cat <<NOTE

ADGUARD_USER and ADGUARD_PASSWORD are not in .env, so the probe names are still
written to AdGuard's query log and statistics. Either set both and re-run this
script, or add these under Settings > General settings > Query logs > Ignored
domains, and again under Statistics > Ignored domains:

    vrrp-probe.${DOMAIN}
    alive.gw-health
NOTE
fi

cat <<VERIFY

Verify:
  ip -4 addr show dev ${LAN_IF} to ${DNS_VIP}    listed here while this Pi holds DNS_VIP
  journalctl -u keepalived -b | grep STATE       every transition, with the time
  make failover-status                           holder, handover flag, standby probes

Until the standby answers at ${STANDBY_LAN_IP}, this Pi holds DNS_VIP alone.
VERIFY
