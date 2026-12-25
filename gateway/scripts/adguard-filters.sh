#!/usr/bin/env bash
# Applies config/static/adguard/ to AdGuard Home: the blocklists in
# filters.tsv, the topics ADGUARD_BLOCK names from topics.tsv, as blocked
# services, lists and rules (docs/decisions.md, The household's blocked topics
# follow .env), the robot vacuum's rules, from IOT_VACUUM_HOST and vacuum.txt
# (docs/09-iot.md §8.3), the television's, from TV_HOST and tv.txt (§6), the
# Meta Quest's, from QUEST_HOST and quest.txt (docs/decisions.md, The Quest is
# refused Meta's shared CDN), the work network's, from WORK_SUBNET and
# work.txt, with the persistent client that keeps that network out of
# AdGuard's log (docs/10-work-devices.md §7), and the media VM's, from
# VM_MEDIA_HOST and media.txt (docs/decisions.md, The media VM resolves the
# names its own scripts call).
#
#   adguard-filters.sh                 the blocklists, then what follows .env:
#                                      setup's filters step, make
#                                      adguard-filters
#   adguard-filters.sh --rules         what follows .env alone, the topics and
#                                      the rules: make reload's filters step
#   adguard-filters.sh --check         whether AdGuard holds the topics and
#                                      the rules and applies them, as OK and
#                                      FAIL lines, asking nothing at a
#                                      terminal: smoke.sh
#   adguard-filters.sh --report        what the vacuum asked AdGuard over the
#                                      last DAYS days, 7 unless set, name by
#                                      name against vacuum.txt: make
#                                      vacuum-report
#   adguard-filters.sh --print-rules   the appliances', the work network's
#                                      and the media VM's rules as AdGuard
#                                      is to hold them, asking AdGuard
#                                      nothing: validate.sh
#   adguard-filters.sh --print-topics  the topics, lists, rules and words
#                                      ADGUARD_BLOCK gives, asking AdGuard
#                                      nothing: validate.sh
#
# AdGuard owns its own configuration file and rewrites it, so seeding
# AdGuardHome.yaml would fight it for ownership. This uses the API instead,
# which means it runs AFTER the setup wizard rather than before it.
#
# The blocklists are idempotent and additive: a list already present is left
# alone, and a list disabled in the UI stays disabled. A list deleted in the UI
# is missing by URL and is added again, so disable rather than delete, or
# comment it out in filters.tsv. The file is the default set, not an enforced
# one. The one list this disables is a copy of AdGuard's own filter_1 at the
# list's source address, while filter_1 is enabled too (docs/decisions.md,
# The blocklist file is a default set, and the standby a replica).
#
# The rules converge instead: a block of Custom filtering rules for each of
# the vacuum, the television, the Quest, the work network, the media VM and
# the topics whose source is a names file, between a BEGIN and an END
# comment, written whole at each run and removed once its variable is empty,
# or ADGUARD_BLOCK names no such topic, the rules around them, the operator's
# own, left as they are. The standby sync carries the blocks, the blocked
# services and the work network's client to the standby with the rest. The
# topics' lists stay on the Pi, as filters.tsv's do.
#
# adguard-filters.py does all of it. This gives it .env, AdGuard's address and
# the account, through the environment, never argv, where every local user could
# read them from the process list.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() { echo "Usage: $0 [--rules | --check | --report | --print-rules | --print-topics]" >&2; exit 2; }
[[ $# -le 1 ]] || usage
case "${1:-}" in
  "") MODE=all ;;
  --rules|--check|--report|--print-rules|--print-topics) MODE="${1#--}" ;;
  *) usage ;;
esac

load_env "${ROOT}/.env"
# A .env from before ADGUARD_BLOCK takes .env.example's topics, so an existing
# house gets the default a new one does. Set empty, it blocks nothing.
env_default "${ROOT}" ADGUARD_BLOCK

# The AdGuard DNS filter at two addresses: as filter_1, which AdGuard's setup
# wizard enables (v1.0.3 internal/home/config.go L233-L238), and at its
# source address, which filters.tsv named until October 2026. HostlistsRegistry
# compiles filter_1 from that source alone (its
# filters/general/filter_1_DnsFilter/configuration.json), and both held the
# same 177,794 rules on 2026-10-03, but AdGuard tells lists apart by exact URL
# (internal/filtering/filter.go L181-L195), so it loaded both. validate.sh
# reads both addresses from here.
FILTER_1="https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt"
DNS_FILTER_SOURCE="https://adguardteam.github.io/AdGuardSDNSFilter/Filters/filter.txt"
export FILTER_1 DNS_FILTER_SOURCE

# --check speaks only in OK, FAIL and note lines, for smoke.sh to relay.
checked() {
  [[ "${MODE}" == check ]] || return 1
  printf '%s  %s\n' "$1" "$2"
  exit 0
}

# AdGuard's admin port is published nowhere, and through Traefik this would
# need Traefik, its certificate and the rewrite AdGuard serves for its name.
# So the API is asked at the address AdGuard fixes on gw_dns
# (stacks/dns.yaml), as smoke.sh and failover-setup.sh do. ADGUARD_URL
# overrides it for a run from another machine.
if [[ "${MODE}" != print-* && -z "${ADGUARD_URL:-}" ]]; then
  agh_ip="$(stack_fixed_address adguardhome gw_dns 2>/dev/null)"
  if [[ ! "${agh_ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    checked FAIL "the stacks give gw-adguardhome no address on gw_dns, so AdGuard's rules were not read"
    echo "The stacks give gw-adguardhome no address on gw_dns: make validate says why." >&2
    exit 1
  fi
  ADGUARD_URL="http://${agh_ip}:3000"
fi

if [[ "${MODE}" != print-* && ( -z "${ADGUARD_USER:-}" || -z "${ADGUARD_PASSWORD:-}" ) ]]; then
  checked note "ADGUARD_USER and ADGUARD_PASSWORD are not in .env, so AdGuard's rules are unchecked"
  cat <<'ASK'
AdGuard's admin credentials are not in .env (ADGUARD_USER, ADGUARD_PASSWORD).
They are the ones you set in the setup wizard. Enter them for this run, or add
them to .env so setup.sh's filters step can apply lists unattended.
ASK
  # With no terminal the reads meet end of input. Logging in with nothing would
  # spend one of the five failed logins AdGuard allows this host, which
  # smoke.sh and standby-sync.sh share, and blame the wizard's account.
  if ! read -r -p "AdGuard username: " ADGUARD_USER || [[ -z "${ADGUARD_USER}" ]] ||
     ! read -r -s -p "AdGuard password: " ADGUARD_PASSWORD || [[ -z "${ADGUARD_PASSWORD}" ]]; then
    echo
    echo "No AdGuard credentials given, so nothing was asked of AdGuard. Set ADGUARD_USER and" >&2
    echo "ADGUARD_PASSWORD in .env, or run 'make adguard-filters' at a terminal." >&2
    exit 1
  fi
  echo
fi

export ADGUARD_URL ADGUARD_USER ADGUARD_PASSWORD
exec python3 -I "${ROOT}/scripts/adguard-filters.py" "${MODE}"
