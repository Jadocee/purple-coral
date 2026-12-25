#!/usr/bin/env bash
# gateway/scripts/adguard-filters.sh against a stand-in for AdGuard Home on a
# loopback port, which decides a name by the rules' own rank and loads what is
# written to it in the background, as AdGuard v1.0.3 does. What each mode
# writes, asks and says: a fresh AdGuard, one with nothing to change, one that
# is slow to load a change, .env naming less than AdGuard holds, a second copy
# of filter_1, and each refusal. The operator's own rules keep their place
# throughout, one session is opened and closed, and the rules are written once.
# Each case states what it expects, and the run exits 1 if any does not hold.
# Run it when the script, gateway/scripts/adguard.py or AdGuard's pin changes
# (the estate's AGENTS.md, section 6).
#
#   tests/adguard-filters.sh   needs python3 and curl, and no network
#
# What AdGuard itself answers is gateway/docs/records.md's, under AdGuard.
set -uo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

work="$(mktemp -d)"
trap '[[ -z "${standin:-}" ]] || kill "${standin}"; rm -rf -- "${work:?}"' EXIT
mkdir -p "${work}/t"
cp -a "${ROOT}/gateway" "${ROOT}/tools" "${work}/t/"
G="${work}/t/gateway"
FILTERS="${G}/config/static/adguard"

cat >"${work}/standin.py" <<'PY'
import http.server, ipaddress, json, time, urllib.parse

SERVICES = {"tiktok": ("social", "tiktok.com"), "4chan": ("social", "4chan.org"), "facebook": ("social", "facebook.com"),
            "reddit": ("social", "reddit.com"), "twitter": ("social", "x.com"), "steam": ("gaming", "steampowered.com"),
            "tinder": ("dating", "tinder.com"), "onlyfans": ("adult", "onlyfans.com")}
s = {"rules": ["! mine", "||mine.example^"], "filters": [], "ids": [], "schedule": {"time_zone": "UTC"}, "clients": [],
     "log": [], "delay": 0, "login": 0, "refuse": {}, "says": {}, "pages": []}
engine, loading, asked, sessions, lines = [], None, [], set(), 0


def is_client(client, who):
    return bool(client) and ipaddress.ip_address(client) in ipaddress.ip_network(who)


def matches(rule, name, client):
    body, _, tail = rule.removeprefix("@@").partition("$")
    if any(o.startswith("client=") and not is_client(client, o[7:]) for o in tail.split(",")):
        return False
    n = body.removeprefix("||").removesuffix("^")
    return body == "*" or body.startswith("||") and ("." + name).endswith("." + n)


def decide(name, client):
    own = next((c for c in s["clients"] if any(is_client(client, i) for i in c["ids"])), {})
    if own.get("filtering_enabled") is False:
        return {"reason": "NotFilteredNotFound"}
    hits = [r for r in engine if matches(r, name, client)]
    if hits:
        hits.sort(key=lambda r: (",important" not in r, not r.startswith("@@")))
        return {"reason": "NotFilteredWhiteList" if hits[0].startswith("@@") else "FilteredBlackList",
                "rules": [{"text": r} for r in hits]}
    if any(("." + name).endswith("." + SERVICES[i][1]) for i in s["ids"]):
        return {"reason": "FilteredBlockedService"}
    return {"reason": "NotFilteredNotFound"}


class AdGuard(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def setup(self):
        global lines
        super().setup()
        lines += 1
        self.line = lines

    def answer(self, code, body=None, cookie=None):
        data = body if isinstance(body, bytes) else (body or "").encode() if isinstance(body, str) else json.dumps(body).encode()
        self.send_response(code)
        if cookie:
            self.send_header("Set-Cookie", cookie)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        global engine, loading
        at = urllib.parse.urlsplit(self.path)
        q = dict(urllib.parse.parse_qsl(at.query))
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        body = json.loads(raw) if raw else {}
        path = at.path.removeprefix("/control")
        if at.path == "/test":
            s.update(body)
            return self.answer(200, s)
        s["log"].append("%s %s line %d%s" % (self.command, path, self.line, "" if path != "/filtering/check_host" else
                                             " %s %s" % (q["name"], q.get("client", "-"))))
        if path == "/login":
            code = s["login"] or (200 if body == {"name": "admin", "password": "fixture-password-1"} else 403)
            sessions.add("agh_session=%d" % len(s["log"]) if code == 200 else None)
            return self.answer(code, "", "agh_session=%d; Path=/; HttpOnly" % len(s["log"]))
        if self.headers.get("Cookie") not in sessions - {None}:
            return self.answer(401, "")
        if path == "/logout":
            sessions.discard(self.headers["Cookie"])
            return self.answer(302, "")
        if path in s["refuse"]:
            return self.answer(*s["refuse"][path])
        wrote = path in ("/filtering/set_rules", "/filtering/add_url", "/filtering/set_url")
        said = "OK\n"
        if path == "/filtering/set_rules":
            s["rules"] = body["rules"]
        elif path == "/filtering/add_url":
            s["filters"].append(dict(body, enabled=True, rules_count=2))
            said = "OK 2 rules\n"
        elif path == "/filtering/set_url":
            next(f for f in s["filters"] if f["url"] == body["url"]).update(body["data"])
        elif path == "/filtering/status":
            said = {"enabled": True, "filters": s["filters"], "whitelist_filters": None, "user_rules": s["rules"]}
        elif path == "/filtering/check_host":
            if loading and time.monotonic() >= loading[0]:
                engine, loading = loading[1], None
            said = decide(q["name"], q.get("client"))
        elif path == "/blocked_services/all":
            said = {"groups": [{"id": g} for g in sorted({g for g, _ in SERVICES.values()})],
                    "blocked_services": [{"id": i, "name": i, "group_id": g, "rules": ["||%s^" % n]}
                                         for i, (g, n) in SERVICES.items()]}
        elif path == "/blocked_services/get":
            said = {"ids": s["ids"], "schedule": s["schedule"]}
        elif path == "/blocked_services/update":
            s["ids"], s["schedule"] = body["ids"], body.get("schedule", {})
        elif path == "/clients":
            said = {"clients": s["clients"], "auto_clients": []}
        elif path == "/clients/add":
            s["clients"].append(body)
        elif path == "/clients/update":
            s["clients"] = [body["data"] if c["name"] == body["name"] else c for c in s["clients"]]
        elif path == "/clients/delete":
            s["clients"] = [c for c in s["clients"] if c["name"] != body["name"]]
        elif path == "/querylog/config":
            said = {"enabled": True, "interval": 86400000}
        elif path == "/querylog":
            said = s["pages"][1 if "older_than" in q else 0]
        else:
            return self.answer(404, "")
        if wrote:
            loads = s["rules"] + [r for f in s["filters"] if f["enabled"] for r in s["says"].get(f["name"], [])]
            loading = (time.monotonic() + s["delay"], loads)
        self.answer(200, said)

    do_POST = do_PUT = do_GET

    def log_message(self, *a):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), AdGuard)
print(server.server_address[1], flush=True)
server.serve_forever()
PY

python3 -I "${work}/standin.py" >"${work}/port" 2>"${work}/standin.log" &
standin=$!
for _ in {1..100}; do [[ -s "${work}/port" ]] && break; sleep 0.1; done
ADGUARD_URL="http://127.0.0.1:$(<"${work}/port")"
export ADGUARD_URL
# A change that never takes is given up on in seconds, not minutes.
sed -i 's/^    PATIENCE = 120$/    PATIENCE = 6/' "${G}/scripts/adguard-filters.py"

now() { curl -fsS -d "$1" "${ADGUARD_URL}/test" >/dev/null; }
kept() { curl -fsS "${ADGUARD_URL}/test" | python3 -c 'import json, sys; print("\n".join(map(str, json.load(sys.stdin)[sys.argv[1]])))' "$1"; }
env_is() { printf '%s\n' "$@" >"${work}/over"; overlay_env "${G}/.env" "${work}/over"; }
# One run of the script: what it said, its exit status and what it asked.
run() {
  now '{"log": []}'
  out="$("${G}/scripts/adguard-filters.sh" "$@" 2>&1 </dev/null)"; rc=$?
  asked="$(kept log)"
}
exits() { [[ "${rc}" -eq "$1" ]]; }
asks() { [[ "$(grep -cE -- "$2" <<<"${asked}")" -eq "$1" ]]; }  # asks N PATTERN
says_only() { [[ -n "${out}" ]] && ! grep -qv "^$1" <<<"${out}"; }
one_session() { asks 1 "^POST /login " && asks 1 "^GET /logout " && [[ "$(grep -oE 'line [0-9]+' <<<"${asked}" | sort -u | wc -l)" -eq 1 ]]; }
writes() { asks "$1" "^(POST|PUT) /[^l]"; }

cp "${ROOT}/tests/fixtures/gateway.env" "${G}/.env"
env_is ADGUARD_USER=admin ADGUARD_PASSWORD=fixture-password-1 IOT_SUBNET=192.168.30.0/24 IOT_VACUUM_HOST=192.168.30.20 \
  TV_HOST=192.168.0.40 QUEST_HOST=192.168.0.41 WORK_SUBNET=192.168.40.0/24 VM_MEDIA_HOST=192.168.0.22 \
  ADGUARD_BLOCK=tiktok,dating,delivery,4chan
LIST="$(sed -n 's/^tiktok\t[^\t]*\t\([^\t]*\)\t.*/\1/p' "${FILTERS}/topics.tsv")"
now "{\"says\": {\"${LIST}\": [\"||tiktokv.example^\"]}}"

section "1. a fresh AdGuard"
run --rules
expect "it exits 0" exits 0
for whose in "the vacuum's rules: 192.168.30.20" "the television's rules: 192.168.0.40" "the Quest's rules: 192.168.0.41" \
  "the work network's rules: 192.168.40.0/24" "the media VM's rules: 192.168.0.22" "the topics' rules: the household" \
  "the work network's client, 192.168.40.0/24" "${LIST}, for ADGUARD_BLOCK's tiktok (2 rules)"; do
  expect "added: ${whose}" has "${out}" "  added    ${whose}"
done
expect "the services are set, and those the household keeps resolve" has "${out}" \
  "set      the blocked services: 3 for the household, tiktok.com 4chan.org tinder.com refused, facebook.com reddit.com x.com steampowered.com resolving"
expect "one session on one connection, signed out of" one_session
expect "every block is written in one go" asks 1 "^POST /filtering/set_rules "
expect "and the operator's own rules come first, as they were" test "$(kept rules | head -n 2)" = $'! mine\n||mine.example^'

section "2. nothing to change"
run --rules
expect "it exits 0" exits 0
expect "everything is present" says_only "  present  "
expect "nothing is written" writes 0
expect "one session on one connection, signed out of" one_session
run --check
expect "--check says OK of everything" says_only "OK    "
expect "in one session" one_session
expect "writing nothing" writes 0

section "3. an AdGuard slow to load what is written"
now '{"delay": 2}'
echo new-telemetry.example >>"${FILTERS}/tv.txt"
run --rules
expect "a name added to a block is waited for" has "${out}" "  replaced the television's rules: 192.168.0.40"
expect "and it exits 0" exits 0
expect "the other blocks are left as they were" has "${out}" "  present  the vacuum's rules: 192.168.30.20"
echo late-telemetry.example >>"${FILTERS}/tv.txt"
now '{"delay": 60}'
run --rules
expect "one that never comes fails, named with what AdGuard answers" has "${out}" \
  "AdGuard does not refuse the television at 192.168.0.40 probe.late-telemetry.example: NotFilteredNotFound."
expect "and it exits 1" exits 1
now '{"delay": 0}'
run --rules
expect "a block AdGuard holds and has not loaded still fails" exits 1
run --check
expect "as --check says" has "${out}" "FAIL  AdGuard does not refuse the television at 192.168.0.40 probe.late-telemetry.example"
expect "which exits 0, for smoke.sh to read" exits 0

section "4. .env names less than AdGuard holds"
env_is IOT_VACUUM_HOST= TV_HOST= QUEST_HOST= WORK_SUBNET= VM_MEDIA_HOST= ADGUARD_BLOCK=4chan
run --check
expect "--check names a block left over" has "${out}" \
  "FAIL  AdGuard still holds the vacuum's rules, for 192.168.30.20, though IOT_VACUUM_HOST is empty: make reload removes them"
expect "a list left over" has "${out}" "FAIL  AdGuard applies ${LIST}, though ADGUARD_BLOCK does not name tiktok"
expect "a service left over" has "${out}" "(it blocks tiktok, tinder, which it does not name)"
expect "the client left over" has "${out}" "FAIL  AdGuard still holds the persistent client 'Work network'"
run --rules
expect "each is removed" exits 0
expect "its rules" has "${out}" "  removed  the vacuum's rules, now that IOT_VACUUM_HOST is empty"
expect "its list, disabled" has "${out}" "  disabled ${LIST}, as ADGUARD_BLOCK no longer names tiktok"
expect "its client" has "${out}" "  removed  the work network's client, now that WORK_SUBNET is empty"
expect "the operator's own rules are what is left" test "$(kept rules)" = $'! mine\n||mine.example^'
run --rules
expect "and a second run finds none" has "${out}" "  none     the topics' rules: ADGUARD_BLOCK names no topic of a names file"

section "5. what is refused"
env_is TV_HOST=192.168.0.40 ADGUARD_BLOCK=delivery,4chan
now '{"rules": ["! BEGIN selfhost-gateway tv", "! mine", "@@||menulog.com.au^"]}'
run --rules
expect "a block that lost its END mark fails alone" has "${out}" \
  "  FAILED   the television's rules: AdGuard's Custom filtering rules hold 1 BEGIN and 0 END marks of the television's block"
expect "with the rest written" has "$(kept rules)" "||menulog.com.au^"
expect "an exception of the operator's that lifts a topic's name is found" has "${out}" \
  "AdGuard does not refuse the household probe.menulog.com.au"
now '{"rules": [], "refuse": {"/filtering/set_rules": [500, "disk full"]}}'
run --rules
expect "a write AdGuard refuses is said, with its reason" has "${out}" "  FAILED   the television's rules: HTTP 500 disk full"
expect "and it exits 1" exits 1
now '{"refuse": {"/filtering/add_url": [400, "bad list"]}}'
env_is ADGUARD_BLOCK=adult
run --rules
expect "a list AdGuard cannot fetch is said, with its reason" has "${out}" "HTTP 400 bad list"
now '{"refuse": {}, "ids": ["4chan"]}'
env_is ADGUARD_BLOCK=delivery,nosuchservice
run --rules
expect "a word that is nothing AdGuard knows is named" has "${out}" "nosuchservice is no topic of topics.tsv"
expect "and changes no service" test "$(kept ids)" = 4chan
now '{"clients": [{"name": "Someone", "ids": ["192.168.40.0/24"]}]}'
env_is WORK_SUBNET=192.168.40.0/24
run --rules
expect "another client on the work network's range is named" has "${out}" "the persistent client 'Someone' already holds WORK_SUBNET"
now '{"clients": [{"name": "Robot", "ids": ["192.168.30.0/24"], "use_global_settings": false, "filtering_enabled": false}]}'
env_is WORK_SUBNET= IOT_VACUUM_HOST=192.168.30.20
run --rules
expect "a client with filtering off is why no rule reaches the vacuum" has "${out}" "The persistent client 'Robot' has settings of its own"
now '{"clients": []}'
for code in 302 403 429 500; do
  now "{\"login\": ${code}}"
  run --rules
  expect "a login answered ${code} exits 1" exits 1
  expect "and says why" grep -qE "wizard has not been run|refused ADGUARD_USER|refusing logins|HTTP 500" <<<"${out}"
  expect "asking nothing more" asks 0 "^[A-Z]+ /[^l]"
  run --check
  expect "--check says it was refused" says_only "FAIL  AdGuard refused the login with HTTP ${code}"
done
now '{"login": 0, "refuse": {"/filtering/status": [500, "no status"]}}'
run --rules
expect "an AdGuard that cannot be read is written nothing" writes 0
expect "and it exits 1" exits 1
now '{"refuse": {}}'

section "6. the blocklists, and filter_1 held twice"
env_is ADGUARD_BLOCK=delivery,4chan
SOURCE="$(sed -n 's/^DNS_FILTER_SOURCE="\(.*\)"$/\1/p' "${G}/scripts/adguard-filters.sh")"
FIRST="$(sed -n 's/^FILTER_1="\(.*\)"$/\1/p' "${G}/scripts/adguard-filters.sh")"
now "{\"rules\": [], \"filters\": [{\"name\": \"first\", \"url\": \"${FIRST}\", \"enabled\": true}, {\"name\": \"second\", \"url\": \"${SOURCE}\", \"enabled\": true}]}"
run
expect "it exits 0" exits 0
lists="$(grep -cvE '^[[:space:]]*(#|$)' "${FILTERS}/filters.tsv")"
expect "each list is added but filter_1" has "${out}" "$((lists - 1)) added, 1 already present, 1 disabled, 0 failed."
expect "and its copy is disabled" has "${out}" "  disabled second at ${SOURCE}, a second copy of filter_1"
run
expect "a second run adds none" has "${out}" "0 added, ${lists} already present, 0 disabled, 0 failed."

section "7. what the vacuum asked"
stamp() { date -u -d "$1" +%Y-%m-%dT%H:%M:%S.123456789Z; }
entry() { printf '{"client": "%s", "time": "%s", "question": {"name": "%s"}, "reason": "%s", "rules": [{"text": "%s"}]}' "$@"; }
now "{\"pages\": [
  {\"oldest\": \"$(stamp '-2 days')\", \"data\": [$(entry 192.168.30.20 "$(stamp '-1 hour')" api.roborock.com NotFilteredWhiteList -),
    $(entry 192.168.30.21 "$(stamp '-1 hour')" elsewhere.example NotFilteredNotFound -)]},
  {\"oldest\": \"\", \"data\": [$(entry 192.168.30.20 "$(stamp '-3 days')" telemetry.example FilteredBlackList '*$client=192.168.30.20,important'),
    $(entry 192.168.30.20 "$(stamp '-9 days')" old.example NotFilteredNotFound -)]}]}"
run --report
expect "both pages are read, the vacuum's queries alone, and none older than the days" has "${out}" "2 queries for 2 names."
expect "a name refused is apart from those allowed" grep -qE '^ +1  .*refused, its rule +telemetry\.example$' <<<"${out}"
expect "and the log's own limit is said" has "${out}" "AdGuard keeps 1 days of query log, fewer than the 7 asked for."

section "8. what asks AdGuard nothing"
run --print-rules
expect "the rules" has "${out}" '*$client=192.168.30.20,important'
expect "are printed with no request" test -z "${asked}"
run --print-topics
expect "the topics as JSON" python3 -c 'import json, sys; d = json.loads(sys.argv[1]); assert d["topics"] == ["delivery"] and d["others"] == ["4chan"] and "||menulog.com.au^" in d["rules"]' "${out}"
expect "with no request" test -z "${asked}"
echo Not_A_Host >>"${FILTERS}/vacuum.txt"
run --rules
expect "a names file it cannot take is named" has "${out}" "config/static/adguard/vacuum.txt: line"
expect "before anything is asked" test -z "${asked}"
finish
