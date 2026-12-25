# shellcheck shell=bash
# What a host runs, held against what its checkout and .env give. Sourced, never
# executed, by the scripts that install a Pi's firewall and keepalived, for
# their --check, and by stack.sh's check. setup.sh and smoke.sh run them.
#
#   same_file WANTED INSTALLED
#                    comments and blank lines aside, as neither changes what a
#                    host does
#   same_table RULES FAMILY NAME [SET...]
#                    the table as it is loaded against the one RULES loads,
#                    rule by rule. The elements of each SET are left out, as
#                    a script of ours fills it once the table is loaded. Root
#   own_nftables STOP
#                    nftables.service loads the host's rules at boot, and
#                    stops by STOP, where Debian's own stop empties the kernel
#                    of every table, Podman's among them
#
# Each says nothing and succeeds where the two agree. Otherwise it says how
# they differ, what the host has marked -, and fails.

same_file() {
  local wanted installed
  [[ -e "$2" ]] || { echo "$2 is missing."; return 1; }
  wanted="$(grep -vE '^[[:space:]]*(#|$)' "$1")"
  installed="$(grep -vE '^[[:space:]]*(#|$)' "$2")"
  [[ "${installed}" == "${wanted}" ]] && return 0
  echo "$2 is not as .env and this checkout give it:"
  differs "${installed}" "${wanted}"
  return 1
}

# Up to 78 lines of what differs, under a line that says what it is of.
differs() {
  diff -U1 <(printf '%s\n' "$1") <(printf '%s\n' "$2") | sed -n '3,80p' | sed 's/^/  /'
}

same_table() {
  local rules="$1" family="$2" name="$3" live wanted elements
  shift 3
  if ! live="$(nft -s list table "${family}" "${name}" 2>/dev/null)"; then
    echo "table ${family} ${name} is not loaded."
    return 1
  fi
  # The rules are loaded in a network namespace of their own, gone with the
  # command, and listed there as the live ones are here, without counters. A
  # comparison of the files alone passes a table with a rule put into it.
  if ! wanted="$(unshare --net sh -c 'nft -f "$1" && nft -s list table "$2" "$3"' \
                   sh "${rules}" "${family}" "${name}" 2>&1)"; then
    echo "table ${family} ${name} could not be compared with the rules it should hold:"
    sed 's/^/  /' <<<"${wanted}"
    return 1
  fi
  # shellcheck disable=SC2016  # awk's own fields
  elements='$1 == "set" || $1 == "map" { filled = index(sets, " " $2 " ") }
            filled && $1 == "elements" { skip = 1 }
            !skip { print }
            /}$/ { skip = 0 }'
  live="$(awk -v sets=" $* " "${elements}" <<<"${live}")"
  wanted="$(awk -v sets=" $* " "${elements}" <<<"${wanted}")"
  [[ "${live}" == "${wanted}" ]] && return 0
  echo "table ${family} ${name}, as loaded, is not as .env and this checkout give it:"
  differs "${live}" "${wanted}"
  return 1
}

own_nftables() {
  local state stop rc=0
  state="$(systemctl is-enabled nftables.service 2>/dev/null)" || true
  if [[ "${state}" != enabled ]]; then
    echo "nftables.service is ${state:-not installed}, not enabled, so the next boot loads no rules."
    rc=1
  fi
  stop="$(systemctl show -p ExecStop --value nftables.service 2>/dev/null)" || true
  if [[ "${stop}" != *"$1"* || "${stop}" == *"flush ruleset"* ]]; then
    echo "nftables.service does not stop by '$1' alone, so an upgrade of nftables can empty the kernel of every table."
    rc=1
  fi
  return "${rc}"
}
