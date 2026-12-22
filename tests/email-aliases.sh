#!/usr/bin/env bash
# tools/email-aliases.py, which keeps the household's email aliases on
# Cloudflare Email Routing, against a stand-in for Cloudflare's API on a
# loopback port. The stand-in holds what the API holds and refuses what it
# refuses: a forward to a destination not yet verified, a rule without exactly
# one matcher and a token it does not know. Proved: a first setup that starts
# routing and asks for the destination's link, a second once it is verified
# that sets the catch-all and the gateway's own addresses, a third that writes
# nothing, each catch-all, aliases made, burnt and put back, the list, smoke's
# check naming no alias and no mailbox, rules read across pages, the token in
# a header alone and never printed, and each refusal before anything is sent.
# Each case states what it expects, and the run exits 1 if any does not hold.
# Run it when the tool or the API it speaks changes (the estate's AGENTS.md).
#
#   tests/email-aliases.sh   needs python3, and nothing else
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 -I - "${ROOT}" <<'PY'
import http.server
import json
import os
import pathlib
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import urllib.parse
import uuid

REPO = pathlib.Path(sys.argv[1])
TOOL = REPO / "tools/email-aliases.py"
ZONE, ACCOUNT = uuid.uuid4().hex, uuid.uuid4().hex
DOMAIN, DEST = "fixture.test", "household@mailbox.test"
TOKEN = secrets.token_urlsafe(30)[:40]
LETTERS = set("abcdefghjkmnpqrstuvwxyz23456789")


class State:
    def reset(self, settings=None, verified=False, mode=None, starts_as="ready"):
        self.settings, self.starts_as = settings, starts_as
        self.rules = []
        self.catch_all = {"id": uuid.uuid4().hex, "enabled": False, "actions": [{"type": "drop"}],
                          "matchers": [{"type": "all"}], "name": ""}
        self.addresses = [{"id": uuid.uuid4().hex, "email": "someone@elsewhere.test", "verified": "2026-01-02T02:20:00Z"}]
        if verified:
            self.addresses.append({"id": uuid.uuid4().hex, "email": DEST, "verified": "2026-01-02T02:20:00Z"})
        self.requests, self.mode, self.no_catch_all = [], mode, False


state = State()
state.reset()


def ok(result, info=None):
    body = {"success": True, "errors": [], "messages": [], "result": result}
    if info is not None:
        body["result_info"] = info
    return 200, body


def refused(code, number, message):
    return code, {"success": False, "errors": [{"code": number, "message": message}], "messages": [], "result": None}


def paged(items, query):
    per, page = int(query.get("per_page", 20)), int(query.get("page", 1))
    chunk = items[(page - 1) * per:page * per]
    return ok(chunk, {"count": len(chunk), "page": page, "per_page": per, "total_count": len(items),
                      "total_pages": max(1, -(-len(items) // per))})


def verified(email):
    return any(a["email"] == email and a["verified"] for a in state.addresses)


def held(body, catch_all=False):
    if not isinstance(body, dict) or not isinstance(body.get("actions"), list) or not body["actions"]:
        return refused(422, 2007, "Invalid Input")
    matchers = body.get("matchers")
    if not isinstance(matchers, list) or len(matchers) != 1:
        return refused(422, 2007, "Invalid Input: creating or updating a rule requires exactly one matcher")
    action = body["actions"][0]
    if action.get("type") not in ("drop", "forward", "worker"):
        return refused(422, 2007, "Invalid Input")
    if action.get("type") == "forward":
        values = action.get("value") or []
        if len(values) != 1:
            return refused(422, 2007, "Invalid Input. Forward actions must contain exactly one destination address.")
        if not verified(values[0]):
            return refused(400, 2054, "Destination address is not verified")
    m = matchers[0]
    if catch_all and m != {"type": "all"}:
        return refused(422, 2007, "Invalid Input")
    if not catch_all and (m.get("type") != "literal" or m.get("field") != "to" or not m.get("value")):
        return refused(422, 2007, "Invalid Input")
    return None


def route(method, path, query, body):
    z = "/client/v4/zones/%s/email/routing" % ZONE
    a = "/client/v4/accounts/%s/email/routing/addresses" % ACCOUNT
    if method == "GET" and path == "/client/v4/zones":
        zones = [{"id": ZONE, "name": DOMAIN, "account": {"id": ACCOUNT, "name": "household"}}]
        return paged([zone for zone in zones if zone["name"] == query.get("name")], query)
    if path == z and method == "GET":
        return ok(state.settings) if state.settings is not None else refused(404, 1000, "Not found")
    if path == z and method == "PATCH":
        state.settings["support_subaddress"] = bool(body.get("support_subaddress"))
        return ok(state.settings)
    if path == z + "/dns" and method == "POST":
        state.settings = {"id": uuid.uuid4().hex, "enabled": True, "name": body.get("name"), "status": state.starts_as,
                          "skip_wizard": True, "support_subaddress": False}
        return ok(state.settings)
    if path == z + "/rules/catch_all":
        if method == "GET":
            return refused(404, 1000, "Not found") if state.no_catch_all else ok(state.catch_all)
        if method == "PUT":
            fault = held(body, True)
            if fault:
                return fault
            state.catch_all.update(body)
            state.no_catch_all = False
            return ok(state.catch_all)
    if path == z + "/rules":
        if method == "GET":
            return paged(state.rules + [dict(state.catch_all)], query)
        if method == "POST":
            fault = held(body)
            if fault:
                return fault
            rule = dict(body, id=uuid.uuid4().hex, source="api")
            state.rules.append(rule)
            return ok(rule)
    hit = re.fullmatch(re.escape(z) + r"/rules/([0-9a-f]{32})", path)
    if hit and method == "PUT":
        fault = held(body)
        if fault:
            return fault
        for rule in state.rules:
            if rule["id"] == hit.group(1):
                rule.clear()
                rule.update(body, id=hit.group(1), source="api")
                return ok(rule)
        return refused(404, 1000, "Not found")
    if path == a and method == "GET":
        want = query.get("verified", "true") == "true"
        return paged([x for x in state.addresses if bool(x["verified"]) == want], query)
    if path == a and method == "POST":
        item = {"id": uuid.uuid4().hex, "email": body["email"], "verified": None}
        state.addresses.append(item)
        return ok(item)
    return refused(404, 7003, "No route for that URI")


class Standin(http.server.BaseHTTPRequestHandler):
    def answer(self, method):
        parts = urllib.parse.urlsplit(self.path)
        size = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(size) if size else b""
        body = json.loads(raw) if raw else None
        query = dict(urllib.parse.parse_qsl(parts.query))
        state.requests.append({"method": method, "path": parts.path, "query": query, "body": body,
                               "auth": self.headers.get("Authorization"), "url": self.path})
        if parts.path == "/elsewhere":
            code, payload = 200, {"success": True, "result": []}
        elif state.mode == "redirect":
            self.send_response(302)
            self.send_header("Location", "http://127.0.0.1:%d/elsewhere" % self.server.server_address[1])
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        elif state.mode in (403, 429, 500):
            code, payload = refused(state.mode, 10000 if state.mode == 403 else 10013, "Forced by the test")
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

    def do_POST(self):
        self.answer("POST")

    def do_PUT(self):
        self.answer("PUT")

    def do_PATCH(self):
        self.answer("PATCH")

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Standin)
threading.Thread(target=server.serve_forever, daemon=True).start()
API = "http://127.0.0.1:%d/client/v4" % server.server_address[1]
failures = []
work = pathlib.Path(tempfile.mkdtemp(prefix="email-aliases."))


def check(what, ok_):
    print(("ok    " if ok_ else "FAIL  ") + what)
    if not ok_:
        failures.append(what)


def envfile(**over):
    values = {"DOMAIN": "home." + DOMAIN, "ACME_EMAIL": "admin@" + DOMAIN, "SECURITY_CONTACT": "mailto:security@" + DOMAIN,
              "EMAIL_ALIAS_DOMAIN": DOMAIN, "EMAIL_FORWARD_TO": DEST, "EMAIL_CATCH_ALL": "forward",
              "CF_EMAIL_API_TOKEN": TOKEN}
    values.update(over)
    path = work / "gateway.env"
    path.write_text("".join("%s=%s\n" % kv for kv in values.items()))
    path.chmod(0o600)
    return path


def flat(text):
    return " ".join(text.split())


class Run:
    def __init__(self, r):
        self.code, self.out, self.err = r.returncode, r.stdout, r.stderr
        self.text = r.stdout + r.stderr
        self.said, self.why = flat(r.stdout), flat(r.stderr)


def run(*args, api=None, **over):
    path = envfile(**over)
    full = dict(os.environ, CLOUDFLARE_API=api or API,
                NO_PROXY="127.0.0.1," + os.environ.get("NO_PROXY", ""),
                no_proxy="127.0.0.1," + os.environ.get("no_proxy", ""))
    r = Run(subprocess.run([sys.executable, "-I", "-B", str(TOOL), str(path)] + list(args),
                           env=full, capture_output=True, text=True, timeout=60))
    check("the token is not in the output of %s" % " ".join(args), TOKEN not in r.text)
    return r


def writes():
    return [r for r in state.requests if r["method"] != "GET"]


def rule_for(address):
    hits = [r for r in state.rules if r["matchers"][0].get("value") == address]
    return hits[0] if len(hits) == 1 else None


def forwards(rule):
    return rule is not None and rule["enabled"] and rule["actions"] == [{"type": "forward", "value": [DEST]}]


def drops(rule):
    return rule is not None and rule["enabled"] and rule["actions"] == [{"type": "drop"}]


# --- off, and refused before anything is sent -------------------------------
state.reset()
r = run("setup", EMAIL_ALIAS_DOMAIN="")
check("setup with EMAIL_ALIAS_DOMAIN empty exits 0, says so and sends nothing",
      r.code == 0 and "no email aliases" in r.out and not state.requests)
r = run("check", EMAIL_ALIAS_DOMAIN="")
check("check with EMAIL_ALIAS_DOMAIN empty exits 0 and prints nothing", r.code == 0 and not r.out.strip())
r = run("list", EMAIL_ALIAS_DOMAIN="")
check("list with EMAIL_ALIAS_DOMAIN empty exits 1 and names the keys to set",
      r.code == 1 and "CF_EMAIL_API_TOKEN" in r.why and not state.requests)
for label, over in (("a domain that is no domain", {"EMAIL_ALIAS_DOMAIN": "not a domain"}),
                    ("EMAIL_FORWARD_TO at the aliases' domain", {"EMAIL_FORWARD_TO": "me@" + DOMAIN}),
                    ("EMAIL_FORWARD_TO under the aliases' domain", {"EMAIL_FORWARD_TO": "me@in." + DOMAIN}),
                    ("EMAIL_FORWARD_TO that is two addresses", {"EMAIL_FORWARD_TO": DEST + "," + DEST}),
                    ("a catch-all that is none of the three", {"EMAIL_CATCH_ALL": "bounce"}),
                    ("an empty catch-all", {"EMAIL_CATCH_ALL": ""}),
                    ("an empty token", {"CF_EMAIL_API_TOKEN": ""}),
                    ("a token with a space in it", {"CF_EMAIL_API_TOKEN": TOKEN[:20] + " " + TOKEN[20:]})):
    state.reset()
    r = run("setup", **over)
    check("setup refuses %s with exit 1, sending nothing" % label, r.code == 1 and not state.requests)
state.reset()
r = run("setup", api="http://192.0.2.1:9/client/v4")
check("an API base neither https nor this host is refused before the token leaves", r.code == 1 and "in clear" in r.why)

# --- the first setup: routing off, no destination ---------------------------
state.reset(settings=None)
r = run("setup")
check("first setup exits 0", r.code == 0)
check("it started Email Routing on the zone, naming the domain",
      any(q["method"] == "POST" and q["path"].endswith("/email/routing/dns") and q["body"] == {"name": DOMAIN}
          for q in state.requests))
check("it turned subaddressing on", state.settings and state.settings["support_subaddress"] is True)
check("it made EMAIL_FORWARD_TO a destination, unverified, and said a link was sent",
      [x["email"] for x in state.addresses].count(DEST) == 1 and "link" in r.out)
check("it set no catch-all and no rule while the destination waits",
      state.catch_all["enabled"] is False and not state.rules)
check("every request carried the token as a bearer header and nowhere else",
      all(q["auth"] == "Bearer " + TOKEN and TOKEN not in q["url"] for q in state.requests))
r = run("check")
pairs = [line.split("\t", 1) for line in r.out.splitlines() if "\t" in line]
check("check while unverified fails the destination and the catch-all, and exits 0",
      r.code == 0 and ["bad", "EMAIL_FORWARD_TO has not opened Cloudflare's link, so no alias forwards: make email says how"] in pairs
      and any(k == "bad" and t.startswith("every address without an alias is refused") for k, t in pairs)
      and ["bad", "SECURITY_CONTACT, security.txt's contact, has no alias, so its mail is refused: make email makes one"] in pairs)
r = run("add", "shop")
check("add refuses while the destination is unverified", r.code == 1 and "verified destination" in r.why)

# --- the second setup: verified ---------------------------------------------
for item in state.addresses:
    item["verified"] = "2026-12-22T00:00:00Z"
state.requests.clear()
r = run("setup")
check("second setup exits 0", r.code == 0)
check("the catch-all forwards to EMAIL_FORWARD_TO", forwards(state.catch_all))
check("security.txt's contact and ACME_EMAIL forward, each by its own rule",
      forwards(rule_for("security@" + DOMAIN)) and forwards(rule_for("admin@" + DOMAIN)))
check("it reports 2 aliases forwarding and the catch-all", "2 aliases forward to EMAIL_FORWARD_TO" in r.said and
      "every other address is forwarded" in r.said)
state.requests.clear()
r = run("setup")
check("a third setup changes nothing", r.code == 0 and not writes())

# --- aliases ----------------------------------------------------------------
state.requests.clear()
r = run("add", "Shop", "the shop")
shop = rule_for("shop@" + DOMAIN)
check("add makes shop@ forwarding, its note as the rule's name, and prints the address last",
      r.code == 0 and forwards(shop) and shop["name"] == "the shop" and r.out.splitlines()[-1] == "shop@" + DOMAIN)
state.requests.clear()
r = run("add", "shop")
check("adding it again writes nothing", r.code == 0 and "already forwards" in r.said and not writes())
r = run("add")
made = r.out.splitlines()[-1] if r.out else ""
local = made.split("@")[0]
check("add with no name makes a random ten-letter alias that forwards",
      r.code == 0 and made.endswith("@" + DOMAIN) and len(local) == 10 and set(local) <= LETTERS and forwards(rule_for(made)))
r = run("burn", "shop@" + DOMAIN)
check("burn turns shop@ into a rule that drops, keeping its note",
      r.code == 0 and drops(rule_for("shop@" + DOMAIN)) and rule_for("shop@" + DOMAIN)["name"] == "the shop")
state.requests.clear()
r = run("burn", "shop")
check("burning it again writes nothing", r.code == 0 and "already burnt" in r.said and not writes())
r = run("add", "shop")
check("add puts a burnt alias back", r.code == 0 and forwards(rule_for("shop@" + DOMAIN)) and "again" in r.said)
r = run("burn", "leaked")
check("burning a name never made adds a rule that drops it, so the catch-all cannot forward it",
      r.code == 0 and drops(rule_for("leaked@" + DOMAIN)))
state.requests.clear()
for label, name in (("security.txt's contact", "security"), ("ACME_EMAIL", "admin@" + DOMAIN)):
    r = run("burn", name)
    check("burn refuses %s" % label, r.code == 1 and "another address" in r.why)
for label, name in (("upper case and a space", "Bad Name"), ("two dots", "a..b"), ("a leading dot", ".a"),
                    ("another domain", "x@other.test"), ("a name over 64 characters", "a" * 65)):
    r = run("add", name)
    check("add refuses %s" % label, r.code == 1)
check("nothing refused was written", not writes())
state.rules.append({"id": uuid.uuid4().hex, "enabled": True, "name": "by hand", "priority": 0, "source": "api",
                    "actions": [{"type": "forward", "value": ["someone@elsewhere.test"]}],
                    "matchers": [{"type": "literal", "field": "to", "value": "other@" + DOMAIN}]})
r = run("add", "other")
check("add leaves an alias forwarding to another mailbox as it is, naming MOVE=1",
      r.code == 1 and "make email MOVE=1" in r.why and not writes())

# --- the list and smoke's check ---------------------------------------------
r = run("list")
check("list shows each alias, its state and its note",
      r.code == 0 and re.search(r"shop@fixture\.test\s+forwards\s+the shop", r.out) and
      re.search(r"leaked@fixture\.test\s+burnt", r.out) and
      re.search(r"other@fixture\.test\s+forwards to someone@elsewhere\.test", r.out) and
      re.search(r"security@fixture\.test\s+forwards\s+security\.txt's contact", r.out))
r = run("check")
pairs = [line.split("\t", 1) for line in r.out.splitlines()]
check("check passes routing, the destination, the catch-all and both of the gateway's addresses",
      r.code == 0 and [k for k, _ in pairs].count("pass") == 6 and not any(k == "bad" for k, _ in pairs))
check("check names no alias and no mailbox",
      not any(x in r.out for x in (DEST, "shop@", "security@", "admin@", "leaked@", "other@", made)))
state.catch_all.update(actions=[{"type": "drop"}])
r = run("check")
check("check fails a catch-all that differs from EMAIL_CATCH_ALL", any(
    line.startswith("bad\tevery address without an alias is dropped") for line in r.out.splitlines()))
r = run("setup")
check("setup puts the catch-all back", r.code == 0 and forwards(state.catch_all))
rule_for("security@" + DOMAIN)["actions"] = [{"type": "drop"}]
r = run("setup")
check("setup fails a burnt security.txt contact, saying how to put it back",
      r.code == 1 and "make alias NAME=security puts it back" in r.why)
r = run("check")
check("check fails it too", "bad\tSECURITY_CONTACT, security.txt's contact, has an alias that is burnt" in r.out)
run("add", "security")

# --- a new mailbox ----------------------------------------------------------
NEW = "new@mailbox.test"
state.addresses.append({"id": uuid.uuid4().hex, "email": NEW, "verified": "2026-12-22T00:00:00Z"})
r = run("setup", EMAIL_FORWARD_TO=NEW)
check("a new mailbox takes the catch-all and leaves the aliases, saying how to move them",
      r.code == 0 and state.catch_all["actions"] == [{"type": "forward", "value": [NEW]}] and
      forwards(rule_for("shop@" + DOMAIN)) and "make email MOVE=1 points them all at it" in r.said)
r = run("check", EMAIL_FORWARD_TO=NEW)
check("check notes the five aliases on another mailbox",
      "note\t5 aliases forward to another mailbox than EMAIL_FORWARD_TO: make email MOVE=1 points them all at it" in r.out)
r = run("setup", "--move", EMAIL_FORWARD_TO=NEW)
moved = [rule_for(a + "@" + DOMAIN) for a in ("admin", "security", "shop", "other")] + [rule_for(made)]
check("setup --move points all five at the new mailbox, and the burnt alias stays burnt",
      r.code == 0 and all(m["actions"] == [{"type": "forward", "value": [NEW]}] for m in moved) and
      drops(rule_for("leaked@" + DOMAIN)) and "5 aliases forwarded to another mailbox" in r.said)
state.requests.clear()
r = run("setup", "--move", EMAIL_FORWARD_TO=NEW)
check("a second setup --move writes nothing", r.code == 0 and not writes())
r = run("setup", "--move")
check("setup --move takes them all back", r.code == 0 and all(forwards(rule_for(a + "@" + DOMAIN)) for a in ("admin", "shop", "other")))
r = run("setup", "--force")
check("setup refuses any other option", r.code == 1 and "usage" in r.err)

# --- each catch-all ---------------------------------------------------------
state.requests.clear()
r = run("setup", EMAIL_CATCH_ALL="drop")
check("drop sets a catch-all that drops", r.code == 0 and state.catch_all["enabled"] is True and
      state.catch_all["actions"] == [{"type": "drop"}])
r = run("setup", EMAIL_CATCH_ALL="reject")
check("reject turns the catch-all off, so Cloudflare refuses the address", r.code == 0 and state.catch_all["enabled"] is False)
r = run("check", EMAIL_CATCH_ALL="reject")
check("check passes reject as it stands", "pass\tevery address without an alias is refused" in r.out)
check("burnt aliases stayed burnt through every catch-all", drops(rule_for("leaked@" + DOMAIN)))
state.reset(settings=None, verified=False)
r = run("setup", EMAIL_CATCH_ALL="drop")
check("drop is set even while the destination waits, since it forwards nowhere",
      r.code == 0 and state.catch_all["enabled"] is True and state.catch_all["actions"] == [{"type": "drop"}])

# --- a status that is not ready ----------------------------------------------
state.reset(settings=None, verified=True, starts_as="unconfigured")
r = run("setup")
check("a status not ready just after routing starts is said, and setup goes on",
      r.code == 0 and "make email again in a few minutes" in r.said and forwards(state.catch_all))
r = run("setup")
check("the same status on a later run fails setup", r.code == 1 and "as unconfigured" in r.why)
r = run("check")
check("check fails it", "bad\tCloudflare reports Email Routing on fixture.test as unconfigured" in r.out)

# --- a mailbox the account spells with capitals --------------------------------
state.reset(settings={"enabled": True, "status": "ready", "support_subaddress": True})
SPELT = "Household@Mailbox.test"
state.addresses.append({"id": uuid.uuid4().hex, "email": SPELT, "verified": "2026-12-22T00:00:00Z"})
r = run("setup")
check("a mailbox the account spells with capitals is found, and the catch-all names it as the account does",
      r.code == 0 and state.catch_all["actions"] == [{"type": "forward", "value": [SPELT]}] and
      [x["email"] for x in state.addresses].count(SPELT) == 1 and DEST not in [x["email"] for x in state.addresses])
r = run("add", "cased")
check("an alias made for it names it as the account does",
      r.code == 0 and rule_for("cased@" + DOMAIN)["actions"] == [{"type": "forward", "value": [SPELT]}])
r = run("check")
check("check passes it as the one mailbox", "pass\tEMAIL_FORWARD_TO is a verified destination" in r.out and
      "another mailbox" not in r.out)

# --- a catch-all Cloudflare has never held -------------------------------------
state.reset(settings={"enabled": True, "status": "ready", "support_subaddress": True}, verified=True)
state.no_catch_all = True
r = run("check")
check("check reads a catch-all answered 404 as refusing", r.code == 0 and
      "bad\tevery address without an alias is refused, where EMAIL_CATCH_ALL says forwarded" in r.out)
r = run("setup")
check("setup sets a catch-all answered 404", r.code == 0 and not state.no_catch_all and forwards(state.catch_all))

# --- pages, failures and redirects ------------------------------------------
state.reset(settings={"enabled": True, "status": "ready", "support_subaddress": True}, verified=True)
for n in range(120):
    state.rules.append({"id": uuid.uuid4().hex, "enabled": True, "name": "", "priority": 0, "source": "api",
                        "actions": [{"type": "forward", "value": [DEST]}],
                        "matchers": [{"type": "literal", "field": "to", "value": "a%03d@%s" % (n, DOMAIN)}]})
state.rules.append({"id": uuid.uuid4().hex, "enabled": True, "name": "", "priority": 0, "source": "api",
                    "actions": [{"type": "forward", "value": [DEST]}],
                    "matchers": [{"type": "literal", "field": "to", "value": "x@sub." + DOMAIN}]})
r = run("list")
check("list reads the rules across three pages and leaves out another domain's",
      r.code == 0 and "a119@" + DOMAIN in r.out and "x@sub." not in r.out and "120 forward" in r.out)
pages = [q["query"] for q in state.requests if q["path"].endswith("/rules")]
check("it asked for pages 1 to 3, 50 rules to a page",
      {q.get("page") for q in pages} == {"1", "2", "3"} and {q.get("per_page") for q in pages} == {"50"})
r = run("setup", CF_EMAIL_API_TOKEN="A" * 40)
check("a token Cloudflare refuses exits 1, naming the permissions it needs",
      r.code == 1 and "Email Routing Rules" in r.why and "Zone Settings" in r.why)
for mode, code in ((403, 1), (429, 2), (500, 2)):
    state.mode = mode
    r = run("check")
    check("an answer of %d exits %d" % (mode, code), r.code == code)
state.mode = "redirect"
state.requests.clear()
r = run("setup")
check("a redirect is refused and never followed",
      r.code == 1 and not any(q["path"] == "/elsewhere" for q in state.requests))
state.mode = None
probe = socket.socket()
probe.bind(("127.0.0.1", 0))
closed = probe.getsockname()[1]
probe.close()
r = run("check", api="http://127.0.0.1:%d/client/v4" % closed)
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
