#!/usr/bin/env bash
# Installs keepalived, which takes DNS_VIP from the gateway whenever the
# gateway stops advertising for it or its probes cost it more priority than this
# host's, and gives it back when the gateway recovers. The gateway's
# docs/07-standby.md has the mechanism, the weights and the acceptance drills.
#
# keepalived 2.3.3 drops a track script that is missing, or that its script
# user cannot run, and carries on with no health check at all: running, bidding
# for the VIP, and wrong. So a configuration that does not test clean is never
# installed, and the journal is read afterwards for the complaints that do not
# stop it.
#
# Idempotent: safe to re-run after changing .env or the template. With --check
# it changes nothing: it exits 0 where the files it installs are as .env and
# this checkout give them, and otherwise says how they differ and exits 1.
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

for var in DNS_VIP STANDBY_LAN_IP LAN_IF PI_LAN_IP DOMAIN; do
  [[ -n "${!var:-}" ]] || { echo "${var} is unset in .env." >&2; exit 1; }
done

CONF_DIR=/etc/keepalived
CONF="${CONF_DIR}/keepalived.conf"
CANDIDATE="${CONF_DIR}/keepalived.conf.candidate"
HEALTH="${CONF_DIR}/dns-health.sh"
DROPIN=/etc/systemd/system/keepalived.service.d/60-standby.conf

# What it installs, made before anything changes.
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT
render_trees "${ROOT}" "${STAGE}" keepalived >/dev/null
[[ -s "${STAGE}/keepalived/keepalived.conf" ]] ||
  { echo "The keepalived template rendered nothing." >&2; exit 1; }
cat >"${STAGE}/60-standby.conf" <<'DROPIN'
# Written by scripts/failover-setup.sh. A filter rebuild or a runaway container
# must cost the kernel a container, never the process bidding for DNS_VIP.
[Service]
OOMScoreAdjust=-900
DROPIN

if [[ "${1:-}" == --check ]]; then
  rc=0
  same_file "${STAGE}/keepalived/keepalived.conf" "${CONF}" || rc=1
  same_file "${ROOT}/config/static/keepalived/dns-health.sh" "${HEALTH}" || rc=1
  same_file "${STAGE}/60-standby.conf" "${DROPIN}" || rc=1
  ((rc)) || echo "keepalived's configuration, its probes and its unit are as .env and this checkout give them"
  exit "${rc}"
fi

command -v nft >/dev/null ||
  { echo "Install nftables first: apt install nftables" >&2; exit 1; }

# Without standby.nft's VRRP accept the gateway's adverts get in only as replies
# to this host's own, so each node would take the other for dead and both would
# claim DNS_VIP. That rule comes from the firewall step, never from here. Only
# the first VRRP rule counts: a drop above the accept takes every advert.
rules="$(nft list chain inet standby input 2>/dev/null)" || rules=""
vrrp_ok=0
while IFS= read -r rule; do
  [[ "${rule}" == *"ip protocol vrrp"* || "${rule}" == *"ip protocol 112"* ||
     "${rule}" == *"meta l4proto vrrp"* || "${rule}" == *"meta l4proto 112"* ]] || continue
  if [[ "${rule}" == *"ip saddr ${PI_LAN_IP} "* && "${rule}" == *"ip daddr ${STANDBY_LAN_IP} "* &&
        "${rule}" == *" accept"* ]]; then
    vrrp_ok=1
  fi
  break
done <<<"${rules}"
if [[ "${vrrp_ok}" -ne 1 ]]; then
  cat >&2 <<ERR
The loaded firewall does not admit VRRP from the gateway (${PI_LAN_IP}):
'nft list chain inet standby input' has no accept for it, or another VRRP
rule comes before that accept.

Apply the current standby.nft first, then re-run this script:

  make firewall
ERR
  exit 1
fi

# A broken third-party source, one added by hand, makes apt-get update fail
# for every source. That is no reason to stop while
# the Debian archive can still supply these two.
missing=()
# iputils-arping, not another arping: standby-watch.sh's duplicate-VIP test
# relies on its -D, which other implementations read differently.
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
if ! test_out="$(keepalived -t -f "${CANDIDATE}" 2>&1)" ||
   grep -qE "${KA_DROPPED}" <<<"${test_out}"; then
  echo "keepalived rejected the rendered configuration, so ${CONF} is unchanged:" >&2
  printf '%s\n' "${test_out}" | sed 's/^/  /' >&2
  exit 1
fi
conf_changed=0
if cmp -s "${CANDIDATE}" "${CONF}" 2>/dev/null; then
  rm -f "${CANDIDATE}"
else
  mv -f "${CANDIDATE}" "${CONF}"
  conf_changed=1
fi

unit_changed=0
if ! cmp -s "${STAGE}/60-standby.conf" "${DROPIN}" 2>/dev/null; then
  install -D -m 0644 -o root -g root "${STAGE}/60-standby.conf" "${DROPIN}"
  systemctl daemon-reload
  unit_changed=1
fi

# A reload keeps each script's last result and this host's state, so a changed
# configuration costs nothing. A restart gives DNS_VIP back for a few seconds if
# this host holds it. It happens only when keepalived is not running, or when
# the drop-in changed, which applies only to a new process.
systemctl enable --quiet keepalived
since="$(date +%s)"
if ! systemctl is-active --quiet keepalived || [[ ${unit_changed} -eq 1 ]]; then
  systemctl restart keepalived
  echo "keepalived (re)started."
elif [[ ${conf_changed} -eq 1 || ${health_changed} -eq 1 ]]; then
  systemctl reload-or-restart keepalived
  echo "keepalived reloaded with the new configuration."
else
  # Nothing changed, but the daemon's start-up lines may have rotated out of the
  # 32M journal long since. A reload re-runs the script checks and logs them
  # afresh, at no cost to this host's state.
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
  echo "keepalived has logged nothing readable since it was (re)loaded, so its track" >&2
  echo "scripts cannot be confirmed. Check 'journalctl -u keepalived -b' by hand." >&2
  exit 1
fi
if refusal="$(grep -E "${KA_REFUSED}" <<<"${journal}")"; then
  echo "keepalived refused the reload, and runs on with the configuration it had before:" >&2
  printf '%s\n' "${refusal}" | sed 's/^/  /' >&2
  echo "That change takes a restart, which releases DNS_VIP for a few seconds if this host" >&2
  echo "holds it: run 'sudo systemctl restart keepalived', then re-run this script." >&2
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
version="$(keepalived -v 2>&1)" || true
echo "${version%%$'\n'*}"

cat <<VERIFY

Verify:
  ip -4 addr show dev ${LAN_IF} to ${DNS_VIP}    listed only while this host holds DNS_VIP
  journalctl -u keepalived -b | grep STATE       every transition, with the time

A healthy gateway at ${PI_LAN_IP} outbids this host (150 against 100), so
BACKUP is the normal state here. With no adverts from the gateway, this host
takes DNS_VIP within about four seconds. The gateway's own failover-setup.sh is
what makes that the exception.
VERIFY
