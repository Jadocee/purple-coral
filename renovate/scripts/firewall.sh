#!/usr/bin/env bash
# Renders the VM firewall (table inet renovate) from .env, checks it, applies
# it, and puts the previous table back unless 'keep' is typed from a session
# that still works. Any failure or signal before then also puts it back. The
# apps VM's script, for this VM's table.
#
#   --check   render and check only. Exit 0 when it matches what is loaded
#             and what the next boot loads
#
# Only table inet renovate is ever touched. Any other table sits beside it
# and is never flushed, snapshotted or restored from here, as on every host,
# where the rootful ones keep netavark's for Podman: a restore of the whole
# ruleset would bring back such rules as they were before the containers
# started since.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

mode=apply
[[ "${1:-}" == "--check" ]] && mode=check

require_root
load_env "${ROOT}/.env"
command -v nft >/dev/null || { echo "Install nftables: apt install nftables" >&2; exit 1; }

# The values the ruleset is rendered from, held to lib.sh's firewall_values.
# validate.sh fails them too, but `make firewall`, `setup.sh --only firewall`
# and the way back in (docs/01-proxmox.md, section 4) never run it, so they
# are refused here as well, before anything is rendered.
refused="$(firewall_values)"
if [[ -n "${refused}" ]]; then
  printf '%s\n' "${refused}" >&2
  echo "These go into table inet renovate as written: correct .env. Nothing was changed." >&2
  exit 1
fi

work="$(mktemp -d)"
cleanup() { rm -rf "${work}"; }
trap cleanup EXIT

render_trees "${ROOT}" "${work}" nftables >/dev/null
candidate="${work}/nftables/renovate.nft"
nft -c -f "${candidate}"

loaded="$(nft list table inet renovate 2>/dev/null || true)"

# What is loaded is compared with what .env renders by loading the candidate
# into a scratch network namespace and listing both the same way, without
# counters. Comparing files alone reported a table with a rule deleted from it
# as correct, and a re-run then left it that way.
live_state="$(nft -s list table inet renovate 2>/dev/null || true)"
want_state="$(unshare --net sh -c "nft -f '${candidate}' && nft -s list table inet renovate")"
in_force=false
[[ -n "${live_state}" && "${live_state}" == "${want_state}" ]] && in_force=true

# The next boot loads the file only through an enabled nftables.service, and
# without the drop-in its stop flushes every other table too.
on_disk=false
cmp -s "${candidate}" /etc/nftables.conf && on_disk=true
dropin=/etc/systemd/system/nftables.service.d/renovate.conf
dropin_text='[Service]
ExecStop=
ExecStop=-/usr/sbin/nft delete table inet renovate'
unit="$(systemctl is-enabled nftables 2>/dev/null || true)"
at_boot=false
[[ "${unit}" == enabled && "$(cat "${dropin}" 2>/dev/null)" == "${dropin_text}" ]] && at_boot=true

if ${in_force} && ${on_disk} && ${at_boot}; then
  echo "table inet renovate is loaded as .env renders it, /etc/nftables.conf matches, and nftables.service loads it at boot: nothing to do."
  exit 0
fi
if [[ "${mode}" == "check" ]]; then
  if [[ -z "${loaded}" ]]; then
    echo "table inet renovate is not loaded."
  elif ! ${in_force}; then
    echo "The loaded table inet renovate differs from what .env renders:"
    diff -U1 <(printf '%s\n' "${live_state}") <(printf '%s\n' "${want_state}") | sed -n '3,80p' | sed 's/^/  /' || true
  elif ! ${on_disk}; then
    echo "/etc/nftables.conf differs from what .env renders, so the next boot would load something else:"
    diff -U1 /etc/nftables.conf "${candidate}" 2>&1 | sed -n '1,80p' | sed 's/^/  /' || true
  elif [[ "${unit}" != enabled ]]; then
    [[ -n "${unit}" && "${unit}" != not-found ]] || unit="not installed"
    echo "nftables.service is ${unit}, not enabled, so the next boot loads no table inet renovate."
  else
    echo "${dropin} is missing or altered: without it, stopping nftables.service flushes every other table too."
  fi
  exit 1
fi

# Debian's unit stops with `nft flush ruleset`, which would also empty every
# other table, netavark's on a rootful host, and cut its containers off until
# each restarted: on nothing more than `systemctl restart nftables`. Stopping
# it removes this table and only this table.
persist() {
  install -d "$(dirname "${dropin}")"
  printf '%s\n' "${dropin_text}" >"${dropin}"
  systemctl daemon-reload
  systemctl enable --quiet nftables
  echo "Persisted to /etc/nftables.conf. nftables.service loads it at boot."
}
# The table in force is already this one, so there is nothing to keep or
# revert: only the boot side is missing.
if ${in_force} && ${on_disk}; then
  persist
  exit 0
fi

prior="${work}/prior.nft"
{
  echo "table inet renovate"
  echo "delete table inet renovate"
  [[ -n "${loaded}" ]] && printf '%s\n' "${loaded}"
} > "${prior}"

revert() {
  trap '' INT TERM HUP PIPE
  set +e
  nft -f "${prior}"
  echo "Reverted to the previous table inet renovate." >&2
}

trap 'revert; cleanup; exit 1' ERR INT TERM HUP

nft -f "${candidate}"
# Captured, not piped: grep -q stops reading at its first match, nft takes
# SIGPIPE, and under pipefail a ruleset that is right would read as wrong.
input="$(nft list chain inet renovate input)"
grep -q 'ip saddr @ssh_from tcp dport 22 accept' <<<"${input}" || {
  echo "The applied ruleset lacks SSH's accept: refusing to keep it." >&2
  false
}

echo "Applied. From ANOTHER session, confirm that you can still log in over SSH:"
# sudo names the account that asked, and root logs in over SSH nowhere.
operator="${SUDO_USER:-root}"
[[ "${operator}" != root ]] || operator="<you>"
echo "  ssh ${operator}@${VM_RENOVATE_HOST}   (from the admin range or the Pi)"
answer=""
read -r -t 120 -p "Type 'keep' within 120s to persist: " answer || true
if [[ "${answer}" != "keep" ]]; then
  revert
  exit 1
fi
trap - ERR INT TERM HUP

if [[ -f /etc/nftables.conf ]] && ! grep -q '^table inet renovate$' /etc/nftables.conf; then
  cp -p /etc/nftables.conf /etc/nftables.conf.pre-renovate
  echo "Kept the previous /etc/nftables.conf as /etc/nftables.conf.pre-renovate."
fi
install -m 0644 "${candidate}" /etc/nftables.conf
persist
