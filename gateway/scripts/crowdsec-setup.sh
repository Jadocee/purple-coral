#!/usr/bin/env bash
# CrowdSec's own state, which its container's environment cannot declare,
# brought to what this checkout and .env say (docs/03-security.md, CrowdSec):
#
#   - registered with the Central API. The entrypoint registers at the first
#     start alone, so one without egress leaves the credentials empty and the
#     community blocklist off for good (docker_start.sh at v1.8.3)
#   - neither alert context nor bans by hand sent to the Central API and a
#     console, which an enrolment turns on unless told not to
#     (cliconsole/console.go at v1.8.3). Context carries each request's path
#     and query string, and the smoke test bans an address by hand every day
#   - the LAPI allowlist gateway, holding the engine whitelist's ranges and
#     CROWDSEC_ALLOWLIST's (allowlist_want, below). The whitelist
#     only filters what the agent reads. The allowlist also refuses a ban by
#     hand, drops the console's and the community blocklist's, and AppSec
#     inspects none of its sources
#   - enrolled in the household's CrowdSec console with CROWDSEC_ENROL_KEY,
#     where .env sets one (enrol_key, below), and reloaded once the console
#     accepts it
#
#   crowdsec-setup.sh                the four above: setup.sh's crowdsec
#                                    step, at every install and make reload
#   crowdsec-setup.sh --hub          the same, then the hub's index and every
#                                    item installed moved to the hub's newest,
#                                    and CrowdSec reloaded when anything moved:
#                                    daily, by gateway-crowdsec-hub.timer
#   crowdsec-setup.sh --enrol [NAME] the same, then this instance enrolled in
#                                    a CrowdSec console: by CROWDSEC_ENROL_KEY
#                                    where .env sets one, and by a link
#                                    otherwise (make crowdsec-enrol)
#   crowdsec-setup.sh --check        say what differs from the first three,
#                                    and whether CrowdSec started without the
#                                    internet (config/static/crowdsec/start.sh),
#                                    and change nothing: 0 when nothing does,
#                                    1 when something does, 2 when CrowdSec
#                                    could not be asked (make smoke)
#   crowdsec-setup.sh --want FILE    what the allowlist would hold, from the
#                                    whitelist rendered at FILE, or why a value
#                                    in .env will not do. Needs neither root
#                                    nor CrowdSec (make validate)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

MODE=converge
NAME=""
case "${1:-}" in
  "") ;;
  --hub) MODE=hub ;;
  --enrol) MODE=enrol; NAME="${2:-}" ;;
  --check) MODE=check ;;
  --want) MODE=want; WANT_FROM="${2:?--want needs the rendered whitelist}" ;;
  *) echo "Usage: $0 [--hub | --enrol [NAME] | --check | --want FILE]" >&2; exit 2 ;;
esac

[[ "${MODE}" == want ]] || require_root
load_env "${ROOT}/.env"
require_pyyaml "scripts/crowdsec-setup.sh" || exit 2

CS=gw-crowdsec
LIST=gateway
WHITELIST="${ROOT}/config/rendered/crowdsec/whitelists.yaml"
CREDS=/etc/crowdsec/online_api_credentials.yaml

# What the allowlist holds, one "value<TAB>where from" a line: the engine
# whitelist's ranges, read from its render, and those CROWDSEC_ALLOWLIST adds.
# Prints nothing and
# fails, saying why, on a value it will not take: one that is not an address
# or a range, one broader than a /8 or an IPv6 /32, which would spare most of
# a network from every ban, an IPv4 address written as IPv6, which no ban here
# names, and one in DMZ_SUBNET, which is left out of every list on purpose
# (docs/03-security.md, CrowdSec).
#   allowlist_want RENDERED_WHITELIST
allowlist_want() {
  python3 -I - "${1:?the rendered whitelist}" <<'WANT'
import ipaddress, os, re, sys

import yaml

path = sys.argv[1]
try:
    wl = (yaml.safe_load(open(path, encoding="utf-8")) or {}).get("whitelist") or {}
except OSError as e:
    sys.exit("cannot read %s (%s): make reload renders it" % (path, e.strerror))


def value(n):
    return str(n.network_address) if n.prefixlen == n.max_prefixlen else str(n)


try:
    dmz = ipaddress.ip_network(os.environ.get("DMZ_SUBNET") or "0.0.0.0/32", strict=False)
except ValueError:
    dmz = None
want, why = {}, []
for v in list(wl.get("cidr") or []) + list(wl.get("ip") or []):
    try:
        want.setdefault(value(ipaddress.ip_network(str(v), strict=False)), "the engine whitelist")
    except ValueError:
        why.append("the rendered whitelist names %r, which is not an address or a range" % (v,))
for tok in re.split(r"[\s,]+", os.environ.get("CROWDSEC_ALLOWLIST", "").strip()):
    if not tok:
        continue
    try:
        n = ipaddress.ip_network(tok, strict=True)
    except ValueError:
        try:
            why.append("CROWDSEC_ALLOWLIST names %s, whose host bits are set: the range is %s" % (tok, ipaddress.ip_network(tok, strict=False)))
        except ValueError:
            why.append("CROWDSEC_ALLOWLIST names %s, which is not an address or a range" % tok)
        continue
    floor = 8 if n.version == 4 else 32
    if n.prefixlen < floor:
        why.append("CROWDSEC_ALLOWLIST names %s, broader than a /%d: it would spare %s addresses from every ban" % (tok, floor, format(n.num_addresses, ",")))
    elif n.version == 6 and n.network_address.ipv4_mapped is not None:
        why.append("CROWDSEC_ALLOWLIST names %s, an IPv4 address written as IPv6, which no ban here names: write %s" % (tok, n.network_address.ipv4_mapped))
    elif dmz is not None and n.version == dmz.version and n.overlaps(dmz) and dmz.prefixlen < dmz.max_prefixlen:
        why.append("CROWDSEC_ALLOWLIST names %s, in DMZ_SUBNET %s, which is left out of every list on purpose: a DMZ host that probes Traefik earns its ban" % (tok, dmz))
    else:
        want.setdefault(value(n), "CROWDSEC_ALLOWLIST")
if why:
    print("\n".join(why), file=sys.stderr)
    sys.exit(1)
for v, src in want.items():
    print("%s\t%s" % (v, src))
WANT
}

if [[ "${MODE}" == want ]]; then
  allowlist_want "${WANT_FROM}"
  exit 0
fi

# cscli inside the container, bounded, and fed no terminal.
cs() { timeout 120 podman exec "${CS}" cscli "$@" </dev/null; }

# Whether a pattern is in text already read. A grep -q that stops reading early
# would fail its pipe's writer, and so the pipe, under pipefail.
holds() { grep -qE "$1" <<<"$2"; }

# Until the LAPI answers. A first start installs the hub and registers, which
# takes a minute or more on a Pi.
wait_lapi() {
  local limit="${1:-300}" deadline
  deadline=$(( $(date +%s) + limit ))
  until cs lapi status >/dev/null 2>&1; do
    if (( $(date +%s) >= deadline )); then
      echo "CrowdSec's LAPI did not answer within ${limit} seconds. Its log says why:" >&2
      echo "  sudo ../tools/stack.sh . logs crowdsec -n 30" >&2
      return 1
    fi
    sleep 5
  done
}

# A reload rereads the hub, the console's options and the Central API's
# credentials, the LAPI's as well as the agent's, without a restart's gap
# (reloadHandler, cmd/crowdsec/serve.go at v1.8.3. Run: the LAPI answered
# within a second, and AppSec within three). One that fails ends the process,
# whose unit starts it again, so the wait sees that through as well.
reload() {
  local since started logs
  since="$(date +%s)"
  started="$(podman inspect -f '{{.State.StartedAt}}' "${CS}")"
  podman kill --signal HUP "${CS}" >/dev/null
  for _ in $(seq 1 60); do
    sleep 2
    logs="$(timeout 20 podman logs --since "${since}" "${CS}" 2>&1 || true)"
    holds 'Reload is finished' "${logs}" && break
    [[ "$(podman inspect -f '{{.State.StartedAt}}' "${CS}" 2>/dev/null)" == "${started}" ]] || break
  done
  wait_lapi 300 || return 1
  if [[ "$(podman inspect -f '{{.State.StartedAt}}' "${CS}")" != "${started}" ]]; then
    echo "CrowdSec did not take the reload, and its unit started it again: its log before that says why." >&2
  fi
  echo "CrowdSec reloaded."
}

online_api_on() {
  ! holds '^DISABLE_ONLINE_API=true$' "$(podman inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "${CS}")"
}

capi_registered() {
  timeout 30 podman exec "${CS}" grep -qE '^login: *[^[:space:]]' "${CREDS}" </dev/null 2>/dev/null
}

# Which of the console options kept off are on, by name, or "unknown" when
# they cannot be read. -o raw reads console.yaml and asks the Central API
# nothing. context sends each alert's requests, their query strings and the
# tokens in them included. manual sends every ban by hand as this household's
# report, the smoke test's daily one as well (shouldShareAlert, apic.go).
console_on() {
  local raw opt on=()
  raw="$(cs console status -o raw 2>/dev/null)" || { echo unknown; return 0; }
  for opt in context manual; do
    if holds "^${opt},true$" "${raw}"; then on+=("${opt}")
    elif ! holds "^${opt},false$" "${raw}"; then echo unknown; return 0
    fi
  done
  echo "${on[*]}"
}

# Turns the options named off, a reload making it so.
console_off() {
  local out
  # shellcheck disable=SC2086  # option names, never a space in one
  out="$(cs console disable $1 2>&1)" || { printf '%s\n' "${out}" >&2; return 1; }
  echo "CrowdSec no longer sends the Central API and its console $(console_what "$1" or)."
}

# The options named, in words, joined by the word given.
#   console_what "context manual" and
console_what() {
  local opt words=()
  for opt in $1; do
    case "${opt}" in
      context) words+=("alert context, each alert's requests with their query strings") ;;
      manual) words+=("bans by hand as the household's own reports, the smoke test's daily one among them") ;;
    esac
  done
  if (( ${#words[@]} == 2 )); then echo "${words[0]}, $2 ${words[1]}"; else echo "${words[0]}"; fi
}

# What the allowlist lacks and what it holds that nothing names, as lines
# "add|where from|value ..." and "remove||value ...", "create||" when there is
# no list of that name, or "console" alone when it is the console's, which
# cscli cannot change. Not tabs: read collapses empty fields between them.
allowlist_plan() {
  local want listed held=""
  want="$(allowlist_want "${WHITELIST}")" || return 1
  listed="$(cs allowlists list -o json)" || { echo "CrowdSec's allowlists could not be listed." >&2; return 1; }
  if python3 -I -c 'import json, sys; sys.exit(0 if any(a.get("name") == sys.argv[1] for a in json.load(sys.stdin) or []) else 1)' \
       "${LIST}" <<<"${listed}"; then
    held="$(cs allowlists inspect "${LIST}" -o json)" || { echo "CrowdSec's allowlist ${LIST} could not be read." >&2; return 1; }
  fi
  WANT="${want}" LISTED="${listed}" HELD="${held}" python3 -I - "${LIST}" <<'PLAN'
import collections, json, os, sys

name = sys.argv[1]
mine = [a for a in json.loads(os.environ["LISTED"] or "[]") or [] if a.get("name") == name]
if mine and mine[0].get("console_managed"):
    print("console")
    sys.exit(0)
want = dict(line.split("\t", 1) for line in os.environ["WANT"].splitlines() if line)
held = {i.get("value") for i in (json.loads(os.environ["HELD"]) if os.environ["HELD"] else {}).get("items") or []}
add = collections.defaultdict(list)
for v, src in want.items():
    if v not in held:
        add[src].append(v)
for src, values in add.items():
    print("add|%s|%s" % (src, " ".join(values)))
extra = sorted(v for v in held if v not in want)
if extra:
    print("remove||%s" % " ".join(extra))
if not mine:
    print("create||")
PLAN
}

converge_allowlist() {
  local plan kind src values
  plan="$(allowlist_plan)" || return 1
  if [[ "${plan}" == console ]]; then
    echo "CrowdSec's allowlist ${LIST} is the console's, which cscli cannot change: rename one of the two." >&2
    return 1
  fi
  if holds '^create' "${plan}"; then
    cs allowlists create "${LIST}" -d "Never banned: the engine whitelist's ranges and CROWDSEC_ALLOWLIST's (scripts/crowdsec-setup.sh)" >/dev/null ||
      { echo "CrowdSec's allowlist ${LIST} could not be made." >&2; return 1; }
    echo "Made CrowdSec's allowlist ${LIST}."
  fi
  while IFS='|' read -r kind src values; do
    case "${kind}" in
      add)
        # shellcheck disable=SC2086  # addresses and ranges, never a space in one
        cs allowlists add "${LIST}" ${values} -d "from ${src}" >/dev/null || return 1
        echo "CrowdSec's allowlist ${LIST} now holds ${values// /, }, from ${src}." ;;
      remove)
        # shellcheck disable=SC2086
        cs allowlists remove "${LIST}" ${values} >/dev/null || return 1
        echo "CrowdSec's allowlist ${LIST} no longer holds ${values// /, }, which neither the whitelist nor CROWDSEC_ALLOWLIST names." ;;
    esac
  done <<<"${plan}"
}

# Every item installed, its version and whether it is tainted, a line each.
hub_items() {
  cs hub list -o json 2>/dev/null | python3 -I -c '
import json, sys
for kind, items in sorted((json.load(sys.stdin) or {}).items()):
    for i in items or []:
        print(kind, i.get("name"), i.get("local_version"), i.get("status"))'
}

# The hub's index, then every item installed, to the hub's newest, as the
# entrypoint does at a start when its index is a day old (docker_start.sh at
# v1.8.3), so the items move between restarts too (docs/decisions.md,
# CrowdSec's hub content floats). The two the estate taints, crowdsecurity/linux and
# whitelist-good-actors, are left as they are, which upgrade warns of and
# this does not repeat. Data files move on their own seven days' shelf life.
# Sets RELOAD when anything moved.
hub_upkeep() {
  local before after data out
  before="$(hub_items)" || return 1
  timeout 60 podman exec "${CS}" touch /tmp/crowdsec-setup.hub </dev/null || return 1
  out="$(cs hub update --with-content 2>&1)" ||
    { printf 'The hub index could not be fetched:\n%s\n' "${out}" >&2; return 1; }
  out="$(cs hub upgrade 2>&1)" || { printf 'The hub upgrade failed:\n%s\n' "${out}" >&2; return 1; }
  after="$(hub_items)" || return 1
  # The LAPI's own database lives among the data files and is written all the
  # time, so it is no sign of the hub's.
  data="$(timeout 60 podman exec "${CS}" find /var/lib/crowdsec/data -maxdepth 1 -type f \
            -newer /tmp/crowdsec-setup.hub ! -name 'crowdsec.db*' </dev/null | wc -l)"
  if [[ "${before}" == "${after}" && "${data}" -eq 0 ]]; then
    echo "CrowdSec's hub items are the hub's newest already."
    return 0
  fi
  BEFORE="${before}" AFTER="${after}" python3 -I -c '
import os
def items(s):
    return {(k, n): (v, st) for k, n, v, st in (l.split(" ", 3) for l in s.splitlines() if l)}
b, a = items(os.environ["BEFORE"]), items(os.environ["AFTER"])
for key in sorted(set(b) | set(a)):
    if key not in b:
        print("  new   %s %s %s" % (key[0], key[1], a[key][0]))
    elif key not in a:
        print("  gone  %s %s" % key)
    elif b[key][0] != a[key][0]:
        print("  moved %s %s %s to %s" % (key[0], key[1], b[key][0], a[key][0]))
    elif b[key] != a[key]:
        print("  now   %s %s %s, was %s" % (key[0], key[1], a[key][1], b[key][1]))'
  (( data == 0 )) || echo "  ${data} data file(s) refreshed"
  RELOAD=1
}

# What start.sh left in config.yaml.local at a start that CrowdSec's hosts
# failed: "hub", "capi", both or nothing, or "foreign" for a file it did not
# write, which it leaves alone, so such a start fails as the image's would.
offline_parts() {
  local held parts=()
  held="$(timeout 30 podman exec "${CS}" cat /etc/crowdsec/config.yaml.local </dev/null 2>/dev/null)" || return 0
  if [[ "${held%%$'\n'*}" != "# start.sh: "* ]]; then
    echo foreign
    return 0
  fi
  if holds '^cscli:' "${held}"; then parts+=(hub); fi
  if holds '^api:' "${held}"; then parts+=(capi); fi
  echo "${parts[*]}"
}

# Whether the Central API counts this instance as enrolled in a console. The
# login it takes saves a token where the LAPI looks for one
# (cmd/crowdsec-cli/core/consolestatus at v1.8.3).
enrolled() { holds 'enrolled in the console' "$(cs capi status 2>&1)"; }

# Whether the LAPI said at its last start or reload that it is not enrolled
# in a console (NewServer, pkg/apiserver/apiserver.go at v1.8.3). A line the
# journal no longer holds counts as no: the Pi's journal is capped, and a
# CrowdSec that has run for weeks would otherwise be reloaded every day.
lapi_unenrolled() {
  local since last
  since="$(podman inspect -f '{{.State.StartedAt.Format "2006-01-02T15:04:05Z07:00"}}' "${CS}" 2>/dev/null)" || return 1
  last="$(timeout 60 podman logs --since "${since}" "${CS}" 2>&1 |
            grep -E 'Machine is (not )?enrolled in the console' | tail -n 1 || true)"
  [[ "${last}" == *"Machine is not enrolled in the console"* ]]
}

# The LAPI takes up a console's acceptance, and starts the console's own
# channel, only at a start or a reload, so one follows the first run to see
# it, whenever the console accepted. Called once the console has.
console_sync() {
  lapi_unenrolled || return 0
  echo "The console has accepted this instance, so CrowdSec reloads to take that up."
  reload
}

# Enrols this instance with CROWDSEC_ENROL_KEY by the Central API's own two
# calls, a login with the credentials CrowdSec registered and the enrolment,
# as cscli console enroll makes them (cliconsole/console.go and
# pkg/apiclient/auth_service.go at v1.8.3). Not cscli itself: it takes the key
# on its command line, which every local account can read, and turns alert
# context and bans by hand on. Here the key goes from .env to the request's
# body through this process's environment, which only root can read. The
# console holds the instance until it is accepted on its Security Engines page,
# or at once where its Auto-enroll is on, so this waits up to WAIT seconds.
# Returns 2 when the Central API could not be reached.
#   enrol_key NAME WAIT
enrol_key() {
  local name="$1" wait="$2" creds hub ua out rc deadline
  [[ "${name}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] ||
    { echo "NAME=${name} will not do: letters, digits, dots, dashes and underscores, up to 64." >&2; return 1; }
  if enrolled; then
    echo "This instance is enrolled in a CrowdSec console already."
    return 0
  fi
  creds="$(timeout 30 podman exec "${CS}" cat "${CREDS}" </dev/null 2>/dev/null)" ||
    { echo "CrowdSec's Central API credentials could not be read." >&2; return 1; }
  hub="$(cs hub list -o json 2>/dev/null)" || { echo "CrowdSec's hub items could not be listed." >&2; return 1; }
  ua="$(cs version 2>/dev/null | sed -n 's/^User-Agent: //p')"
  out="$(CAPI_CREDS="${creds}" HUB_ITEMS="${hub}" ENROL_KEY="${CROWDSEC_ENROL_KEY}" AGENT="${ua}" \
           python3 -I - "${name}" <<'ENROL'
import json, os, sys, urllib.error, urllib.request

import yaml

creds = yaml.safe_load(os.environ["CAPI_CREDS"]) or {}
items = json.loads(os.environ["HUB_ITEMS"] or "{}") or {}
names = [i["name"] for kind in ("scenarios", "appsec-rules") for i in items.get(kind) or [] if i.get("name")]
base = str(creds.get("url") or "").rstrip("/") + "/v3/"


def post(path, body, token=None):
    head = {"Content-Type": "application/json", "User-Agent": os.environ.get("AGENT") or "crowdsec"}
    if token:
        head["Authorization"] = "Bearer " + token
    req = urllib.request.Request(base + path, data=json.dumps(body).encode(), headers=head, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def said(raw):
    try:
        return str((json.loads(raw) or {}).get("message") or "").strip() or "no reason given"
    except ValueError:
        return "no reason given"


try:
    code, raw = post("watchers/login", {"machine_id": creds.get("login"), "password": creds.get("password"),
                                        "scenarios": names})
    if code != 200:
        print("The Central API refused this instance's login, %d: %s" % (code, said(raw)))
        sys.exit(1)
    token = json.loads(raw)["token"]
    code, raw = post("watchers/enroll", {"attachment_key": os.environ["ENROL_KEY"], "name": sys.argv[1],
                                         "tags": ["raspberry-pi", "gateway", "traefik"], "autoenroll": False},
                     token)
except (OSError, ValueError, KeyError, TypeError) as e:
    print("The Central API could not be reached: %s" % e)
    sys.exit(2)
if 200 <= code < 300:
    print("sent")
    sys.exit(0)
print("The console refused CROWDSEC_ENROL_KEY, %d: %s. Make a new key in the console and put it in .env." % (code, said(raw)))
sys.exit(1)
ENROL
)"
  rc=$?
  if (( rc != 0 )); then
    printf '%s\n' "${out}" >&2
    return "${rc}"
  fi
  echo "Asked the CrowdSec console to enrol ${name}."
  deadline=$(( $(date +%s) + wait ))
  until enrolled; do
    if (( $(date +%s) >= deadline )); then
      echo "The console holds ${name} until it is accepted on its Security Engines page, or at once with its Auto-enroll on. Once it is, the next make reload or the daily upkeep reloads CrowdSec to take it up."
      return 0
    fi
    sleep 15
  done
  echo "The console accepted ${name}."
  console_sync
}

# Enrols this instance in a CrowdSec console by a link its owner opens while
# signed in there. No key, so none reaches an argv that every local account can
# read, and context sharing stays off (docs/decisions.md, CrowdSec enrols by a
# key from `.env`, never on a command line).
# Upstream asks for a restart once the console accepts, which the reload is.
enrol() {
  local name="${1:-$(hostname)}" out url deadline on
  [[ "${name}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] ||
    { echo "NAME=${name} will not do: letters, digits, dots, dashes and underscores, up to 64." >&2; return 1; }
  if holds 'enrolled in the console' "$(cs capi status 2>&1)"; then
    echo "This instance is enrolled in a CrowdSec console already."
    return 0
  fi
  out="$(cs console enroll --quick --disable context --disable manual --name "${name}" \
           --tags raspberry-pi --tags gateway --tags traefik 2>&1)" ||
    { printf '%s\n' "${out}" >&2; return 1; }
  url="$(grep -oE 'https://[^ "]+' <<<"${out}" | head -n1)"
  [[ -n "${url}" ]] || { printf 'The console gave no link:\n%s\n' "${out}" >&2; return 1; }
  cat <<OPEN

Open this link while signed in to the CrowdSec console, and accept the instance
${name} there. It lasts fifteen minutes:

  ${url}

Give the console's account a second factor first: on a paid plan the console
may add and delete this Pi's bans. Waiting for the console to accept it.
OPEN
  deadline=$(( $(date +%s) + 960 ))
  until holds 'enrolled in the console' "$(cs capi status 2>&1)"; do
    if (( $(date +%s) >= deadline )); then
      echo "The console did not accept ${name} within the link's fifteen minutes: make crowdsec-enrol gives a new link." >&2
      return 1
    fi
    sleep 20
  done
  echo "The console accepted ${name}."
  reload || return 1
  on="$(console_on)"
  if [[ -n "${on}" && "${on}" != unknown ]]; then
    console_off "${on}" || return 1
    reload || return 1
  fi
  out="$(cs capi status 2>&1)" || true
  grep -E 'enrolled|Subscription|blocklist' <<<"${out}" || true
}

check() {
  local problems=() plan kind src values err on offline status
  cs lapi status >/dev/null 2>&1 || { echo "CrowdSec's LAPI does not answer, so nothing of it could be checked"; return 2; }
  if online_api_on && ! capi_registered; then
    problems+=("it holds no Central API credentials, so it neither shares its signals nor pulls the community blocklist")
  fi
  on="$(console_on)"
  case "${on}" in
    "") ;;
    unknown) echo "CrowdSec's console options could not be read, so whether it sends alert context or bans by hand is unknown"; return 2 ;;
    *) problems+=("it sends the Central API and its console $(console_what "${on}" and)") ;;
  esac
  offline="$(offline_parts)"
  case " ${offline} " in
    *" foreign "*) problems+=("its config.yaml.local is not start.sh's, which leaves it alone, so a start without the internet fails as the image's would") ;;
    *" capi "*) problems+=("it runs without the Central API, whose login failed at its last start: start.sh returns it there within five minutes of one that succeeds") ;;
  esac
  case " ${offline} " in
    *" hub "*) problems+=("cscli holds the hub branch start.sh fixed when the hub's version host did not answer at the last start") ;;
  esac
  # Asked of the Central API, so not while CrowdSec runs without it, and not
  # when it does not answer: whether a console accepted it is then unknown.
  if [[ -n "${CROWDSEC_ENROL_KEY:-}" && " ${offline} " != *" capi "* ]] && online_api_on && capi_registered &&
     status="$(cs capi status 2>&1)"; then
    if ! holds 'enrolled in the console' "${status}"; then
      problems+=("CROWDSEC_ENROL_KEY is set, but no console has accepted it: make reload asks again, and the console's Security Engines page accepts it")
    elif lapi_unenrolled; then
      problems+=("a console accepted it, but CrowdSec has not reloaded since, so the console's decisions do not reach it yet: make reload takes that up")
    fi
  fi
  err="$(mktemp)"
  plan="$(allowlist_plan 2>"${err}")" ||
    { echo "CrowdSec's allowlist ${LIST} could not be compared: $(paste -sd ' ' "${err}")"; rm -f "${err}"; return 2; }
  rm -f "${err}"
  while IFS='|' read -r kind src values; do
    case "${kind}" in
      console) problems+=("its allowlist ${LIST} is the console's, which cscli cannot change") ;;
      create) problems+=("it has no allowlist ${LIST}") ;;
      add) problems+=("its allowlist ${LIST} lacks ${values// /, }, from ${src}") ;;
      remove) problems+=("its allowlist ${LIST} holds ${values// /, }, which neither the whitelist nor CROWDSEC_ALLOWLIST names") ;;
    esac
  done <<<"${plan}"
  (( ${#problems[@]} )) || return 0
  printf '%s\n' "${problems[@]}"
  return 1
}

if [[ "${MODE}" == check ]]; then
  set +e
  check
  exit $?
fi

wait_lapi 300
# A value .env gives that will not do is refused before anything changes.
allowlist_want "${WHITELIST}" >/dev/null
RELOAD=0
capi_failed=0

if online_api_on && ! capi_registered; then
  echo "CrowdSec holds no Central API credentials: its first start had no egress. Registering it now."
  if out="$(cs capi register -f "${CREDS}" 2>&1)"; then
    echo "Registered with the Central API."
    RELOAD=1
  else
    capi_failed=1
    printf 'The Central API refused or could not be reached, so the community blocklist stays off:\n%s\n' "${out}" >&2
  fi
fi

on="$(console_on)"
case "${on}" in
  "") ;;
  unknown) echo "CrowdSec's console options could not be read: cscli console status -o raw says why." >&2; exit 1 ;;
  *) console_off "${on}"; RELOAD=1 ;;
esac

# What changed before a step that fails is still reloaded into CrowdSec.
steps=0
converge_allowlist || steps=1
if (( steps == 0 )) && [[ "${MODE}" == hub ]]; then hub_upkeep || steps=1; fi
if (( RELOAD )); then reload; fi
(( steps == 0 )) || exit 1

if (( capi_failed )); then
  # A setup step goes on without the Central API, which the daily run below
  # tries again, and whose failure alerts.
  [[ "${MODE}" == converge ]] || exit 1
  echo "gateway-crowdsec-hub.timer tries the Central API again each day, and fails until it answers." >&2
fi

# While start.sh holds CrowdSec off the Central API, cscli reads no credentials
# and cannot say whether a console accepted this instance, so the console waits.
capi_off=0
case " $(offline_parts) " in
  *" capi "*)
    capi_off=1
    echo "CrowdSec started without the Central API, whose login failed then: start.sh returns it there within five minutes of one that succeeds."
    ;;
esac

if [[ "${MODE}" == enrol ]]; then
  if (( capi_off )); then
    echo "So this instance cannot be enrolled in a console until then. Run make crowdsec-enrol again after." >&2
    exit 1
  fi
  if [[ -n "${CROWDSEC_ENROL_KEY:-}" ]]; then
    enrol_key "${NAME:-$(hostname)}" 960 || exit 1
  else
    enrol "${NAME}" || exit 1
  fi
elif (( ! capi_off )) && online_api_on && capi_registered; then
  if enrolled; then
    console_sync
  elif [[ -n "${CROWDSEC_ENROL_KEY:-}" ]]; then
    # A refused key fails the step. The Central API out of reach is the daily
    # run's to try again.
    enrol_key "$(hostname)" 60 || {
      rc=$?
      (( rc == 2 )) || exit 1
      echo "gateway-crowdsec-hub.timer asks the console again each day." >&2
    }
  fi
fi

# Said whether anything changed or not, so a setup step that had nothing to do
# still reports where CrowdSec stands.
if [[ "${MODE}" == converge ]]; then
  if (( capi_off || capi_failed )); then
    api="is off the Central API for now"
  elif online_api_on && capi_registered; then
    api="is registered with the Central API"
  else
    api="runs without the Central API (DISABLE_ONLINE_API)"
  fi
  echo "CrowdSec ${api} and sends no alert context or bans by hand. It never bans" \
       "the $(allowlist_want "${WHITELIST}" | grep -c .) ranges and addresses in its ${LIST} allowlist."
fi
exit 0
