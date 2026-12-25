#!/usr/bin/env bash
# Post-deployment smoke test for the standby. Run it on the Pi Zero 2 W, after
# the stack is up. standby-smoke.timer runs it daily with --strict.
#
# validate.sh proves the configuration is coherent. This proves the standby
# could take DNS over from the Pi 4 at any moment: that both containers stayed
# up inside their memory limit, that AdGuard answers the split-horizon rewrite
# and reaches Unbound, that its setup wizard is closed, that it carries the
# settings the gateway mirrors, the lean blocklists it owns and the certificate
# the gateway pins, that the host has the memory, the single LAN address, the
# clock and the power it needs, and that keepalived is running with every probe
# it was configured with.
#
# Read-only apart from the record of container restart counts and the marker
# that has alert.sh report a restart at once. Safe to re-run. Every check
# must be able to fail: anything that could not run is
# counted and named at the end rather than passing quietly, and with --strict
# a skipped check is a failure.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
skipped=()
STRICT=0
[[ "${1:-}" == "--strict" ]] && STRICT=1

# A check that did not run is not a check that passed.
skip() {
  printf 'SKIP  %s\n' "$1"
  skipped+=("$1")
  [[ "${STRICT}" -eq 1 ]] && fail=1
  return 0
}

# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
# shellcheck source=../tools/smoke-lib.sh
source "${STACK_TOOLS}/smoke-lib.sh"
# shellcheck source=scripts/dns-clients.sh
source "${ROOT}/scripts/dns-clients.sh"
load_env "${ROOT}/.env"

need() { command -v "$1" >/dev/null 2>&1; }

# curl writes the status itself, including "000" on a failed transfer, so there
# must be no `|| echo` fallback here: that once made a dead service read as up.
http() { curl -sS -o /dev/null -w '%{http_code}' --max-time "$1" "${@:2}" 2>/dev/null; }

# keepalived's own probes, from the copy it runs, so "healthy" here means what
# it means to keepalived. The checkout's copy is byte-identical.
HEALTH=/etc/keepalived/dns-health.sh
[[ -x "${HEALTH}" ]] || HEALTH="${ROOT}/config/static/keepalived/dns-health.sh"
PROBE="vrrp-probe.${DOMAIN}"
CONTAINERS=(sb-unbound sb-adguardhome)
RESTARTS=/var/lib/standby-alert/restart-counts
RESTARTED=/var/lib/standby-alert/smoke-restart
LISTS="${ROOT}/config/static/adguard/filters.tsv"

need podman || { echo "podman is not installed: run this on the standby, after 'make up'." >&2; exit 1; }

# ---------------------------------------------------------------------------
# Both containers are up, healthy and have not been restarting. On a 512 MB
# host the likeliest restart is the memory limit killing AdGuard during a filter
# rebuild, and a restarted container reads as running to anything that only
# asks whether it is there. Each container is a unit's, which systemd restarts
# and counts (NRestarts), from zero again whenever the unit is started by
# hand, so the count is compared with the one this test last recorded: a
# restart since then fails, an old one is noted. Root's Podman holds the
# containers, so they are asked as root, or through sudo -n.
# ---------------------------------------------------------------------------
podman_ok=1
if [[ ${EUID} -eq 0 ]]; then podq=(podman); elif sudo -n true 2>/dev/null; then podq=(sudo -n podman); else podq=(); fi
if [[ ${#podq[@]} -eq 0 ]]; then
  podman_ok=0
  skip "the containers and AdGuard's settings: root's Podman holds them. Re-run with sudo"
elif ! "${podq[@]}" info >/dev/null 2>&1; then
  podman_ok=0
  bad "Podman does not answer as root, so neither container nor AdGuard's settings can be checked"
fi
declare -A seen_count=()
if [[ -r "${RESTARTS}" ]]; then
  while read -r c_name c_id c_count; do
    [[ -n "${c_name:-}" && -n "${c_id:-}" ]] && seen_count["${c_name}|${c_id}"]="${c_count}"
  done <"${RESTARTS}"
fi
record=""
restarted=0
for name in "${CONTAINERS[@]}"; do
  [[ ${podman_ok} -eq 1 ]] || break
  unit="${name}.service"
  if [[ "$(systemctl show -p LoadState --value "${unit}" 2>/dev/null)" != loaded ]]; then
    bad "${unit} does not exist: start the stack with 'make up', which installs it"
    continue
  fi
  state="$(systemctl show -p ActiveState --value "${unit}" 2>/dev/null)"
  result="$(systemctl show -p Result --value "${unit}" 2>/dev/null)"
  count="$(systemctl show -p NRestarts --value "${unit}" 2>/dev/null)"
  [[ "${count}" =~ ^[0-9]+$ ]] || count=0
  health="$("${podq[@]}" inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "${name}" 2>/dev/null)"
  record+="${name} ${unit} ${count}"$'\n'
  if [[ "${state}" != active ]]; then
    bad "${unit} is ${state:-unknown} (${result:-no result})$([[ "${result}" == oom-kill ]] && printf ', killed by its memory limit')"
    continue
  fi
  case "${health}" in
    healthy)   pass "${name} is running and healthy" ;;
    unhealthy) bad "${name} is running but unhealthy: sudo podman inspect ${name} shows the failing check" ;;
    starting)
      # A startup check holds a container at starting until it first passes,
      # so one that never passes reads starting, never unhealthy.
      started="$("${podq[@]}" inspect -f '{{.State.StartedAt.Unix}}' "${name}" 2>/dev/null)"
      if [[ "${started}" =~ ^[0-9]+$ ]] && (( $(date +%s) - started > 900 )); then
        bad "${name} has read starting for $(( ($(date +%s) - started) / 60 )) min, so its health check has never passed: sudo podman inspect ${name}"
      else
        skip "${name}'s health: its startup check has not passed yet. Re-run in a minute"
      fi ;;
    *)         skip "${name}'s health: it has no healthcheck, so running is all that can be said" ;;
  esac
  before="${seen_count["${name}|${unit}"]:-}"
  # A count under the one recorded is a unit started by hand since: no count
  # of its own to compare with.
  [[ -n "${before}" && "${count}" -lt "${before}" ]] && before=""
  if [[ "${count}" -eq 0 ]]; then
    :
  elif [[ -z "${before}" ]]; then
    bad "${name} has restarted ${count} time(s), and there is no earlier count to compare with:"
    printf '      a crash loop or the memory limit. journalctl -u %s, then dmesg | grep -i oom\n' "${unit}"
    restarted=1
  elif [[ "${count}" -gt "${before}" ]]; then
    bad "${name} restarted $((count - before)) time(s) since the last smoke run (${count} in all):"
    printf '      a crash loop or the memory limit. journalctl -u %s, then dmesg | grep -i oom\n' "${unit}"
    restarted=1
  else
    note "${name} restarted ${count} time(s) since its unit was started, none since the last smoke run"
  fi
done
if [[ ${EUID} -eq 0 && ${podman_ok} -eq 1 && -d "$(dirname "${RESTARTS}")" ]]; then
  printf '%s' "${record}" >"${RESTARTS}" 2>/dev/null || true
  # With the new count recorded, tomorrow's run passes, so alert.sh's two-day
  # hold would swallow this restart. The marker has it reported on the first.
  if [[ ${restarted} -eq 1 ]]; then
    touch "${RESTARTED}" 2>/dev/null || true
  fi
fi

# ---------------------------------------------------------------------------
# DNS as a client sees it, through STANDBY_LAN_IP. The rewrite is the answer
# AdGuard gives on its own. alive.gw-health is Unbound's TTL-0 record, which no
# cache keeps while cache_ttl_min is 0 (asserted below), so only a live Unbound
# behind AdGuard produces it. The public name is WAN reachability, the one
# thing keepalived's probes deliberately ignore: a WAN outage fails both nodes
# alike and must never move DNS_VIP, so it is reported here and nowhere else.
# Unbound serves expired answers for up to an hour, so a WAN that has only just
# gone can still pass it.
# ---------------------------------------------------------------------------
if need dig; then
  ask "${PROBE}" "${STANDBY_LAN_IP}"; rw_rc=$?; rw="${dns_addr}"
  if [[ "${rw}" == "${PI_LAN_IP}" ]]; then
    pass "split horizon: ${PROBE} resolves to ${PI_LAN_IP} through ${STANDBY_LAN_IP}"
  elif [[ ${rw_rc} -eq 9 ]]; then
    bad "nothing answers on ${STANDBY_LAN_IP}:53. sb-adguardhome is down or not published there"
  elif [[ ${rw_rc} -ne 0 ]]; then
    bad "${STANDBY_LAN_IP}:53 answers ${PROBE} with ${dns_status}, which says nothing of the name:"
    printf '      sudo podman logs sb-adguardhome says why\n'
  elif [[ -z "${rw}" ]]; then
    bad "${PROBE} does not resolve through ${STANDBY_LAN_IP}: the *.${DOMAIN} rewrite is missing,"
    printf '      which scripts/adguard-setup.sh adds and the gateway'"'"'s sync keeps\n'
  else
    bad "${PROBE} resolves to ${rw} through ${STANDBY_LAN_IP}, not ${PI_LAN_IP}: internal names would"
    printf '      go to the public record while this standby serves\n'
  fi

  ask alive.gw-health "${STANDBY_LAN_IP}"; alive="${dns_addr}"
  if [[ "${alive}" == 127.0.0.53 ]]; then
    pass "Unbound answers behind AdGuard on ${STANDBY_LAN_IP} (alive.gw-health, TTL 0, never cached)"
  else
    bad "alive.gw-health came back as '${alive:-nothing}' (${dns_status}) through ${STANDBY_LAN_IP}, not 127.0.0.53:"
    printf '      sb-unbound is down, or AdGuard'"'"'s upstream is not 172.28.1.53:53\n'
  fi

  ask example.com "${STANDBY_LAN_IP}"
  if [[ -n "${dns_addr}" ]]; then
    pass "a public name resolves through ${STANDBY_LAN_IP}, so Unbound can recurse"
  else
    bad "example.com does not resolve through ${STANDBY_LAN_IP} (${dns_status}): the WAN is down, Unbound cannot"
    printf '      recurse, or the clock is too stale for DNSSEC. This never moves DNS_VIP, by design:\n'
    printf '      the same fault would fail the Pi 4 too, but LAN clients get no public answers from here\n'
  fi
else
  skip "DNS through ${STANDBY_LAN_IP}: dig is not installed (apt install bind9-dnsutils)"
fi

# ---------------------------------------------------------------------------
# AdGuard's setup wizard and settings, read at the container's sb_dns address
# with the credentials on curl's stdin, never its command line. The wizard
# answers anyone who reaches :3000 until it is completed, and whoever completes
# it owns the resolver, so it is asked without credentials. The first refusal of
# a login stops the run: AdGuard locks an address out after five failed logins,
# and adguard-setup.sh logs in from this host too.
# ---------------------------------------------------------------------------
agh_ip=""
if [[ ${podman_ok} -ne 1 ]]; then
  :
elif ! need curl; then
  skip "AdGuard's wizard and settings: curl is not installed"
else
  agh_ip="$("${podq[@]}" inspect -f '{{(index .NetworkSettings.Networks "sb_dns").IPAddress}}' sb-adguardhome 2>/dev/null)"
  if [[ ! "${agh_ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    bad "could not find sb-adguardhome's address on sb_dns: its wizard and settings were not checked"
    agh_ip=""
  else
    wizard="$(http 8 "http://${agh_ip}:3000/control/install/get_addresses")"
    case "${wizard}" in
      200) bad "AdGuard's setup wizard is OPEN: anyone who reaches :3000 can create the administrator"
           printf '      and choose the upstream. Run scripts/adguard-setup.sh now\n'
           agh_ip="" ;;
      000) bad "nothing answered on ${agh_ip}:3000. sb-adguardhome's web server is down"
           agh_ip="" ;;
      *)   pass "AdGuard's setup wizard is closed (get_addresses answers ${wizard}, not 200)" ;;
    esac
  fi
fi

if [[ -z "${agh_ip}" ]]; then
  :
elif [[ -z "${ADGUARD_USER:-}" || -z "${ADGUARD_PASSWORD:-}" ]]; then
  skip "AdGuard's settings: ADGUARD_USER and ADGUARD_PASSWORD are not in .env"
elif ! need python3; then
  skip "AdGuard's settings: python3 is not installed"
else
  agh_dir="$(mktemp -d)"
  trap 'rm -rf "${agh_dir}"' EXIT
  # curl's config syntax: backslash and double quote are escaped inside quotes.
  agh_user="${ADGUARD_USER//\\/\\\\}"; agh_user="${agh_user//\"/\\\"}"
  agh_pass="${ADGUARD_PASSWORD//\\/\\\\}"; agh_pass="${agh_pass//\"/\\\"}"
  agh_failed=""
  for ep in dns_info filtering/status rewrite/settings rewrite/list querylog/config stats/config tls/status; do
    agh_code="$(printf 'user = "%s:%s"\n' "${agh_user}" "${agh_pass}" |
                curl -sS -K - -o "${agh_dir}/${ep//\//_}.json" -w '%{http_code}' --max-time 10 \
                  "http://${agh_ip}:3000/control/${ep}" 2>/dev/null)"
    if [[ "${agh_code}" != 200 ]]; then
      agh_failed="/control/${ep} returned ${agh_code}"
      break
    fi
  done
  if [[ -n "${agh_failed}" ]]; then
    bad "could not read AdGuard's settings: ${agh_failed}. 401 means ADGUARD_USER/ADGUARD_PASSWORD"
    printf '      no longer match its account, 000 that nothing answered on %s:3000, 307 that\n' "${agh_ip}"
    printf '      force_https is on (make adguard turns it off)\n'
  else
    dns_clients 2>/dev/null || true
    verdict="$(python3 - "${agh_dir}" "${DOMAIN}" "${PI_LAN_IP}" "${LISTS}" "${STANDBY_LAN_IP}" \
                 "${ROOT}/tls/adguard.crt" "${DNS_CLIENTS:-}" 2>&1 <<'AGHPY'
import base64, datetime, ipaddress, json, os, re, socket, ssl, sys

where, domain, pi, lists = sys.argv[1], sys.argv[2].lower().rstrip("."), sys.argv[3], sys.argv[4]
standby, cert, clients = sys.argv[5], sys.argv[6], sys.argv[7]
# docs/decisions.md, the lean blocklists: where a rebuild stays inside the
# memory AdGuard has on a Zero, with room for the lists' own daily swings.
BUDGET = 380000
QUERYLOG_MS = 6 * 3600 * 1000
HTTPS_PORT = 3443
RENEW_DAYS = 30

def load(name):
    with open(os.path.join(where, name + ".json")) as fh:
        return json.load(fh)

try:
    dns, filtering, rw_settings, rw_list, querylog, stats, tls = (
        load(n) for n in ("dns_info", "filtering_status", "rewrite_settings", "rewrite_list",
                          "querylog_config", "stats_config", "tls_status"))
except (OSError, ValueError) as exc:
    sys.exit("could not parse AdGuard's answers: %s" % exc)

def check(ok, good, bad):
    print(("OK   " + good) if ok else ("FAIL " + bad))

# The values the gateway owns and mirrors. The first sync would correct them,
# but until it runs, and whenever it stops, these are what this standby serves.
check(dns.get("upstream_dns") == ["172.28.1.53:53"],
      "the upstream is Unbound by address, 172.28.1.53:53",
      "upstream_dns is %s, not [\"172.28.1.53:53\"]: AdGuard resolves an upstream name through its "
      "public bootstrap servers, never a network's name service" % json.dumps(dns.get("upstream_dns")))
check(dns.get("cache_ttl_min") == 0,
      "cache_ttl_min is 0, so the TTL-0 probes are never answered from cache",
      "cache_ttl_min is %r, not 0: a dead Unbound would still pass keepalived's probe"
      % dns.get("cache_ttl_min"))
check(dns.get("cache_optimistic") is False,
      "cache_optimistic is off",
      "cache_optimistic is %s: AdGuard serves expired answers, so a dead Unbound looks alive"
      % json.dumps(dns.get("cache_optimistic")))
check(dns.get("ratelimit") == 1000,
      "ratelimit is 1000 queries a second for each device",
      "ratelimit is %r, not 1000: once this standby serves the LAN, it drops a busy device's queries "
      "over it with no answer. It is the gateway's, mirrored: make adguard there, then make standby-sync"
      % dns.get("ratelimit"))
check(dns.get("ratelimit_subnet_len_ipv4") == 32,
      "ratelimit_subnet_len_ipv4 is 32, so each device has its own rate limit",
      "ratelimit_subnet_len_ipv4 is %r, not 32: every device in that prefix shares one budget, and "
      "DNS goes intermittent for all of them once this standby serves the LAN"
      % dns.get("ratelimit_subnet_len_ipv4"))
check(filtering.get("enabled") is True,
      "filtering is enabled",
      "filtering is disabled: nothing is blocked, and the *.%s rewrite is switched off with it" % domain)
check(rw_settings.get("enabled") is True,
      "DNS rewrites are enabled",
      "DNS rewrites are disabled: *.%s resolves to the public record" % domain)
wildcard = [r for r in (rw_list or []) if str(r.get("domain", "")).lower().rstrip(".") == "*." + domain
            and r.get("answer") == pi and r.get("enabled") is not False]
check(bool(wildcard),
      "the rewrite *.%s -> %s is present" % (domain, pi),
      "no enabled rewrite *.%s -> %s: internal names resolve publicly from here until "
      "adguard-setup.sh or the gateway's next sync puts it back" % (domain, pi))

# The lists this standby owns. Everything is held in memory twice while a list
# rebuilds, inside sb-adguardhome's 300 MB limit, so the budget counts every
# enabled list, allowlists included.
blocks = [f for f in filtering.get("filters") or [] if f.get("enabled")]
allows = [f for f in filtering.get("whitelist_filters") or [] if f.get("enabled")]
b_rules = sum(int(f.get("rules_count") or 0) for f in blocks)
a_rules = sum(int(f.get("rules_count") or 0) for f in allows)
total = b_rules + a_rules
check(total <= BUDGET,
      "%d rules loaded (blocklists %d, allowlists %d), within the %d budget" % (total, b_rules, a_rules, BUDGET),
      "%d rules loaded (blocklists %d, allowlists %d), over the %d budget: a filter rebuild can "
      "exceed sb-adguardhome's memory limit and kill it while it serves the LAN" % (total, b_rules, a_rules, BUDGET))
check(b_rules > 0,
      "%d enabled blocklist(s) hold rules" % len(blocks),
      "no enabled blocklist holds any rules: the lists never downloaded, or none is enabled, so "
      "nothing is blocked while this standby serves")
default = [f for f in blocks if str(f.get("url", "")).rstrip("/").endswith("/filter_1.txt")]
check(not default,
      "AdGuard's default filter_1 is not enabled",
      "AdGuard's default filter_1 is enabled (%d rules): it is outside the memory budget, "
      "and adguard-setup.sh disables it" % sum(int(f.get("rules_count") or 0) for f in default))
# The gateway's sync never pushes blocklists, and its guard compares only their
# addresses and flags. A list added with this AdGuard's password, which the
# gateway's .env holds too, can answer any name with any address, hosts-style,
# for the whole LAN during a takeover.
try:
    with open(lists, encoding="utf-8") as fh:
        named = {line.partition("\t")[2].strip() for line in fh
                 if line.strip() and not line.lstrip().startswith("#")}
except OSError as exc:
    print("SKIP the enabled blocklists were not compared with filters.tsv: %s" % exc)
else:
    stray = sorted(str(f.get("url", "")) for f in blocks
                   if f not in default and str(f.get("url", "")) not in named)
    check(not stray,
          "every enabled blocklist but filter_1 is one config/static/adguard/filters.tsv names",
          "enabled blocklist(s) that config/static/adguard/filters.tsv does not name: %s. Added on this "
          "AdGuard, not by adguard-setup.sh: remove it in the UI (ssh -L), or name it in filters.tsv"
          % ", ".join(stray))
    absent = sorted(named - {str(f.get("url", "")) for f in filtering.get("filters") or []})
    check(not absent,
          "AdGuard holds every blocklist config/static/adguard/filters.tsv names",
          "AdGuard does not hold %s, which config/static/adguard/filters.tsv names: make adguard adds it"
          % ", ".join(absent))

# The gateway's rules name one device, or the work network, by its address, and
# the sync brings them. One the firewall here does not answer is in a network
# the gateway's .env names and this one does not, which nothing else shows
# before a takeover leaves it with no DNS.
answered = [ipaddress.ip_network(n) for n in clients.split(", ") if n]
theirs, named = False, set()
for rule in filtering.get("user_rules") or []:
    if re.match(r"! (BEGIN|END) selfhost-gateway ", rule):
        theirs = rule.startswith("! BEGIN")
    found = re.search(r"\$client=([0-9.]+(?:/[0-9]+)?)(?:,|$)", rule)
    if theirs and found:
        named.add(ipaddress.ip_network(found[1], strict=False))
strangers = sorted(str(n).removesuffix("/32") for n in named if not any(n.subnet_of(a) for a in answered))
if named:
    check(not strangers,
          "the firewall here answers every address the gateway's rules name",
          "the gateway's rules name %s, which the firewall here does not answer: give IOT_SUBNET and WORK_SUBNET "
          "the values the gateway's .env has, then make firewall" % ", ".join(strangers))
else:
    print("NOTE the sync has brought no rule that names an address, so IOT_SUBNET and WORK_SUBNET are compared with "
          "nothing")

# The settings this standby owns: a short query log on an SD card, and neither
# log nor statistics filled with keepalived's probe every five seconds.
check(querylog.get("interval") == QUERYLOG_MS,
      "the query log keeps 6 hours",
      "the query log keeps %r ms, not %d (6 h): on an SD card that is wear for nothing"
      % (querylog.get("interval"), QUERYLOG_MS))
probes = {"vrrp-probe." + domain, "alive.gw-health"}
for label, does, doesnt, cfg in (("the query log", "ignores", "does not ignore", querylog),
                                 ("the statistics", "ignore", "do not ignore", stats)):
    ignored = {str(x).lower().rstrip(".") for x in cfg.get("ignored") or []}
    missing = sorted(probes - ignored)
    check(not missing and cfg.get("ignored_enabled") is not False,
          "%s %s both probe names" % (label, does),
          "%s %s %s: keepalived's probe lands there every five seconds"
          % (label, doesnt, " or ".join(missing) or "the probe names (ignored_enabled is false)"))

# The certificate the gateway's sync pins, which adguard-setup.sh makes. The
# sync stops at its expiry until the gateway holds a new one, so its last 30
# days fail here, daily, while there is time to renew it and copy it across.
check(tls.get("enabled") is True and tls.get("port_https") == HTTPS_PORT
      and not tls.get("port_dns_over_tls") and not tls.get("port_dns_over_quic")
      and not tls.get("port_dnscrypt") and tls.get("force_https") is False
      and tls.get("serve_plain_dns") is True,
      "AdGuard's API answers HTTPS on %d, with plain DNS on and no DoT, DoQ, DNSCrypt or forced "
      "redirect" % HTTPS_PORT,
      "AdGuard's TLS settings are not adguard-setup.sh's (enabled %s, port_https %s, DoT %s, DoQ %s, "
      "DNSCrypt %s, force_https %s, serve_plain_dns %s): make adguard puts them back"
      % tuple(json.dumps(tls.get(k)) for k in ("enabled", "port_https", "port_dns_over_tls",
                                               "port_dns_over_quic", "port_dnscrypt", "force_https",
                                               "serve_plain_dns")))
served = base64.b64decode(tls.get("certificate_chain") or "").decode(errors="replace")
try:
    with open(cert) as fh:
        kept = fh.read()
except OSError:
    kept = ""
check(kept and kept == served,
      "tls/adguard.crt is the certificate AdGuard serves",
      "tls/adguard.crt %s: make adguard writes it from what AdGuard serves, and the gateway must "
      "hold that one" % ("is missing" if not kept else "differs from the certificate AdGuard serves"))
try:
    left = (datetime.datetime.fromisoformat(str(tls.get("not_after")).replace("Z", "+00:00"))
            - datetime.datetime.now(datetime.timezone.utc)).days
except ValueError:
    left = None
check(left is not None and left >= RENEW_DAYS,
      "the certificate is valid for %s more days" % left,
      "the certificate %s: renew it with make adguard, then copy tls/adguard.crt to the gateway's "
      "STANDBY_ADGUARD_CERT. The gateway's sync stops at expiry"
      % ("has no readable expiry" if left is None else
         "expired %d days ago" % -left if left < 0 else "expires in %d days" % left))
if "BEGIN CERTIFICATE" in kept:
    # Trusting this file alone, as the gateway's sync does. An empty cadata
    # would have loaded the system's roots instead.
    refused = None
    try:
        with socket.create_connection((standby, HTTPS_PORT), timeout=8) as sock:
            with ssl.create_default_context(cadata=kept).wrap_socket(sock, server_hostname=standby):
                pass
    except (OSError, ssl.SSLError, ValueError) as exc:
        refused = exc
    check(refused is None,
          "a TLS handshake with %s:%d verifies against tls/adguard.crt alone" % (standby, HTTPS_PORT),
          "a TLS handshake with %s:%d, trusting tls/adguard.crt alone, failed: %s, and the gateway's sync "
          "fails the same way" % (standby, HTTPS_PORT, refused))
print("DONE")
AGHPY
)"
    if [[ "${verdict}" != *DONE ]]; then
      bad "AdGuard's settings could not be judged:"
      printf '%s\n' "${verdict}" | sed 's/^/      /'
    else
      while IFS= read -r line; do
        case "${line}" in
          OK*)   pass "AdGuard: ${line#OK   }" ;;
          FAIL*) bad "AdGuard: ${line#FAIL }" ;;
          SKIP*) skip "AdGuard: ${line#SKIP }" ;;
          NOTE*) note "AdGuard: ${line#NOTE }" ;;
        esac
      done <<<"${verdict}"
    fi
  fi
  rm -rf "${agh_dir}"
fi

# ---------------------------------------------------------------------------
# The host. A 512 MB board with no RTC and a USB network adapter: memory, the
# clock and the power supply are where it fails, and each of them fails quietly.
# ---------------------------------------------------------------------------
# Without the memory controller Podman discards mem_limit with a warning, so
# a filter rebuild can take the whole host, keepalived included.
if [[ -r /sys/fs/cgroup/cgroup.controllers ]]; then
  if grep -qw memory /sys/fs/cgroup/cgroup.controllers; then
    pass "the memory cgroup controller is active, so sb-adguardhome's 300 MB limit is enforced"
  elif grep -qs 'cgroup_enable=memory' /boot/firmware/cmdline.txt /boot/cmdline.txt; then
    bad "the memory cgroup is enabled in cmdline.txt but not active: reboot pending, until then"
    printf '      sb-adguardhome'"'"'s memory limit is not enforced\n'
  else
    bad "the memory cgroup controller is not active and cmdline.txt does not enable it: run"
    printf '      scripts/host-prep.sh and reboot. Until then no memory limit is enforced\n'
  fi
else
  skip "the memory cgroup: /sys/fs/cgroup/cgroup.controllers is unreadable (not cgroup v2?)"
fi

avail_kb="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null)"
if [[ ! "${avail_kb}" =~ ^[0-9]+$ ]]; then
  skip "available memory: /proc/meminfo has no MemAvailable"
elif (( avail_kb >= 50 * 1024 )); then
  pass "$(( avail_kb / 1024 )) MiB available"
else
  bad "only $(( avail_kb / 1024 )) MiB available (under 50): a filter rebuild now would reach the OOM killer"
fi

if ! need ip; then
  skip "LAN addressing: the ip command is not available"
else
  # ip_nonlocal_bind lets a publish on a mistyped STANDBY_LAN_IP succeed and
  # listen on nothing, so a wrong address no longer fails loudly anywhere else.
  lan_addrs="$(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null | awk '{print $4}' | cut -d/ -f1)"
  if grep -Fqx "${STANDBY_LAN_IP}" <<<"${lan_addrs}"; then
    pass "${STANDBY_LAN_IP} is assigned to ${LAN_IF}"
  else
    bad "${STANDBY_LAN_IP} is not assigned to ${LAN_IF} (it holds: ${lan_addrs//$'\n'/ }). Under"
    printf '      ip_nonlocal_bind every publish on it succeeds and listens on nothing\n'
  fi

  # A second interface in the LAN (Wi-Fi left configured by the imager is the
  # usual one) answers ARP for this host's addresses, DNS_VIP included, and the
  # firewall's grants, all scoped to LAN_IF, do not apply to it.
  if ! need python3; then
    skip "which interfaces sit in LAN_SUBNET: python3 is not installed"
  else
    in_lan="$(ip -4 -o addr show 2>/dev/null | awk '{print $2, $4}' |
              LAN_SUBNET="${LAN_SUBNET}" python3 -c '
import ipaddress, os, sys
lan = ipaddress.ip_network(os.environ["LAN_SUBNET"], strict=False)
seen = set()
for line in sys.stdin:
    name, cidr = line.split()
    if ipaddress.ip_interface(cidr).ip in lan:
        seen.add(name)
print(" ".join(sorted(seen)))
' 2>&1)"
    if [[ "${in_lan}" == "${LAN_IF}" ]]; then
      pass "${LAN_IF} is the only interface with an address in ${LAN_SUBNET}"
    elif [[ -z "${in_lan}" ]]; then
      bad "no interface has an address in ${LAN_SUBNET}: this host is not on the LAN it serves"
    else
      bad "the interfaces with an address in ${LAN_SUBNET} are '${in_lan}', not ${LAN_IF} alone:"
      printf '      a second one answers ARP for DNS_VIP outside every firewall grant\n'
    fi
  fi

  if ! ip -o link show wlan0 >/dev/null 2>&1; then
    pass "wlan0 is absent (the radio is disabled)"
  elif grep -qE '<([^>]*,)?UP(,[^>]*)?>' < <(ip -o link show wlan0 2>/dev/null); then
    bad "wlan0 is up: host-prep.sh disables the radio (dtoverlay=disable-wifi). Reboot if it has run"
  else
    pass "wlan0 exists but is down"
  fi

  # DNS_VIP is added inside the LAN prefix so that it stays a secondary. As this
  # host's source address, replies would go to whichever node holds it.
  src="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n1)"
  if [[ "${src}" == "${STANDBY_LAN_IP}" ]]; then
    pass "this standby's own traffic leaves from ${STANDBY_LAN_IP}"
  else
    bad "this standby's traffic to the internet leaves from ${src:-nowhere (no route)}, not ${STANDBY_LAN_IP}"
  fi
fi

# Anything else on :53 either fails AdGuard's publish or, under ip_nonlocal_bind,
# quietly answers in its place. conmon holds the published addresses for
# Podman, which never answers on them: netavark's DNAT carries the queries.
if ! need ss; then
  skip "listeners on :53: ss is not installed"
else
  if [[ ${EUID} -eq 0 ]]; then ssq=(ss); elif sudo -n true 2>/dev/null; then ssq=(sudo -n ss); else ssq=(); fi
  if [[ ${#ssq[@]} -eq 0 ]]; then
    skip "which processes listen on :53. Naming them needs root. Re-run with sudo"
  else
    listeners="$("${ssq[@]}" -Hlnptu 'sport = :53' 2>/dev/null)"
    owners="$(grep -oE 'users:\(\("[^"]+"' <<<"${listeners}" | sed 's/.*"\(.*\)"/\1/' | sort -u | tr '\n' ' ')"
    others="$(tr ' ' '\n' <<<"${owners}" | grep -vx -e conmon -e '' | tr '\n' ' ')"
    if [[ -z "${listeners}" ]]; then
      note "nothing listens on :53 on the host. netavark's DNAT carries the queries to sb-adguardhome"
    elif [[ -n "${others}" ]]; then
      bad "something other than Podman listens on :53: ${others}. Stop it (host-prep.sh expects nothing else)"
    else
      pass "only Podman's conmon holds :53 on the host"
    fi
  fi
fi

# keepalived's clock probe asks only whether NTP has set the clock since the
# boot, so a clock that NTP no longer keeps shows here alone.
if ! need timedatectl; then
  skip "the clock: timedatectl is not available"
elif [[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" == yes ]]; then
  pass "the clock is NTP-synchronised, so DNSSEC validates"
else
  bad "the clock is not NTP-synchronised: NTP has not set it since the boot, or has not answered"
  printf '      for nine hours. DNSSEC fails against a stale clock (timedatectl timesync-status)\n'
fi

# Under-voltage on a Zero shows first as the USB network adapter dropping out,
# which reads as a flapping standby rather than as a power supply.
if ! need vcgencmd; then
  note "vcgencmd is not installed, so under-voltage and throttling were not checked"
else
  throttled="$(vcgencmd get_throttled 2>/dev/null | sed -n 's/^throttled=//p')"
  if [[ ! "${throttled}" =~ ^0x[0-9a-fA-F]+$ ]]; then
    skip "under-voltage and throttling: vcgencmd did not answer (the user needs the video group)"
  elif (( throttled == 0 )); then
    pass "no under-voltage or throttling since boot (get_throttled 0x0)"
  else
    what=""
    (( throttled & 0x1 )) && what+="under-voltage now, "
    (( throttled & 0x4 )) && what+="throttled now, "
    (( throttled & 0x8 )) && what+="at the temperature limit now, "
    (( throttled & 0x10000 )) && what+="under-voltage since boot, "
    (( throttled & 0x40000 )) && what+="throttled since boot, "
    (( throttled & 0x80000 )) && what+="temperature limit since boot, "
    bad "get_throttled is ${throttled} (${what%, }): fix the power supply before the USB adapter drops"
  fi
fi

nonlocal="$(cat /proc/sys/net/ipv4/ip_nonlocal_bind 2>/dev/null)"
if [[ "${nonlocal}" == 1 ]]; then
  pass "net.ipv4.ip_nonlocal_bind is 1, so AdGuard can publish DNS_VIP while the Pi 4 holds it"
else
  bad "net.ipv4.ip_nonlocal_bind is ${nonlocal:-unreadable}: the next start of sb-adguardhome fails to"
  printf '      bind DNS_VIP and takes %s:53 down with it. Run scripts/host-prep.sh\n' "${STANDBY_LAN_IP}"
fi

# This host resolves through its own AdGuard, then a public resolver, never the
# Pi: the standby is what is left when the Pi is gone.
if [[ ! -r /etc/resolv.conf ]]; then
  bad "/etc/resolv.conf is unreadable"
else
  servers="$(awk '$1 == "nameserver" {print $2}' /etc/resolv.conf)"
  first="$(head -n1 <<<"${servers}")"
  if grep -Fqx -e "${PI_LAN_IP}" -e "${DNS_VIP}" <<<"${servers}"; then
    bad "/etc/resolv.conf names the Pi 4 (${PI_LAN_IP} or DNS_VIP): this standby must resolve without it"
  elif [[ "${first}" == "${STANDBY_LAN_IP}" ]]; then
    pass "this host resolves through its own AdGuard first (${STANDBY_LAN_IP})"
  else
    bad "/etc/resolv.conf's first nameserver is ${first:-none}, not ${STANDBY_LAN_IP}: NetworkManager"
    printf '      or DHCP rewrote it. host-prep.sh sets dns=none and writes it\n'
  fi
fi

# ---------------------------------------------------------------------------
# keepalived and DNS_VIP. keepalived is not taken at its word: once it has
# dropped a script it thinks insecure it runs on, active and healthy-looking,
# with no health check at all. So its journal is read, and its probes are run.
# ---------------------------------------------------------------------------
KA_DROPPED='Disabling track script|track script .* not found|SECURITY VIOLATION|Unsafe permissions'
KA_DROPPED+='|Unable to set default user|Unable to set uid|not executable for uid|Cannot find script'
KA_DROPPED+='|Permissions failure for script|Unable to access script| - removing'
if ! need systemctl; then
  skip "keepalived: systemctl is not available"
elif ! systemctl cat keepalived.service >/dev/null 2>&1; then
  bad "failover not installed: make failover. keepalived is absent, so this standby never takes DNS_VIP"
elif ! systemctl is-active --quiet keepalived; then
  bad "keepalived is installed but not active: this standby cannot take DNS_VIP. make failover"
else
  # Only the running process counts: a line from before the last restart
  # describes a configuration that is no longer loaded.
  inv="$(systemctl show -p InvocationID --value keepalived 2>/dev/null)"
  ka_log=""
  [[ -n "${inv}" ]] &&
    ka_log="$(journalctl -q -o cat --no-pager "_SYSTEMD_INVOCATION_ID=${inv}" 2>/dev/null)"
  # A BACKUP keepalived logs almost nothing once started, and the 32M journal
  # rotates its start-up lines away on a long run. That is noted rather than
  # passed or skipped as unreadable: it is established only when the system
  # journal is readable and reaches nowhere before keepalived started. -r,
  # because with -n alone journalctl prints the first entry after --until when
  # nothing precedes it. A reload since (make failover) logs the script checks
  # again, but not the state it keeps.
  rotated=0
  ka_start="$(systemctl show -p ActiveEnterTimestamp --value --timestamp=unix keepalived 2>/dev/null | tr -d '@')"
  if [[ "${ka_start}" =~ ^[0-9]+$ ]] &&
     [[ -n "$(journalctl -q --no-pager --system -o short-unix -n 1 2>/dev/null)" ]] &&
     [[ -z "$(journalctl -q --no-pager --system -o short-unix -r --until "@${ka_start}" -n 1 2>/dev/null)" ]]; then
    rotated=1
  fi
  # Nor does a line from before the last reload, which keeps the invocation:
  # make failover reloads, so a complaint it has since fixed would otherwise
  # fail every run until a restart. The VRRP child logs a bare "Reloading" and
  # then reads the whole configuration again (keepalived 2.3.3
  # keepalived/vrrp/vrrp_daemon.c:824). The parent's own "Reloading ..." is no
  # boundary, since a change it refuses reaches no child. The state is kept
  # across a reload, so it is read from the whole run. The lines are kept by
  # index: appending each to one string is quadratic under mawk, Debian's awk.
  ka_loaded="${ka_log}"; rechecked=0
  if grep -qx 'Reloading' <<<"${ka_log}"; then
    rechecked=1
    ka_loaded="$(awk '$0 == "Reloading" { n = 0 } { kept[++n] = $0 } END { for (i = 1; i <= n; i++) print kept[i] }' <<<"${ka_log}")"
  fi
  if [[ -z "${ka_log}" && ${rotated} -eq 0 ]]; then
    skip "keepalived's journal: nothing readable for its current run (needs root or the systemd-journal group)"
  else
    dropped="$(grep -E "${KA_DROPPED}" <<<"${ka_loaded}" | sort -u | head -n 5)"
    if [[ -n "${dropped}" ]]; then
      bad "keepalived is active but dropped part of its configuration, and runs on without it:"
      printf '%s\n' "${dropped}" | sed 's/^/      /'
    elif [[ ${rotated} -eq 1 && ${rechecked} -eq 0 ]]; then
      note "keepalived's start-up lines have rotated out of the 32M journal, so its dropped-script check was"
      printf '      not re-read (make failover reloads it and checks them again)\n'
    else
      pass "keepalived is active and its journal shows no dropped script or VIP$( ((rechecked)) && printf ' since its last reload')"
    fi
    # The last transition still in the journal is the current state. With none
    # left, the address says which side of VRRP this host is on.
    ka_state="$(grep -oE 'Entering (MASTER|BACKUP|FAULT) STATE' <<<"${ka_log}" | tail -n1 | awk '{print $2}')"
    if [[ -z "${ka_state}" && ${rotated} -eq 1 ]]; then
      if grep -qF " ${DNS_VIP}/" < <(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null); then
        note "keepalived's state inferred, not read: MASTER, as ${LAN_IF} holds DNS_VIP"
      else
        note "keepalived's state inferred, not read: BACKUP, as ${LAN_IF} does not hold DNS_VIP"
      fi
    else
      case "${ka_state}" in
        FAULT) bad "keepalived is in FAULT: ${LAN_IF} is down or the instance cannot run, so this standby cannot take DNS_VIP" ;;
        MASTER|BACKUP) pass "keepalived's instance is ${ka_state}, not FAULT" ;;
        *) skip "keepalived's state: its journal has no 'Entering ... STATE' line for this run" ;;
      esac
    fi
  fi
fi

if ! need dig; then
  skip "keepalived's probes and DNS_VIP: dig is not installed"
else
  failing=""
  sh "${HEALTH}" adguard "${STANDBY_LAN_IP}" "${PROBE}" "${PI_LAN_IP}" || failing+="adguard "
  sh "${HEALTH}" unbound 172.28.1.53 || failing+="unbound "
  sh "${HEALTH}" clock || failing+="clock "
  if [[ -n "${failing}" ]]; then
    bad "keepalived's probes fail on this standby: ${failing}. It advertises below 100, and a Pi 4"
    printf '      failing the same way would keep DNS_VIP rather than hand it here\n'
  else
    pass "keepalived's three probes pass on this standby (adguard, unbound, clock)"
  fi

  if grep -qF " ${DNS_VIP}/" < <(ip -4 -o addr show dev "${LAN_IF}" 2>/dev/null); then
    note "this standby holds DNS_VIP ${DNS_VIP}: the Pi 4 is down, unhealthy or handed over"
    printf '      (standby-watch.timer alerts on this, the gateway'"'"'s make failover-status says why)\n'
  else
    ask "${PROBE}" "${DNS_VIP}"; vip_rc=$?; vip_rw="${dns_addr}"
    if [[ "${vip_rw}" == "${PI_LAN_IP}" ]]; then
      pass "DNS_VIP is held elsewhere, and answers the rewrite: the Pi 4 is serving"
    elif [[ ${vip_rc} -eq 9 ]]; then
      bad "nothing answers on DNS_VIP ${DNS_VIP}:53 and this standby does not hold it. Every DHCP"
      printf '      client is without DNS. Compare both nodes'"'"' keepalived journals\n'
    else
      bad "DNS_VIP answers ${PROBE} with '${vip_rw:-nothing}' (${dns_status}), not ${PI_LAN_IP}, and is not held here"
    fi
  fi
fi

# alert.sh leaves its unit failed when ALERT_URL took no alert, and the next one
# delivered clears it. A note, as a WAN outage leaves one too, and a failure
# here would go out by the same path.
while read -r unit; do
  note "an alert was not delivered on $(systemctl show -p InactiveEnterTimestamp --value "${unit}"): ${unit}"
  printf "      failed. sudo journalctl -u '%s' says why, and\n" "${unit}"
  printf "      sudo systemctl reset-failed '%s' clears this\n" "${unit}"
done < <(systemctl list-units 'standby-alert@*' --failed --plain --no-legend 2>/dev/null | awk '{print $1}')

# ---------------------------------------------------------------------------
# What is installed here against what this checkout and .env give. A git pull,
# or a value changed in .env, reaches a running standby only through the step
# that installs it. Until that has run, a takeover serves with the old rule,
# probe or image, and nothing above can tell. The firewall is compared rule by
# rule as it is loaded, since one accept put ahead of the others opens this host.
# ---------------------------------------------------------------------------
in_force() {  # WHAT TARGET CMD...  CMD, a check, finds what make TARGET installs
  local what="$1" target="$2" out
  shift 2
  if out="$("${rootq[@]}" "$@" 2>&1)"; then
    pass "${out}"
  else
    bad "${what} not as .env and this checkout give it. make ${target} applies it:"
    sed 's/^/      /' <<<"${out}"
  fi
}
rootq=()
[[ ${EUID} -eq 0 ]] || rootq=(sudo -n)
if [[ ${EUID} -ne 0 ]] && ! sudo -n true 2>/dev/null; then
  skip "the firewall, keepalived's files and the units against .env: they are root's. Re-run with sudo"
else
  in_force "the firewall is" firewall "${ROOT}/scripts/firewall-setup.sh" --check
  in_force "what keepalived runs is" failover "${ROOT}/scripts/failover-setup.sh" --check
  in_force "what the units run is" up "${ROOT}/../tools/stack.sh" "${ROOT}" check
fi

# --- the operating system -----------------------------------------------------
# The system, security updates, sudo and SSH's policy, as
# tools/host-baseline.sh holds every host to them: Debian 13, sshd -T, the
# upgrades' last run, a reboot left waiting, and sudo-rs as sudo.
# sshd -T reads the host keys, so it is root's, as sudo -n allows. Then the
# resources the timer checks, and that the timer runs.
as_root=()
[[ ${EUID} -eq 0 ]] || as_root=(sudo -n)
if [[ ${EUID} -ne 0 ]] && ! sudo -n true 2>/dev/null; then
  skip "the host's baseline: sshd -T and apt's state are root's. Re-run with sudo"
else
  for check in host-baseline.sh host-health.sh; do
    relay "tools/${check} --check" "it checked nothing" "${as_root[@]}" "${STACK_TOOLS}/${check}" "${ROOT}" --check
  done
fi

# The packages under the stack, at ../tools/host-packages.txt's versions:
# Podman's and Debian's others at their floors, which unattended-upgrades
# keeps them above, and no Docker beside them.
host_checks host-packages.sh

echo
if [[ "${#skipped[@]}" -gt 0 ]]; then
  printf '%s check(s) did not run%s:\n' "${#skipped[@]}" \
    "$( ((STRICT)) && printf ' (--strict: counted as failures)')"
  printf '  - %s\n' "${skipped[@]}"
  echo
fi
if [[ "${fail}" -ne 0 ]]; then
  echo "Smoke test FAILED. Work top down: a restarting container invalidates"
  echo "everything below it."
elif [[ "${#skipped[@]}" -gt 0 ]]; then
  echo "No failures, but the run was incomplete: see the skipped checks above."
else
  echo "Smoke test passed."
fi
echo
echo "What it cannot see: whether the gateway's sync is keeping this standby's"
echo "rules current (the Pi's make smoke), whether VRRP adverts pass between the two"
echo "nodes (only a handover drill shows that, docs/07-standby.md in the gateway"
echo "repository), and a filter rebuild's memory peak until one happens."
exit "${fail}"
