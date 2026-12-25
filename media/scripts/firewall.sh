#!/usr/bin/env bash
# Renders the VM firewall (table inet media) from .env, checks it, applies it,
# and puts the previous table back unless 'keep' is typed from a session that
# still works. Any failure or signal before then also puts it back.
#
#   --check   render and check only. Exit 0 when it matches what is loaded
#             and what the next boot loads
#
# Only table inet media is ever touched. netavark's table, inet netavark,
# sits beside it and is never flushed, snapshotted or restored from here: a
# restore of the whole ruleset would bring back netavark's rules as they were
# before the containers Podman has since started.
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
# and the way back in (docs/01-proxmox.md, section 5) never run it, so they
# are refused here as well, before anything is rendered.
refused="$(firewall_values)"
if [[ -n "${refused}" ]]; then
  printf '%s\n' "${refused}" >&2
  echo "These go into table inet media as written: correct .env. Nothing was changed." >&2
  exit 1
fi

work="$(mktemp -d)"
cleanup() { rm -rf "${work}"; }
trap cleanup EXIT

render_trees "${ROOT}" "${work}" nftables >/dev/null
candidate="${work}/nftables/media.nft"
nft -c -f "${candidate}"

loaded="$(nft list table inet media 2>/dev/null || true)"

# What is loaded is compared with what .env renders by loading the candidate
# into a scratch network namespace and listing both the same way, without
# counters. Comparing files alone reported a table with a rule deleted from it
# as correct, and a re-run then left it that way.
live_state="$(nft -s list table inet media 2>/dev/null || true)"
want_state="$(unshare --net sh -c "nft -f '${candidate}' && nft -s list table inet media")"
in_force=false
[[ -n "${live_state}" && "${live_state}" == "${want_state}" ]] && in_force=true

# The next boot loads the file only through an enabled nftables.service, and
# without the drop-in its stop flushes netavark's table too.
on_disk=false
cmp -s "${candidate}" /etc/nftables.conf && on_disk=true
dropin=/etc/systemd/system/nftables.service.d/media.conf
dropin_text='[Service]
ExecStop=
ExecStop=-/usr/sbin/nft delete table inet media'
unit="$(systemctl is-enabled nftables 2>/dev/null || true)"
at_boot=false
[[ "${unit}" == enabled && "$(cat "${dropin}" 2>/dev/null)" == "${dropin_text}" ]] && at_boot=true

if ${in_force} && ${on_disk} && ${at_boot}; then
  echo "table inet media is loaded as .env renders it, /etc/nftables.conf matches, and nftables.service loads it at boot: nothing to do."
  exit 0
fi
if [[ "${mode}" == "check" ]]; then
  if [[ -z "${loaded}" ]]; then
    echo "table inet media is not loaded."
  elif ! ${in_force}; then
    echo "The loaded table inet media differs from what .env renders:"
    diff -U1 <(printf '%s\n' "${live_state}") <(printf '%s\n' "${want_state}") | sed -n '3,80p' | sed 's/^/  /' || true
  elif ! ${on_disk}; then
    echo "/etc/nftables.conf differs from what .env renders, so the next boot would load something else:"
    diff -U1 /etc/nftables.conf "${candidate}" 2>&1 | sed -n '1,80p' | sed 's/^/  /' || true
  elif [[ "${unit}" != enabled ]]; then
    [[ -n "${unit}" && "${unit}" != not-found ]] || unit="not installed"
    echo "nftables.service is ${unit}, not enabled, so the next boot loads no table inet media."
  else
    echo "${dropin} is missing or altered: without it, stopping nftables.service flushes netavark's table too."
  fi
  exit 1
fi

# Debian's unit stops with `nft flush ruleset`, which would also empty
# netavark's table and cut every container off until `podman network reload
# --all` wrote it again: on nothing more than `systemctl restart nftables`.
# Stopping it removes this table and only this table.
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
  echo "table inet media"
  echo "delete table inet media"
  [[ -n "${loaded}" ]] && printf '%s\n' "${loaded}"
} > "${prior}"

revert() {
  trap '' INT TERM HUP PIPE
  set +e
  nft -f "${prior}"
  echo "Reverted to the previous table inet media." >&2
}

trap 'revert; cleanup; exit 1' ERR INT TERM HUP

nft -f "${candidate}"
# Captured, not piped: grep -q stops reading at its first match, nft takes
# SIGPIPE, and under pipefail a ruleset that is right would read as wrong.
forward="$(nft list chain inet media forward)"
grep -q 'ct status dnat ip saddr @pi accept' <<<"${forward}" || {
  echo "The applied ruleset lacks the Pi's accept: refusing to keep it." >&2
  false
}
# Below the Pi's accept, and unconditional: nothing but its counter, as nft
# lists it, between the match and the drop. Above the accept it would drop
# the Pi's connections too. Narrowed to one interface, it would let every
# other bridge's containers into the apps round the gateway's forward
# authentication.
below_pi="$(sed -n '/ct status dnat ip saddr @pi accept/,$p' <<<"${forward}")"
grep -qE '^[[:space:]]*ct status dnat counter packets [0-9]+ bytes [0-9]+ drop( comment .*)?$' <<<"${below_pi}" || {
  echo "The applied ruleset lacks the drop of a container's connection to a published port, below the Pi's accept: refusing to keep it." >&2
  false
}

echo "Applied. From ANOTHER session, confirm that you can still log in over SSH:"
# sudo names the account that asked, and root logs in over SSH nowhere.
operator="${SUDO_USER:-root}"
[[ "${operator}" != root ]] || operator="<you>"
echo "  ssh ${operator}@${VM_MEDIA_HOST}   (from the admin range or the Pi)"
# On a first install the stack step comes after this one: with nothing
# published, the Pi's route answers 502 or 503 whatever this table does.
if [[ "$(pm inspect -f '{{.State.Running}}' media-jellyfin 2>/dev/null)" == true ]]; then
  echo "and that the Pi still reaches the stack:"
  echo "  curl -sI https://media.${DOMAIN}   (from a LAN client, through the Pi)"
fi
answer=""
read -r -t 120 -p "Type 'keep' within 120s to persist: " answer || true
if [[ "${answer}" != "keep" ]]; then
  revert
  exit 1
fi
trap - ERR INT TERM HUP

if [[ -f /etc/nftables.conf ]] && ! grep -q '^table inet media$' /etc/nftables.conf; then
  cp -p /etc/nftables.conf /etc/nftables.conf.pre-media
  echo "Kept the previous /etc/nftables.conf as /etc/nftables.conf.pre-media."
fi
install -m 0644 "${candidate}" /etc/nftables.conf
persist
