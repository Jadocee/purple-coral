#!/usr/bin/env bash
# gateway/scripts/wg-record.py, which holds WG_HOST's A record DNS-only with
# the DDNS updater's token, against a stand-in for Cloudflare's API on a
# loopback port. The stand-in holds two zones, one inside the other, and
# refuses a token it does not know. Proved: a proxied record and its duplicate
# set DNS-only in the zone nearest the name with nothing else touched, a second
# run that writes nothing, records read across pages, a name with no record
# yet, an empty token that sends nothing and the token in a header alone,
# never printed. Each refusal is proved too: a CNAME holding the name, a token
# refused, a redirect never followed, an answer of 429 or 500, an API in clear
# off this host and an API out of reach.
# Each case states what it expects, and the run exits 1 if any does not hold.
# Run it when the tool or the API it speaks changes (the estate's AGENTS.md).
#
#   tests/wg-record.sh   needs python3, and nothing else
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 -I - "${ROOT}" <<'PY'
import http.server
import json
import pathlib
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import urllib.parse
import uuid

REPO = pathlib.Path(sys.argv[1])
TOOL = REPO / "gateway/scripts/wg-record.py"
TOKEN = "ddns-" + secrets.token_hex(20)
HOST = "wg.home.example.test"
OUTER, INNER = uuid.uuid4().hex, uuid.uuid4().hex


class State:
    mode = None
    requests = []
    zones = {}


state = State()


def reset(records):
    state.zones = {
        OUTER: {"name": "example.test", "records": [
            {"id": uuid.uuid4().hex, "name": HOST, "type": "A", "content": "198.51.100.7", "proxied": True}]},
        INNER: {"name": "home.example.test", "records": records},
    }
    state.requests.clear()


def refused(code, number, text):
    return code, {"success": False, "errors": [{"code": number, "message": text}], "result": None}


def page(items, query):
    n, size = int(query.get("page", 1)), int(query.get("per_page", 20))
    chunk = items[(n - 1) * size:n * size]
    pages = max(1, -(-len(items) // size))
    return 200, {"success": True, "errors": [], "result": chunk,
                 "result_info": {"page": n, "per_page": size, "total_pages": pages, "count": len(chunk)}}


def route(method, path, query, body):
    parts = path.split("/")[3:]
    if method == "GET" and parts == ["zones"]:
        return page([{"id": k, "name": v["name"], "status": "active"} for k, v in state.zones.items()], query)
    if len(parts) >= 3 and parts[0] == "zones" and parts[1] in state.zones and parts[2] == "dns_records":
        zone = state.zones[parts[1]]
        if method == "GET" and len(parts) == 3:
            return page([r for r in zone["records"] if r["type"] == query.get("type", r["type"])], query)
        if method == "PATCH" and len(parts) == 4:
            for r in zone["records"]:
                if r["id"] == parts[3]:
                    r.update(body or {})
                    return 200, {"success": True, "errors": [], "result": r}
            return refused(404, 81044, "Record does not exist.")
    return refused(404, 7003, "No route for that URI")


class Standin(http.server.BaseHTTPRequestHandler):
    def answer(self, method):
        parts = urllib.parse.urlsplit(self.path)
        size = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(size) if size else b""
        body = json.loads(raw) if raw else None
        query = dict(urllib.parse.parse_qsl(parts.query))
        state.requests.append({"method": method, "path": parts.path, "query": query, "body": body,
                               "auth": self.headers.get("Authorization")})
        if parts.path == "/elsewhere":
            code, payload = 200, {"success": True, "result": []}
        elif state.mode == "redirect":
            self.send_response(302)
            self.send_header("Location", "http://127.0.0.1:%d/elsewhere" % self.server.server_address[1])
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        elif state.mode in (429, 500):
            code, payload = refused(state.mode, 10013, "Forced by the test")
        elif self.headers.get("Authorization") != "Bearer " + TOKEN:
            code, payload = refused(403, 10000, "Authentication error")
        else:
            code, payload = route(method, parts.path, query, body)
        data = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.answer("GET")

    def do_PATCH(self):
        self.answer("PATCH")

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Standin)
threading.Thread(target=server.serve_forever, daemon=True).start()
API = "http://127.0.0.1:%d/client/v4" % server.server_address[1]
work = pathlib.Path(tempfile.mkdtemp(prefix="wg-record."))
failures = []


class Run:
    def __init__(self, done):
        self.code, self.said, self.why = done.returncode, done.stdout, done.stderr


def check(what, ok_):
    print(("PASS  " if ok_ else "FAIL  ") + what)
    if not ok_:
        failures.append(what)


def run(token=TOKEN, host=HOST + ".", api=None):
    env = work / ".env"
    env.write_text("WG_HOST=%s\nCF_DDNS_API_TOKEN=%s\nCF_DNS_API_TOKEN=other\n" % (host, token))
    done = subprocess.run([sys.executable, "-I", "-B", str(TOOL), str(env)], capture_output=True, text=True,
                          env={"PATH": "/usr/bin:/bin", "CLOUDFLARE_API": api or API}, timeout=60)
    r = Run(done)
    print("      | " + (r.said + r.why).strip().replace("\n", "\n      | "))
    return r


def record(zone, n):
    return state.zones[zone]["records"][n]


print("== 1. a proxied record and its duplicate, in the zone nearest the name")
others = [{"id": uuid.uuid4().hex, "name": "host%d.home.example.test" % i, "type": "A",
           "content": "192.0.2.%d" % (i + 10), "proxied": True} for i in range(150)]
reset([{"id": uuid.uuid4().hex, "name": HOST, "type": "A", "content": "203.0.113.9", "proxied": True},
       {"id": uuid.uuid4().hex, "name": HOST, "type": "AAAA", "content": "2001:db8::9", "proxied": True}]
      + others + [{"id": uuid.uuid4().hex, "name": HOST.upper(), "type": "A", "content": "203.0.113.9",
                   "proxied": True}])
r = run()
check("exit 0, saying the record was proxied and is DNS-only now",
      r.code == 0 and "was proxied" in r.said and "It is DNS-only now." in r.said)
check("... both A records named WG_HOST set DNS-only, the name read in any case",
      record(INNER, 0)["proxied"] is False and record(INNER, -1)["proxied"] is False)
check("... nothing else changed: the AAAA record, the zone's other A records and the outer zone's record",
      record(INNER, 1)["proxied"] is True and all(o["proxied"] is True for o in others)
      and record(OUTER, 0)["proxied"] is True)
check("... each write proxied false and nothing more",
      [q["body"] for q in state.requests if q["method"] == "PATCH"] == [{"proxied": False}] * 2)
check("... the records read across pages",
      any(q["query"].get("page") == "2" for q in state.requests if q["path"].endswith("/dns_records")))
check("... the token in the header alone, never in a URL or the output",
      all(q["auth"] == "Bearer " + TOKEN for q in state.requests)
      and not any(TOKEN in json.dumps(q["query"]) + q["path"] for q in state.requests)
      and TOKEN not in r.said + r.why)

print("\n== 2. run again")
state.requests.clear()
r = run()
check("exit 0, saying both are DNS-only, with nothing written",
      r.code == 0 and "2 A records are DNS-only." in r.said
      and not any(q["method"] == "PATCH" for q in state.requests))

print("\n== 3. one record, DNS-only already")
reset([{"id": uuid.uuid4().hex, "name": HOST, "type": "A", "content": "203.0.113.9", "proxied": False}])
r = run()
check("exit 0, saying it is DNS-only", r.code == 0 and "%s's A record is DNS-only." % HOST in r.said)

print("\n== 4. no record yet")
reset([])
r = run()
check("exit 0, saying the updater makes it DNS-only",
      r.code == 0 and "has no A record yet" in r.said and not any(q["method"] == "PATCH" for q in state.requests))

print("\n== 5. no token")
state.requests.clear()
r = run(token="")
check("exit 0, the record left to the operator, nothing sent",
      r.code == 0 and "the grey cloud" in r.said and not state.requests)

print("\n== 6. refusals")
reset([{"id": uuid.uuid4().hex, "name": HOST, "type": "CNAME", "content": "dynamic.example.test", "proxied": True}])
r = run()
check("a CNAME at the name exits 1, naming its target and what to delete, nothing written",
      r.code == 1 and "%s is a CNAME to dynamic.example.test" % HOST in r.why and "Delete the CNAME" in r.why
      and not any(q["method"] == "PATCH" for q in state.requests))
reset([{"id": uuid.uuid4().hex, "name": HOST, "type": "A", "content": "203.0.113.9", "proxied": True}])
other = "ddns-" + secrets.token_hex(20)
r = run(token=other)
check("a token Cloudflare refuses exits 1, naming what it needs, never printing it",
      r.code == 1 and "Zone:DNS:Edit and Zone:Zone:Read" in r.why and other not in r.said + r.why
      and record(INNER, 0)["proxied"] is True)
r = run(host="wg.elsewhere.test")
check("a name in no zone the token reads exits 1", r.code == 1 and "reads no zone that holds" in r.why)
r = run(host="")
check("WG_HOST empty exits 1", r.code == 1 and "WG_HOST is empty" in r.why)
for mode in (429, 500):
    state.mode = mode
    r = run()
    check("an answer of %d exits 2, nothing written" % mode, r.code == 2 and record(INNER, 0)["proxied"] is True)
state.mode = "redirect"
state.requests.clear()
r = run()
check("a redirect is refused and never followed",
      r.code == 1 and not any(q["path"] == "/elsewhere" for q in state.requests))
state.mode = None
state.requests.clear()
r = run(api="http://192.0.2.1/client/v4")
check("an API in clear off this host exits 1, nothing sent", r.code == 1 and "in clear" in r.why and not state.requests)
probe = socket.socket()
probe.bind(("127.0.0.1", 0))
closed = probe.getsockname()[1]
probe.close()
r = run(api="http://127.0.0.1:%d/client/v4" % closed)
check("Cloudflare out of reach exits 2", r.code == 2 and "did not answer" in r.why)

server.shutdown()
print()
if failures:
    print("%d case(s) failed:" % len(failures))
    for f in failures:
        print("  - " + f)
    sys.exit(1)
print("All cases held.")
PY
