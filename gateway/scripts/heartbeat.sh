#!/usr/bin/env bash
# Tells HEARTBEAT_URL every five minutes that this gateway is healthy, or what
# is wrong with it. Run by gateway-heartbeat.timer, which scripts/schedule.sh
# installs only while HEARTBEAT_URL is set.
#
# OnFailure= reports a unit that ran and failed. It cannot report a Pi that is
# off, a power cut or a WAN outage, and Uptime Kuma, which runs here, cannot
# report itself (AGENTS.md §5). Those are silence, so the alert has to come
# from outside the house: HEARTBEAT_URL is a check on healthchecks.io, or on an
# instance of it, which expects a ping every five minutes and alerts once one
# is later than its grace time.
#
# So a ping has to mean healthy, not merely powered. The success ping is sent
# only when all of these hold, each bounded and none needing the WAN:
#   - AdGuard answers the *.DOMAIN rewrite on PI_LAN_IP:53, and Unbound its
#     TTL-0 alive.gw-health behind it, asked with keepalived's probe script,
#   - NTP has set the clock since the Pi booted, asked with the same script, as
#     Unbound refuses signed names against a clock that is wrong,
#   - Traefik answers HTTPS on PI_LAN_IP:443,
#   - Traefik's CrowdSec plugin and the host bouncer pulled decisions within
#     the last two minutes,
#   - Uptime Kuma recorded a check within the last five minutes, so its own
#     alerts through ALERT_URL are still being made,
#   - while ALERT_URL is the Pi's own ntfy, it answers its health check.
# Otherwise the reasons go to HEARTBEAT_URL/fail, which alerts at once. A first
# failed run goes to /log instead, which healthchecks records without changing
# the check's state (healthchecks v4.4 hc/api/models.py L517-L539): a
# `make restart` or `make update` fails one run, and should page nobody.
#
# It exits non-zero only when HEARTBEAT_URL could not be told, and OnFailure=
# reports that through ALERT_URL. What failed on the Pi is the ping's to
# report, not the exit status's: the same failure through both would page
# twice. The body is the reasons alone. They name variables and containers,
# never an address, a hostname or a log line, and stay far below the
# 10,000-byte PING_BODY_LIMIT healthchecks keeps by default (hc/settings.py
# L272).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

require_root
load_env "${ROOT}/.env"

if [[ -z "${HEARTBEAT_URL:-}" ]]; then
  echo "HEARTBEAT_URL is unset. Nothing was sent, and nothing off the Pi expects it." >&2
  exit 1
fi

STATE_DIR=/var/lib/gateway-heartbeat
mkdir -p "${STATE_DIR}"
chmod 0700 "${STATE_DIR}"
counter="${STATE_DIR}/failures"
HEALTH="${ROOT}/config/static/keepalived/dns-health.sh"

reasons=()

# Over TCP, which AdGuard does not rate-limit, and with answers that need no
# WAN: the rewrite is AdGuard's own and alive.gw-health is Unbound's local data.
# keepalived's probe names, which failover-setup.sh keeps out of AdGuard's query
# log and statistics only with failover on. With it off, both are logged at
# every run (docs/01-install.md).
if ! command -v dig >/dev/null 2>&1; then
  reasons+=("dig is not installed, so AdGuard could not be asked (apt install bind9-dnsutils)")
elif ! timeout 10 sh "${HEALTH}" adguard "${PI_LAN_IP}" "vrrp-probe.${DOMAIN}" "${PI_LAN_IP}"; then
  reasons+=("AdGuard does not answer the *.DOMAIN rewrite on PI_LAN_IP:53")
elif ! timeout 10 sh "${HEALTH}" unbound "${PI_LAN_IP}"; then
  reasons+=("Unbound does not answer alive.gw-health behind AdGuard on PI_LAN_IP:53")
fi

timeout 10 sh "${HEALTH}" clock ||
  reasons+=("NTP has not set the Pi's clock since it booted, so Unbound may refuse signed names")

# Any status will do: what answers is Traefik, whatever its middlewares make
# of this host's own address. curl writes 000 when nothing answered, so there
# is no `|| echo` here (AGENTS.md §6). The certificate is Kuma's to watch.
code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 \
          --resolve "auth.${DOMAIN}:443:${PI_LAN_IP}" "https://auth.${DOMAIN}/" 2>/dev/null)"
[[ "${code}" =~ ^[1-5][0-9][0-9]$ ]] || reasons+=("Traefik does not answer HTTPS on PI_LAN_IP:443")

# Registered is not pulling, as smoke.sh reads it: a pull within two minutes
# proves the bouncer runs and the LAPI accepts its key. The plugin polls every
# 15 s and the host bouncer every 10 s. The LAPI files a pull from a new address
# under name@address, so the newest counts.
BOUNCERS_PY="$(cat <<'PY'
import json, re, sys
from datetime import datetime, timezone

bouncers = json.load(sys.stdin) or []
now = datetime.now(timezone.utc)
for name, what in (("traefik", "Traefik's CrowdSec plugin"), ("firewall", "the host bouncer")):
    newest = None
    for b in bouncers:
        if b.get("name") != name and not str(b.get("name")).startswith(name + "@"):
            continue
        m = re.match(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?(Z|[+-]\d\d:\d\d)$", b.get("last_pull") or "")
        if m:
            t = datetime.strptime(m.group(1) + m.group(2).replace("Z", "+00:00"), "%Y-%m-%dT%H:%M:%S%z")
            newest = t if newest is None or t > newest else newest
    if newest is None:
        print("%s has never pulled decisions" % what)
    elif (now - newest).total_seconds() > 120:
        print("%s last pulled decisions %d min ago" % (what, (now - newest).total_seconds() // 60))
print("DONE")
PY
)"
if ! pulls="$(timeout 20 podman exec gw-crowdsec cscli bouncers list -o json 2>/dev/null)"; then
  reasons+=("CrowdSec's bouncers could not be listed: gw-crowdsec is down, or podman did not answer")
elif ! stale="$(timeout 15 python3 -c "${BOUNCERS_PY}" <<<"${pulls}" 2>/dev/null)" || [[ "${stale}" != *DONE ]]; then
  reasons+=("CrowdSec's bouncer list could not be read, so whether the bouncers pull is unknown")
else
  while IFS= read -r line; do
    [[ -n "${line}" ]] && reasons+=("${line}")
  done <<<"${stale%DONE}"
fi

# Kuma publishes no port and its API is a logged-in socket.io session, so its
# newest heartbeat is read from its database, which the stack pins to SQLite
# (stacks/observability.yaml). Every check stores a row stamped in UTC as
# 'YYYY-MM-DD HH:mm:ss.SSS' (uptime-kuma 2.5.13 server/model/monitor.js
# L459-L461 and L1070, redbean-node 0.3.3 isoDateTimeMillis), and its monitors
# check every minute, so a newest row five minutes old is a Kuma that stopped
# checking: wedged, stopped, or with every monitor paused. Kuma writes the
# volume, so the database is opened as ../tools/nofollow.py opens a
# container's file, through no link it could put there.
KUMA_PY="$(cat <<'PY'
import sys
from datetime import datetime, timezone

sys.path.insert(0, sys.argv[1])
import nofollow

row = nofollow.sqlite(sys.argv[2], "kuma.db", timeout=10).execute(
    "SELECT time FROM heartbeat ORDER BY id DESC LIMIT 1").fetchone()
if row is None:
    print("never")
else:
    t = datetime.strptime(str(row[0])[:19], "%Y-%m-%d %H:%M:%S").replace(tzinfo=timezone.utc)
    print(max(0, int((datetime.now(timezone.utc) - t).total_seconds())))
PY
)"
kuma="$(timeout 10 podman volume inspect --format '{{ .Mountpoint }}' gw_uptime_kuma 2>/dev/null)"
if [[ -z "${kuma}" ]]; then
  reasons+=("Uptime Kuma's volume could not be found: podman did not answer, or gw_uptime_kuma is gone")
elif ! age="$(timeout 15 python3 -I -B -c "${KUMA_PY}" "${ROOT}/../tools" "${kuma}" 2>/dev/null)" ||
     [[ ! "${age}" =~ ^([0-9]+|never)$ ]]; then
  reasons+=("Uptime Kuma's database could not be read, so whether it still checks is unknown")
elif [[ "${age}" == never ]]; then
  reasons+=("Uptime Kuma has recorded no check at all")
elif (( age > 300 )); then
  reasons+=("Uptime Kuma recorded its last check $((age / 60)) min ago: it is stopped, wedged, or every monitor is paused")
fi

# While ALERT_URL is the Pi's own ntfy, every other alert goes through it,
# Kuma's that it is down among them, so only this ping can say so. Asked at
# its address on gw_edge, as Kuma asks it, so Traefik's answer above does not
# stand in for it.
if [[ "${ALERT_URL:-}" =~ ^https://([^/@]*@)?ntfy\.([^/:@]+)(:443)?/ && "${BASH_REMATCH[2]}" == "${DOMAIN}" ]]; then
  health="$(curl -s --max-time 10 http://172.28.0.19:8080/v1/health 2>/dev/null)"
  [[ "${health}" =~ \"healthy\":true ]] || reasons+=("ntfy, where ALERT_URL sends every alert, does not answer its health check")
fi

# The URL goes in on stdin rather than argv, as alert.sh sends ALERT_URL: the
# check's UUID is readable from /proc/<pid>/cmdline by any local user while
# curl runs, and it is all anyone needs to report this gateway healthy. Each
# attempt is bounded, and --retry repeats only what curl counts as transient,
# so a check that no longer exists (404) fails at once. POST, because a check
# can be set to ignore every other method (hc/api/views.py L216-L217).
send() {  # send ENDPOINT BODY
  printf 'url = "%s%s"\n' "${HEARTBEAT_URL%/}" "$1" |
    curl -K - --silent --show-error --fail --max-time 10 --retry 3 --retry-connrefused \
         --data-binary "$2" -o /dev/null
}

if [[ ${#reasons[@]} -eq 0 ]]; then
  rm -f "${counter}"
  if send "" ""; then
    echo "OK: AdGuard, Unbound, Traefik, both bouncers and Uptime Kuma answered, and the clock is set. HEARTBEAT_URL told"
    exit 0
  fi
  echo "healthy, but HEARTBEAT_URL could not be told" >&2
  exit 1
fi

count="$(cat "${counter}" 2>/dev/null)"
[[ "${count}" =~ ^[0-9]+$ ]] || count=0
count=$((count + 1))
echo "${count}" >"${counter}"
endpoint=/fail
(( count < 2 )) && endpoint=/log
printf '%s\n' "${reasons[@]}"
if send "${endpoint}" "$(printf '%s\n' "${reasons[@]}")"; then
  if [[ "${endpoint}" == /log ]]; then
    echo "unhealthy for the first run in a row: logged at HEARTBEAT_URL, alerting at the next"
  else
    echo "unhealthy for ${count} runs in a row: HEARTBEAT_URL told it failed"
  fi
  exit 0
fi
echo "unhealthy, and HEARTBEAT_URL could not be told" >&2
exit 1
