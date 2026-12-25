# shellcheck shell=bash
# The body of each VM's scripts/firewall.sh, which sources this as its last
# line: renders table inet <project> from .env, checks it, applies it, and
# puts the previous table back unless 'keep' is typed from a session that
# still works. Any failure or signal before then also puts it back. Where
# lib.sh names STACK_NETNS_NFT, the table inside the stack's account's
# network namespace, table inet <project>_netns, comes first: installed where
# each unit applies it from as it starts, and applied at once while the
# namespace is there. It cannot shut anyone out, so no 'keep' holds it back.
#
# Top-level code, not functions: the trap on ERR that puts the previous table
# back is not inherited by a function, whose failure would end the script
# with the new table still in force.
#
# From the caller, after its lib.sh: ROOT, STACK_PROJECT and, on a rootless
# VM with networks, STACK_NETNS_NFT and <PROJECT>_NETWORKS. Then
#   HOLDS_CHAIN      the chain of the applied table that holds() is given
#   holds LISTING    fails, having said why, unless it holds what must be kept
#   REACH            (container site), what to ask through the Pi once the
#                    container runs. Unset where the Pi reaches nothing here
# $1 is --check or nothing. Exit 0 when both tables match or were kept, 1
# otherwise.

table="inet ${STACK_PROJECT:?}"
vm_host="VM_${STACK_PROJECT^^}_HOST"
netns="${STACK_NETNS_NFT:-}"
mode=apply
[[ "${1:-}" == "--check" ]] && mode=check

require_root
load_env "${ROOT}/.env"
command -v nft >/dev/null || { echo "Install nftables: apt install nftables" >&2; exit 1; }

# The values the ruleset is rendered from, held to lib.sh's firewall_values.
# validate.sh fails them too, but `make firewall`, `setup.sh --only firewall`
# and the way back in (docs/01-proxmox.md) never run it, so they are refused
# here as well, before anything is rendered.
refused="$(firewall_values)"
if [[ -n "${refused}" ]]; then
  printf '%s\n' "${refused}" >&2
  echo "These go into table ${table} as written: correct .env. Nothing was changed." >&2
  exit 1
fi

work="$(mktemp -d)"
cleanup() { rm -rf "${work}"; }
trap cleanup EXIT

render_trees "${ROOT}" "${work}" nftables >/dev/null
candidate="${work}/nftables/${STACK_PROJECT}.nft"
nft -c -f "${candidate}"

# The namespace's table: on disk where the units read it, and, while a
# container of the stack's has the namespace up, loaded in it as rendered.
ns_on_disk=true ns_in_force=true ns_up=false
if [[ -n "${netns}" ]]; then
  ns_candidate="${work}/nftables/${STACK_PROJECT}-netns.nft"
  nft -c -f "${ns_candidate}"
  cmp -s "${ns_candidate}" "${netns}" || ns_on_disk=false
  declare -n networks="${STACK_PROJECT^^}_NETWORKS"
  filters=()
  for entry in "${networks[@]}"; do filters+=(--filter "network=${entry%%|*}"); done
  [[ -n "$(pm ps -q "${filters[@]}" 2>/dev/null)" ]] && ns_up=true
  if ${ns_up}; then
    ns_live="$(pm unshare --rootless-netns nft -s list table "inet ${STACK_PROJECT}_netns" 2>/dev/null || true)"
    ns_want="$(unshare --net sh -c "nft -f '${ns_candidate}' && nft -s list table inet ${STACK_PROJECT}_netns")"
    [[ -n "${ns_live}" && "${ns_live}" == "${ns_want}" ]] || ns_in_force=false
  fi
  if [[ "${mode}" == apply ]] && ! { ${ns_on_disk} && ${ns_in_force}; }; then
    install -D -m 0644 -o root -g root "${ns_candidate}" "${netns}"
    if ${ns_up}; then
      pm unshare --rootless-netns nft -f "${netns}"
      echo "Applied table ${table}_netns inside the stack's network namespace."
    fi
    echo "Installed ${netns}, which each unit with a network applies as it starts."
    ns_on_disk=true ns_in_force=true
  fi
fi

loaded="$(nft list table "${table}" 2>/dev/null || true)"

# What is loaded is compared with what .env renders by loading the candidate
# into a scratch network namespace and listing both the same way, without
# counters. Comparing files alone reported a table with a rule deleted from it
# as correct, and a re-run then left it that way.
live_state="$(nft -s list table "${table}" 2>/dev/null || true)"
want_state="$(unshare --net sh -c "nft -f '${candidate}' && nft -s list table ${table}")"
in_force=false
[[ -n "${live_state}" && "${live_state}" == "${want_state}" ]] && in_force=true

# The next boot loads the file only through an enabled nftables.service, and
# without the drop-in its stop flushes every other table too.
on_disk=false
cmp -s "${candidate}" /etc/nftables.conf && on_disk=true
dropin="/etc/systemd/system/nftables.service.d/${STACK_PROJECT}.conf"
dropin_text="[Service]
ExecStop=
ExecStop=-/usr/sbin/nft delete table ${table}"
unit="$(systemctl is-enabled nftables 2>/dev/null || true)"
at_boot=false
[[ "${unit}" == enabled && "$(cat "${dropin}" 2>/dev/null)" == "${dropin_text}" ]] && at_boot=true

if ${in_force} && ${on_disk} && ${at_boot} && ${ns_on_disk} && ${ns_in_force}; then
  held="table ${table} is loaded as .env renders it, /etc/nftables.conf matches, and nftables.service loads it at boot"
  if [[ -n "${netns}" ]]; then
    echo "${held}."
    echo "${netns} matches, and $(${ns_up} && echo "the stack's namespace holds it" || echo "each container start applies it"): nothing to do."
  else
    echo "${held}: nothing to do."
  fi
  exit 0
fi
if [[ "${mode}" == "check" ]]; then
  if ! ${ns_on_disk}; then
    echo "${netns} differs from what .env renders, or is missing, so the next container start applies something else."
  elif ! ${ns_in_force}; then
    echo "The table ${table}_netns loaded in the stack's namespace differs from what .env renders:"
    diff -U1 <(printf '%s\n' "${ns_live}") <(printf '%s\n' "${ns_want}") | sed -n '3,80p' | sed 's/^/  /' || true
  elif [[ -z "${loaded}" ]]; then
    echo "table ${table} is not loaded."
  elif ! ${in_force}; then
    echo "The loaded table ${table} differs from what .env renders:"
    diff -U1 <(printf '%s\n' "${live_state}") <(printf '%s\n' "${want_state}") | sed -n '3,80p' | sed 's/^/  /' || true
  elif ! ${on_disk}; then
    echo "/etc/nftables.conf differs from what .env renders, so the next boot would load something else:"
    diff -U1 /etc/nftables.conf "${candidate}" 2>&1 | sed -n '1,80p' | sed 's/^/  /' || true
  elif [[ "${unit}" != enabled ]]; then
    [[ -n "${unit}" && "${unit}" != not-found ]] || unit="not installed"
    echo "nftables.service is ${unit}, not enabled, so the next boot loads no table ${table}."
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
  echo "table ${table}"
  echo "delete table ${table}"
  [[ -n "${loaded}" ]] && printf '%s\n' "${loaded}"
} > "${prior}"

revert() {
  trap '' INT TERM HUP PIPE
  set +e
  nft -f "${prior}"
  echo "Reverted to the previous table ${table}." >&2
}

trap 'revert; cleanup; exit 1' ERR INT TERM HUP

nft -f "${candidate}"
# Captured, not piped: grep -q stops reading at its first match, nft takes
# SIGPIPE, and under pipefail a ruleset that is right would read as wrong.
listing="$(nft list chain "${table}" "${HOLDS_CHAIN:?}")"
holds "${listing}" || false

echo "Applied. From ANOTHER session, confirm that you can still log in over SSH:"
# sudo names the account that asked, and root logs in over SSH nowhere.
operator="${SUDO_USER:-root}"
[[ "${operator}" != root ]] || operator="<you>"
echo "  ssh ${operator}@${!vm_host}   (from the admin range or the Pi)"
# On a first install the stack step comes after this one: with nothing
# published, the Pi's route answers 502 or 503 whatever this table does.
if [[ -n "${REACH[*]:-}" && "$(pm inspect -f '{{.State.Running}}' "${REACH[0]}" 2>/dev/null)" == true ]]; then
  echo "and that the Pi still reaches the stack:"
  echo "  curl -sI https://${REACH[1]}.${DOMAIN}   (from a LAN client, through the Pi)"
fi
answer=""
read -r -t 120 -p "Type 'keep' within 120s to persist: " answer || true
if [[ "${answer}" != "keep" ]]; then
  revert
  exit 1
fi
trap - ERR INT TERM HUP

if [[ -f /etc/nftables.conf ]] && ! grep -q "^table ${table}\$" /etc/nftables.conf; then
  cp -p /etc/nftables.conf "/etc/nftables.conf.pre-${STACK_PROJECT}"
  echo "Kept the previous /etc/nftables.conf as /etc/nftables.conf.pre-${STACK_PROJECT}."
fi
install -m 0644 "${candidate}" /etc/nftables.conf
persist
