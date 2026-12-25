#!/usr/bin/env bash
# gateway/scripts/standby-sync.sh in a Debian 13 container, over stand-ins for
# this Pi's AdGuard and the standby's, one plain and one behind the certificate
# the script trusts, and for adguardhome-sync, which makes the standby as the Pi
# is and says so as the tool does. When it pushes and when there is nothing to
# push: a first run, a change on either side to a setting it compares and to one
# it does not, an edit during a push, a push that fails, a day gone by, a new
# .env, FORCE=1. What it refuses and what fails it, and that each read is one
# session, closed after.
# Each case states what it expects, and the run exits 1 if any does not hold.
# Run it when the script, gateway/scripts/adguard.py or a pin of AdGuard's or
# the sync's changes (the estate's AGENTS.md, section 6).
#
#   tests/standby-sync.sh   needs Podman or Docker, and Debian's archive
#
# What the published tool and AdGuard do is gateway/docs/records.md's, under
# adguardhome-sync.
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
[[ "${1:-}" == --inside ]] || in_debian --cap-add NET_ADMIN

# --- inside the container, as root --------------------------------------------
apt_ready
apt_get "python3-yaml, dig, curl, openssl and ip" python3-yaml bind9-dnsutils curl openssl iproute2
# The stand-ins are asked directly.
unset http_proxy
PI=192.168.0.2 STANDBY=192.168.0.3 AGH=172.28.1.10
for a in "${PI}" "${STANDBY}" "${AGH}"; do ip addr add "${a}/32" dev lo; done
mkdir /t && cp -R /tree/gateway /tree/tools /t/
STATE=/var/lib/gateway-standby-sync
certificate() {
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 -subj /CN=standby \
    -keyout "$1.key" -out "$1.crt" -addext "subjectAltName=IP:${STANDBY}" -addext basicConstraints=critical,CA:FALSE 2>/dev/null
}
certificate /t/standby
certificate /t/other
cat >/t/over <<ENV
DOMAIN=home.example
PI_LAN_IP=${PI}
STANDBY_LAN_IP=${STANDBY}
ADGUARD_USER=admin
ADGUARD_PASSWORD=fixture-password-1
STANDBY_ADGUARD_USER=sync
STANDBY_ADGUARD_PASSWORD=fixture-password-2
STANDBY_ADGUARD_CERT=/t/standby.crt
ENV
cp /tree/tests/fixtures/gateway.env /t/gateway/.env
overlay_env /t/gateway/.env /t/over
touch -d '-26 hours' /t/gateway/.env /t/gateway/stacks/dns.yaml /t/gateway/scripts/standby-sync.sh

cat >/t/standin.py <<'PY'
import copy, http.server, json, socket, ssl, struct, threading

PI = {"/status": {"version": "v1.0.3", "protection_enabled": True}, "/profile": {"language": "en", "theme": "auto"},
      "/parental/status": {"enabled": False}, "/safesearch/status": {"enabled": False},
      "/safebrowsing/status": {"enabled": False}, "/dns_info": {"upstream_dns": ["172.28.1.53:53"], "ratelimit": 1000},
      "/rewrite/settings": {"enabled": True},
      "/rewrite/list": [{"domain": "*.home.example", "answer": "192.168.0.2", "enabled": True}],
      "/filtering/status": {"enabled": True, "interval": 24, "user_rules": ["||one.example^"], "whitelist_filters": None,
                            "filters": [{"url": "https://lists.example/a", "enabled": True, "rules_count": 7,
                                         "last_updated": "2026-12-25T00:00:00Z"}]},
      "/blocked_services/get": {"ids": ["tiktok"], "schedule": {"time_zone": "UTC"}},
      "/clients": {"clients": [{"name": "Work network", "ids": ["192.168.40.0/24"], "ignore_querylog": True}],
                   "auto_clients": [{"ip": "192.168.0.50"}]},
      "/access/list": {"allowed_clients": [], "disallowed_clients": [], "blocked_hosts": []}}
s = {"pi": PI, "standby": copy.deepcopy(PI), "log": [], "pushes": 0, "tool": "", "deaf": False}
s["standby"]["/filtering/status"]["user_rules"] = []
ACCOUNT = {"pi": ("admin", "fixture-password-1"), "standby": ("sync", "fixture-password-2")}


def push():
    s["pushes"] += 1
    if s["tool"] == "fails":
        return '{"level":"ERROR","msg":"Error syncing client settings"}\n{"level":"ERROR","msg":"Sync done"}\n'
    lists = s["standby"]["/filtering/status"]["filters"]
    s["standby"] = copy.deepcopy(s["pi"])
    s["standby"]["/filtering/status"]["filters"] = lists
    if s["tool"] == "edited meanwhile":
        s["pi"]["/clients"]["clients"][0]["ignore_querylog"] ^= True
    return '{"level":"INFO","msg":"Sync done"}\n'


class AdGuard(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def answer(self, code, body, *head):
        data = (body if isinstance(body, str) else json.dumps(body)).encode()
        self.send_response(code)
        for name, value in (*head, ("Content-Length", str(len(data)))):
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        side, path = self.server.side, self.path.removeprefix("/control")
        if self.path == "/push":
            return self.answer(200, push())
        if self.path == "/test":
            if raw:
                *where, last, value = json.loads(raw)
                at = s
                for key in where:
                    at = at[key]
                at[last] = value
            return self.answer(200, s)
        s["log"].append("%s %s%s" % (side, path, " with a password" if self.headers.get("Authorization") else ""))
        if path == "/login":
            if tuple(json.loads(raw).values()) != ACCOUNT[side]:
                return self.answer(403, "")
            return self.answer(200, "", ("Set-Cookie", "agh_session=%s; Path=/" % side))
        if self.headers.get("Cookie") != "agh_session=" + side:
            return self.answer(401, "")
        return self.answer(302, "") if path == "/logout" else self.answer(200, s[side][path])

    do_POST = do_GET

    def log_message(self, *a):
        pass


def dns(address):
    names = {"vrrp-probe.home.example": "192.168.0.2", "alive.gw-health": "127.0.0.53"}
    with socket.create_server((address, 53)) as server:
        while True:
            c, _ = server.accept()
            with c:
                q = c.recv(2048)[2:]
                end, labels = 12, []
                while q[end]:
                    labels.append(q[end + 1:end + 1 + q[end]].decode())
                    end += q[end] + 1
                a = "192.0.2.9" if s["deaf"] and address.endswith(".3") else names[".".join(labels)]
                r = (q[:2] + b"\x85\x80\x00\x01\x00\x01\x00\x00\x00\x00" + q[12:end + 5]
                     + b"\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x00\x00\x04" + socket.inet_aton(a))
                c.sendall(struct.pack("!H", len(r)) + r)


for side, at in (("pi", ("172.28.1.10", 3000)), ("standby", ("192.168.0.3", 3443))):
    server = http.server.ThreadingHTTPServer(at, AdGuard)
    server.side = side
    if side == "standby":
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain("/t/standby.crt", "/t/standby.key")
        server.socket = context.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever).start()
for address in ("192.168.0.2", "192.168.0.3"):
    threading.Thread(target=dns, args=(address,)).start()
PY
python3 -I /t/standin.py >/t/standin.log 2>&1 &
trap 'kill $!' EXIT
printf '#!/bin/sh\nexit 0\n' >/usr/local/bin/podman
printf '#!/bin/sh\nexec curl -sS http://%s:3000/push\n' "${AGH}" >/t/tools/stack.sh
chmod 0755 /usr/local/bin/podman /t/tools/stack.sh
for _ in {1..50}; do curl -fsS "http://${AGH}:3000/test" >/dev/null 2>&1 && break; sleep 0.1; done

# given '["pi", "/clients", …, VALUE]' sets one value of what the stand-ins hold,
# and kept KEY... prints one.
given() { curl -fsS -d "$1" "http://${AGH}:3000/test" >/dev/null; }
kept() { curl -fsS "http://${AGH}:3000/test" | python3 -c 'import json, sys
v = json.load(sys.stdin)
for k in sys.argv[1:]: v = v[int(k) if isinstance(v, list) else k]
print("\n".join(v) if isinstance(v, list) else v)' "$@"; }
# Lines of .env set, and the file given an age no push is older than.
env_is() { printf '%s\n' "$@" >/t/over; overlay_env /t/gateway/.env /t/over; touch -d '-26 hours' /t/gateway/.env; }
# One run of the sync: what it said, how it ended, whether it pushed and what
# it asked.
run() {
  given '["log", []]'; given '["pushes", 0]'
  out="$(env "$@" /t/gateway/scripts/standby-sync.sh 2>&1)"; rc=$?
  pushes="$(kept pushes)" asked="$(kept log)"
}
passes() { [[ "${rc}" -eq 0 && "${pushes}" -eq "$1" ]]; }
fails() { [[ "${rc}" -eq 1 && "${pushes}" -eq "$1" ]]; }
times() { [[ "$(grep -c -- "$2" <<<"${asked}")" -eq "$1" ]]; }

section "1. the first push, and nothing to push after it"
run
expect "the first run pushes and passes" passes 1
expect "and reads both back" has "${out}" "the standby matches this Pi in every mirrored section, on v1.0.3"
expect "leaving the standby as the Pi is" test "$(kept standby /filtering/status user_rules)" = "||one.example^"
run
expect "with nothing changed there is no push" passes 0
expect "and it says since when" has "${out}" "nothing has changed on either side since the push of"
expect "the two are compared all the same" has "${out}" "the standby matches this Pi in every mirrored section"
expect "and the standby asked for a name" has "${out}" "the standby answers vrrp-probe.home.example with ${PI}"
expect "each side is signed in to once" times 2 "/login$"
expect "and out of" times 2 "/logout$"
expect "and no request carries a password" lacks "${asked}" "with a password"
given '["pi", "/filtering/status", "filters", 0, "last_updated", "2026-12-26T00:00:00Z"]'
given '["standby", "/filtering/status", "filters", 0, "rules_count", 9]'
given '["pi", "/clients", "auto_clients", []]'
run
expect "a list refreshed and a client AdGuard met or forgot are no change" passes 0

section "2. what is pushed"
given '["pi", "/clients", "clients", 0, "ignore_querylog", false]'
run
expect "a client's own setting changed on the Pi" passes 1
given '["standby", "/safebrowsing/status", "enabled", true]'
run
expect "safe browsing switched on at the standby" passes 1
expect "which is as the Pi has it again" test "$(kept standby /safebrowsing/status enabled)" = False
touch -d '-25 hours' "${STATE}/pushed"
run
expect "a day after the last push, whatever has changed" passes 1
run
expect "and not again" passes 0
touch /t/gateway/.env
run
expect "a .env newer than the push" passes 1
env_is
run FORCE=1
expect "FORCE=1, whatever has changed" passes 1
given '["pi", "/clients", "clients", 0, "ignore_querylog", true]'
given '["tool", "edited meanwhile"]'
run
given '["tool", ""]'
run
expect "an edit made on the Pi while a push ran, by the next run" passes 1
expect "so the standby has it" test "$(kept standby /clients clients 0 ignore_querylog)" = False

section "3. what is refused, and what fails"
given '["standby", "/rewrite/settings", "enabled", false]'
run
expect "a compared setting changed on the standby is refused, and not pushed over" fails 0
expect "naming it" has "${out}" "rewrite_settings.enabled: the standby now false, the last push true"
run FORCE=1
expect "but with FORCE=1" passes 1
given '["tool", "fails"]'
given '["pi", "/clients", "clients", 0, "ignore_querylog", true]'
run
expect "a push that fails by the tool's log fails the run" fails 1
given '["pi", "/clients", "clients", 0, "ignore_querylog", false]'
given '["tool", ""]'
run
expect "and the next run pushes, though both are as the push before left them" passes 1
given '["deaf", true]'
run
expect "a standby that stops answering fails a run with nothing to push" fails 0
expect "by name" has "${out}" "the standby does not answer vrrp-probe.home.example with ${PI}"
given '["deaf", false]'
env_is STANDBY_ADGUARD_PASSWORD=wrong-password
run
expect "a wrong password fails before any push" fails 0
expect "and is named" has "${out}" \
  "the standby: signing in: HTTP 403, STANDBY_ADGUARD_USER and STANDBY_ADGUARD_PASSWORD are not its account"
env_is STANDBY_ADGUARD_PASSWORD=fixture-password-2 STANDBY_ADGUARD_CERT=/t/other.crt
run
expect "so does another certificate" fails 0
expect "by the reason TLS gives" has "${out}" CERTIFICATE_VERIFY_FAILED
expect "and no password crosses" lacks "${asked}" "standby /login"
finish
