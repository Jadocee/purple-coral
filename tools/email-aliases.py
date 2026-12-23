"""The household's email aliases on Cloudflare Email Routing: addresses at
EMAIL_ALIAS_DOMAIN that forward to EMAIL_FORWARD_TO, one for each service,
each burnt once it leaks (gateway/docs/decisions.md, Email aliases forward
through Cloudflare Email Routing). And, while EMAIL_SEND_FROM is set, the
domain's Email Sending, which Authentik's password recovery mails through
(gateway/docs/decisions.md, Password recovery by email through Cloudflare).

  email-aliases.py ENV setup [--move] [--members FILE]
                                      Email Routing on for the domain, with
                                      subaddressing, EMAIL_FORWARD_TO a
                                      destination, the catch-all as
                                      EMAIL_CATCH_ALL says and an alias for
                                      each of the gateway's own addresses
                                      there. --move points every alias that
                                      forwards to another mailbox at
                                      EMAIL_FORWARD_TO. While EMAIL_SEND_FROM
                                      is set, Email Sending on for the
                                      domain with no copy of what it sends
                                      kept, and each address FILE lists, one
                                      a line, a destination
  email-aliases.py ENV list           every alias at the domain, and what
                                      becomes of an address with none
  email-aliases.py ENV add [NAME] [NOTE]
                                      NAME, or a random name, forwarding to
                                      EMAIL_FORWARD_TO: made, or put back if
                                      burnt
  email-aliases.py ENV burn NAME      NAME's mail dropped from now on,
                                      whatever the catch-all does
  email-aliases.py ENV check [--members FILE]
                                      what make smoke reports, a line each,
                                      naming no alias and no mailbox

A burnt alias keeps a rule that drops its mail, so a catch-all changed later
never brings it back. Exits 0 when done, or when EMAIL_ALIAS_DOMAIN is empty
for setup and check. Exits 1 when .env, a token or Cloudflare's answer will
not do, and 2 when Cloudflare could not be reached or could not answer. Each
token travels in a header alone, never in an argument or the output, and no
address FILE lists is ever printed. A FILE of a lone dash is the standard
input.
Standard library only.
"""
import http.client
import json
import os
import re
import secrets
import sys
import textwrap
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from envfile import load

API = "https://api.cloudflare.com/client/v4"
LOOPBACK = ("127.0.0.1", "localhost", "::1")
POLICIES = {"forward": "forwarded to EMAIL_FORWARD_TO", "drop": "dropped", "reject": "refused"}
RULES = 200
CROWDED = 180
PAGE = 50
SENDING_PAGE = 20
MEMBERS = 500
LONGEST = 90
HOST = r"(?=.{4,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?"
DOMAIN = re.compile(HOST)
MAILBOX = re.compile(r"[a-z0-9.!#$%&'*+/=?^_`{|}~-]{1,64}@(" + HOST + ")")
LOCAL = re.compile(r"[a-z0-9](?:[a-z0-9._+-]{0,62}[a-z0-9])?")
TOKEN = re.compile(r"[\x21-\x7e]{20,256}")
LETTERS = "abcdefghjkmnpqrstuvwxyz23456789"
WRAP = [True]


class Unfollowed(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


OPENER = urllib.request.build_opener(Unfollowed)


def say(text, out=sys.stdout):
    if not WRAP[0]:
        print(text, file=out)
        return
    print(textwrap.fill(text, width=76, initial_indent="    ", subsequent_indent="    ",
                        break_long_words=False, break_on_hyphens=False), file=out)


def stop(code, text):
    say(text, sys.stderr)
    sys.exit(code)


def api_base():
    base = os.environ.get("CLOUDFLARE_API", API).rstrip("/")
    parts = urllib.parse.urlsplit(base)
    if parts.scheme == "https" or (parts.scheme == "http" and parts.hostname in LOOPBACK):
        return base
    stop(1, "CLOUDFLARE_API is %s, which is neither https nor this host, and the token would cross the "
            "network in clear. Nothing was sent." % base)


class Cloudflare:
    def __init__(self, token, key="CF_EMAIL_API_TOKEN", needs="Zone Read, Zone Settings and Email Routing Rules on "
                 "EMAIL_ALIAS_DOMAIN's zone, and Email Routing Addresses on its account"):
        self.base, self.token, self.key, self.needs = api_base(), token, key, needs

    def call(self, method, path, body=None, query=None):
        url = self.base + path + ("?" + urllib.parse.urlencode(query) if query else "")
        head = {"Authorization": "Bearer " + self.token, "Accept": "application/json"}
        data = None
        if body is not None:
            head["Content-Type"] = "application/json"
            data = json.dumps(body).encode()
        req = urllib.request.Request(url, data=data, headers=head, method=method)
        try:
            with OPENER.open(req, timeout=20) as reply:
                return reply.status, reply.read()
        except urllib.error.HTTPError as err:
            try:
                return err.code, err.read()
            except (OSError, http.client.HTTPException):
                return err.code, b""
        except (OSError, ValueError, http.client.HTTPException) as err:
            stop(2, "Cloudflare did not answer at %s: %s. Nothing more was changed."
                 % (self.base, getattr(err, "reason", None) or err))

    def ask(self, method, path, what, body=None, query=None, absent=False):
        code, raw = self.call(method, path, body, query)
        if absent and code == 404:
            return None, {}
        try:
            reply = json.loads(raw)
        except ValueError:
            reply = None
        if not isinstance(reply, dict):
            reply = {}
        said = ", ".join("%s (%s)" % (str(e.get("message") or "no reason").strip(), e.get("code"))
                         for e in reply.get("errors") or [] if isinstance(e, dict)) or "no reason given"
        if code in (401, 403):
            stop(1, "Cloudflare refused %s for %s, %d: %s. The token needs %s (docs/secrets.md)."
                 % (self.key, what, code, said, self.needs))
        if code == 429 or code >= 500:
            stop(2, "Cloudflare answered %d for %s, so nothing more was changed." % (code, what))
        if code != 200 or reply.get("success") is not True:
            stop(1, "Cloudflare refused %s, %d: %s." % (what, code, said))
        info = reply.get("result_info")
        return reply.get("result"), info if isinstance(info, dict) else {}

    def every(self, path, what, query=None, size=PAGE):
        found, page = [], 1
        while True:
            result, info = self.ask("GET", path, what, query=dict(query or {}, page=page, per_page=size))
            if not isinstance(result, list):
                stop(1, "Cloudflare answered %s with no list, so nothing was changed." % what)
            found.extend(r for r in result if isinstance(r, dict))
            total = info.get("total_pages")
            if len(result) < size or (isinstance(total, int) and page >= total) or page >= 40:
                return found
            page += 1


def address_of(rule):
    matchers = rule.get("matchers") or []
    if len(matchers) != 1 or not isinstance(matchers[0], dict):
        return None
    m = matchers[0]
    if m.get("type") != "literal" or m.get("field") != "to":
        return None
    return str(m.get("value") or "").strip().lower() or None


def action_of(rule):
    actions = rule.get("actions") or []
    if not actions or not isinstance(actions[0], dict):
        return "none", ""
    values = actions[0].get("value") or []
    return str(actions[0].get("type") or ""), str(values[0]).strip().lower() if values else ""


def literal(address, actions, name, enabled=True, priority=0):
    return {"actions": actions, "matchers": [{"type": "literal", "field": "to", "value": address}],
            "enabled": enabled, "name": name[:256], "priority": priority}


class Routing:
    def __init__(self, env, members=None):
        self.domain = env.get("EMAIL_ALIAS_DOMAIN", "").strip().lower().rstrip(".")
        self.mailbox = env.get("EMAIL_FORWARD_TO", "").strip()
        self.dest, self.stored = self.mailbox.lower(), None
        self.policy = env.get("EMAIL_CATCH_ALL", "").strip().lower()
        token = env.get("CF_EMAIL_API_TOKEN", "").strip()
        if not DOMAIN.fullmatch(self.domain):
            stop(1, "EMAIL_ALIAS_DOMAIN is %r, which is not a domain name. Nothing was sent." % self.domain)
        hit = MAILBOX.fullmatch(self.dest)
        if not hit:
            stop(1, "EMAIL_FORWARD_TO is not one mailbox's address, which every alias forwards to. Nothing "
                    "was sent.")
        if hit.group(1) == self.domain or hit.group(1).endswith("." + self.domain):
            stop(1, "EMAIL_FORWARD_TO is at EMAIL_ALIAS_DOMAIN, so Cloudflare would forward its mail back "
                    "to itself. Give a mailbox elsewhere. Nothing was sent.")
        if self.policy not in POLICIES:
            stop(1, "EMAIL_CATCH_ALL is %r: it is forward, drop or reject (.env.example says what each "
                    "does). Nothing was sent." % self.policy)
        if not TOKEN.fullmatch(token):
            stop(1, "CF_EMAIL_API_TOKEN is empty or not a Cloudflare token. Make one as docs/secrets.md "
                    "says. Nothing was sent.")
        self.api = Cloudflare(token)
        # Authentik's sender, at the domain itself, so its mail is signed for
        # the domain its From names and a reply reaches EMAIL_FORWARD_TO.
        self.sender, self.send_api = env.get("EMAIL_SEND_FROM", "").strip().lower(), None
        if self.sender:
            local, _, at = self.sender.partition("@")
            if at != self.domain or not LOCAL.fullmatch(local) or ".." in local:
                stop(1, "EMAIL_SEND_FROM is not an address at EMAIL_ALIAS_DOMAIN, %s, which Email Sending signs "
                        "for. Nothing was sent." % self.domain)
            send_token = env.get("CF_EMAIL_SEND_TOKEN", "").strip()
            if not TOKEN.fullmatch(send_token) or send_token == token:
                stop(1, "CF_EMAIL_SEND_TOKEN is empty, not a Cloudflare token or CF_EMAIL_API_TOKEN itself. Make "
                        "one as docs/secrets.md says. Nothing was sent.")
            self.send_api = Cloudflare(send_token, "CF_EMAIL_SEND_TOKEN",
                                       "Email Sending on EMAIL_ALIAS_DOMAIN's account")
        self.estate = estate_addresses(env, self.domain)
        self.held = None
        # Counted before Cloudflare is asked anything, so a list too long
        # stops the run with nothing sent.
        self.members = members_of(members, self.domain) if members is not None and self.sender else None
        self.zone, self.account = self.find_zone()

    def find_zone(self):
        for zone in self.api.every("/zones", "the lookup of EMAIL_ALIAS_DOMAIN's zone", {"name": self.domain}):
            if str(zone.get("name") or "").lower() == self.domain:
                account = (zone.get("account") or {}).get("id")
                if not zone.get("id") or not account:
                    stop(1, "Cloudflare answered the zone's lookup without its ID or its account's, so "
                            "nothing was changed.")
                return zone["id"], account
        stop(1, "The token sees no zone named %s. EMAIL_ALIAS_DOMAIN must be a zone of its own on Cloudflare, "
                "and the token's zone resources must include it. A subdomain will not do: Cloudflare's "
                "catch-all covers a zone's own domain alone." % self.domain)

    # A zone Email Routing has never been started on may have no settings to
    # read, which reads here as routing off.
    def settings(self):
        result, _ = self.api.ask("GET", "/zones/%s/email/routing" % self.zone, "Email Routing's settings", absent=True)
        return result if isinstance(result, dict) else {}

    def rules(self):
        found = {}
        for rule in self.api.every("/zones/%s/email/routing/rules" % self.zone, "the list of routing rules"):
            address = address_of(rule)
            if address and address.endswith("@" + self.domain):
                found.setdefault(address, rule)
        return found

    # Every destination on the account, by its address in lower case.
    def destinations(self):
        if self.held is None:
            self.held = {}
            path = "/accounts/%s/email/routing/addresses" % self.account
            for verified in ("true", "false"):
                for item in self.api.every(path, "the list of destination addresses", {"verified": verified}):
                    self.held.setdefault(str(item.get("email") or "").strip().lower(), item)
        return self.held

    # Cloudflare forwards only to a destination as it holds it, so a rule
    # names the mailbox as the account spelt it when it was added.
    def destination(self):
        item = self.destinations().get(self.dest)
        if item is not None:
            self.stored = str(item["email"]).strip()
        return item

    # The domain as Email Sending holds it, or None while it has not begun.
    def sending(self):
        for item in self.send_api.every("/zones/%s/email/sending/subdomains" % self.zone,
                                        "the list of sending domains", size=SENDING_PAGE):
            if str(item.get("name") or "").strip().lower().rstrip(".") == self.domain:
                return item
        return None

    def catch_all(self):
        result, _ = self.api.ask("GET", "/zones/%s/email/routing/rules/catch_all" % self.zone, "the catch-all rule",
                                 absent=True)
        return result if isinstance(result, dict) else {}

    def put(self, rule, body, what):
        self.api.ask("PUT", "/zones/%s/email/routing/rules/%s" % (self.zone, rule["id"]), what, body=body)

    def post(self, body, what):
        self.api.ask("POST", "/zones/%s/email/routing/rules" % self.zone, what, body=body)

    def forward(self):
        return [{"type": "forward", "value": [self.stored or self.mailbox]}]

    def address(self, name):
        name = name.strip().lower()
        local, at, domain = name.partition("@")
        if at and domain.rstrip(".") != self.domain:
            stop(1, "%s is not at EMAIL_ALIAS_DOMAIN, %s." % (name, self.domain))
        if not LOCAL.fullmatch(local) or ".." in local:
            stop(1, "%r is not an alias's name: lower-case letters and digits, with dots, dashes, underscores "
                    "or plus signs between them, up to 64 characters." % local)
        address = local + "@" + self.domain
        if len(address) > LONGEST:
            stop(1, "%s is longer than the %d characters Cloudflare's rules take." % (address, LONGEST))
        return address


def estate_addresses(env, domain):
    found = {}
    contact = env.get("SECURITY_CONTACT", "").strip()
    if contact.lower().startswith("mailto:"):
        address = urllib.parse.unquote(contact[7:].split("?", 1)[0]).strip().lower()
        if address.endswith("@" + domain):
            found[address] = ("security.txt's contact", "SECURITY_CONTACT")
    acme = env.get("ACME_EMAIL", "").strip().lower()
    if acme.endswith("@" + domain):
        found.setdefault(acme, ("the ACME account's address", "ACME_EMAIL"))
    sender = env.get("EMAIL_SEND_FROM", "").strip().lower()
    if sender.endswith("@" + domain):
        found.setdefault(sender, ("the sender of Authentik's mail", "EMAIL_SEND_FROM"))
    return found


# FILE's lines, read whole before anything is asked of Cloudflare, so whoever
# writes them never finds the pipe closed.
def read_members(path):
    try:
        if path == "-":
            return sys.stdin.read(1 << 20).splitlines()
        with open(path, encoding="utf-8") as f:
            return f.read(1 << 20).splitlines()
    except (OSError, UnicodeDecodeError) as err:
        stop(1, "cannot read the members' addresses: %s. Nothing was sent." % (getattr(err, "strerror", None) or err))


# The members' addresses: those that read as one mailbox's address, in lower
# case and once each, how many lines did not, and how many are at the domain
# itself, which no destination can be.
def members_of(lines, domain):
    found, odd, own = [], 0, 0
    for line in lines:
        address = line.strip().lower()
        if not address:
            continue
        hit = MAILBOX.fullmatch(address)
        if not hit:
            odd += 1
        elif hit.group(1) == domain or hit.group(1).endswith("." + domain):
            own += 1
        elif address not in found:
            found.append(address)
    if len(found) > MEMBERS:
        stop(1, "%d members' addresses is more than the %d this keeps. Nothing was sent." % (len(found), MEMBERS))
    return found, odd, own


def plural(n, one, many):
    return "%d %s" % (n, one if n == 1 else many)


def state_of(rule, dest):
    kind, value = action_of(rule)
    if rule.get("enabled") is False:
        return "off"
    if kind == "forward":
        return "forwards" if value == dest else "forwards elsewhere"
    if kind == "drop":
        return "burnt"
    if kind == "worker":
        return "to a Worker"
    return "unknown"


def catch_all_holds(policy, dest, rule):
    if policy == "reject":
        return rule.get("enabled") is False
    kind, value = action_of(rule)
    return rule.get("enabled") is True and kind == policy and (policy != "forward" or value == dest)


def catch_all_now(rule, dest):
    if rule.get("enabled") is not True:
        return "refused"
    kind, value = action_of(rule)
    if kind == "forward":
        return "forwarded to EMAIL_FORWARD_TO" if value == dest else "forwarded elsewhere"
    return {"drop": "dropped", "worker": "sent to a Worker"}.get(kind, "handled as Cloudflare says")


def counts(rules, dest):
    states = [state_of(rule, dest) for rule in rules.values()]
    return states.count("forwards"), states.count("burnt"), len(states)


# Email Sending for the domain, while EMAIL_SEND_FROM is set: on, with no
# copy kept of what it sends, and each member's address a destination, since
# on Workers Free Cloudflare sends to verified destinations alone and refuses
# any other recipient with 550 5.7.1.
def keep_sending(r):
    problems = []
    item = r.sending()
    if item is None or item.get("enabled") is not True:
        result, _ = r.send_api.ask("POST", "/zones/%s/email/sending/subdomains" % r.zone,
                                   "Email Sending's start on %s" % r.domain, body={"name": r.domain})
        item = result if isinstance(result, dict) else (item or {})
        say("Email Sending is on for %s now, and Cloudflare keeps the records that sign and return what it sends."
            % r.domain)
    if item.get("preview_enabled") is not False:
        if not item.get("tag"):
            problems.append("Cloudflare answered for %s's Email Sending without its tag, so whether it keeps a copy "
                            "of each message could not be changed. Email Sending's page in the dashboard turns the "
                            "preview off." % r.domain)
        else:
            r.send_api.ask("PATCH", "/zones/%s/email/sending/subdomains/%s" % (r.zone, item["tag"]),
                           "the copies Email Sending keeps", body={"preview_enabled": False})
            say("Cloudflare keeps no copy of what Authentik sends now, reset links among them.")
    if r.members is None:
        return problems
    found, odd, own = r.members
    held = r.destinations()
    added = [a for a in found if a not in held]
    for address in added:
        r.api.ask("POST", "/accounts/%s/email/routing/addresses" % r.account, "a member's address as a destination",
                  body={"email": address})
    verified = sum(1 for a in found if (held.get(a) or {}).get("verified"))
    waiting = len(found) - verified - len(added)
    if found:
        say("Members' addresses: %s, %s and %s. Cloudflare mails each new one a link to confirm it, and on "
            "Workers Free sends no reset to an address until its link is opened." % (
                plural(verified, "verified destination", "verified destinations"),
                plural(waiting, "waiting on its link", "waiting on their links"), plural(len(added), "added now",
                                                                                         "added now")))
    else:
        say("No member has an address to send a reset to.")
    if own:
        say("%s at %s itself, which no destination can be, so on Workers Free Cloudflare sends no reset there: "
            "give %s a mailbox's address in Authentik." % (plural(own, "member's address is", "members' addresses are"),
                                                           r.domain, "that account" if own == 1 else "those accounts"))
    if odd:
        say("%s of the members' list did not read as an address, and %s left out."
            % (plural(odd, "line", "lines"), "was" if odd == 1 else "were"))
    return problems


def setup(r, move=False):
    problems = []
    settings = r.settings()
    started = settings.get("enabled") is not True
    if started:
        result, _ = r.api.ask("POST", "/zones/%s/email/routing/dns" % r.zone, "Email Routing's start on %s" % r.domain,
                              body={"name": r.domain})
        settings = result if isinstance(result, dict) else settings
        say("Email Routing is on for %s now, and Cloudflare keeps its MX and SPF records." % r.domain)
    status = str(settings.get("status") or "unknown")
    if status not in ("ready", "unlocked"):
        text = ("Cloudflare reports Email Routing on %s as %s: a record it needs is missing, or another MX or SPF "
                "record is in its way. Its Email Routing page in the dashboard lists them." % (r.domain, status))
        if started:
            say(text + " Run make email again in a few minutes, once it has added its own.")
        else:
            problems.append(text)
    if settings.get("support_subaddress") is not True:
        r.api.ask("PATCH", "/zones/%s/email/routing" % r.zone, "subaddressing", body={"support_subaddress": True})
        say("Subaddressing is on: name+anything@%s reaches name's alias, and is burnt with it." % r.domain)

    dest = r.destination()
    if dest is None:
        r.api.ask("POST", "/accounts/%s/email/routing/addresses" % r.account, "EMAIL_FORWARD_TO as a destination",
                  body={"email": r.mailbox})
        say("Cloudflare has sent EMAIL_FORWARD_TO a link to confirm it takes this mail. Open it, then run make "
            "email again: nothing is forwarded until then.")
    elif not dest.get("verified"):
        say("EMAIL_FORWARD_TO has not opened Cloudflare's link yet, so nothing is forwarded. Open it, or send "
            "it again from Email Routing's destination addresses in the dashboard, then run make email again.")
    verified = bool(dest and dest.get("verified"))

    if r.policy != "forward" or verified:
        rule = r.catch_all()
        if not catch_all_holds(r.policy, r.dest, rule):
            actions = r.forward() if r.policy == "forward" else [{"type": "drop"}]
            r.api.ask("PUT", "/zones/%s/email/routing/rules/catch_all" % r.zone, "the catch-all rule",
                      body={"actions": actions, "matchers": [{"type": "all"}], "enabled": r.policy != "reject",
                            "name": "Every other address, %s" % POLICIES[r.policy]})
            say("Every address without an alias is %s now, as EMAIL_CATCH_ALL says." % POLICIES[r.policy])

    rules = r.rules()
    for address, (what, key) in sorted(r.estate.items()):
        rule = rules.get(address)
        if rule is None:
            if verified:
                r.post(literal(address, r.forward(), what[0].upper() + what[1:]), "the alias for %s" % what)
                say("%s, %s, forwards to EMAIL_FORWARD_TO now." % (address, what))
            continue
        state = state_of(rule, r.dest)
        if state in ("burnt", "off"):
            problems.append("%s is %s, %s, and is %s: make alias NAME=%s puts it back, or give %s another address."
                            % (key, address, what, "burnt" if state == "burnt" else "off in Cloudflare",
                               address.split("@")[0], key))

    if verified:
        rules = r.rules()
        astray = sorted(a for a, rule in rules.items() if state_of(rule, r.dest) == "forwards elsewhere")
        if astray and move:
            for address in astray:
                rule = rules[address]
                r.put(rule, literal(address, r.forward(), str(rule.get("name") or "Made by make alias"),
                                    priority=rule.get("priority") or 0), "the alias %s" % address)
            say("%d alias%s forwarded to another mailbox, and forward%s to EMAIL_FORWARD_TO now."
                % (len(astray), "" if len(astray) == 1 else "es", "s" if len(astray) == 1 else ""))
            rules = r.rules()
        elif astray:
            say("%d alias%s forward%s to another mailbox than EMAIL_FORWARD_TO, made by hand or before it changed: "
                "make email MOVE=1 points %s at it." % (len(astray), "" if len(astray) == 1 else "es",
                                                        "s" if len(astray) == 1 else "",
                                                        "it" if len(astray) == 1 else "them all"))
        forwarding, burnt, used = counts(rules, r.dest)
        say("Email Routing on %s: %d alias%s forward%s to EMAIL_FORWARD_TO, %d %s burnt, and every other "
            "address is %s. %d of the %d rules a domain may hold are used."
            % (r.domain, forwarding, "" if forwarding == 1 else "es", "s" if forwarding == 1 else "",
               burnt, "is" if burnt == 1 else "are", POLICIES[r.policy], used, RULES))
    if r.sender:
        problems += keep_sending(r)
    for problem in problems:
        say(problem, sys.stderr)
    return 1 if problems else 0


def show(r):
    settings = r.settings()
    status = str(settings.get("status") or "unknown") if settings.get("enabled") is True else "off"
    print("Email Routing on %s: %s, subaddressing %s." % (r.domain, status,
                                                          "on" if settings.get("support_subaddress") else "off"))
    dest = r.destination()
    print("EMAIL_FORWARD_TO: %s." % ("verified" if dest and dest.get("verified")
                                     else "waiting for its link to be opened" if dest else "not a destination yet"))
    rule = r.catch_all()
    if catch_all_holds(r.policy, r.dest, rule):
        print("Every address without an alias is %s." % POLICIES[r.policy])
    else:
        print("Every address without an alias is %s, where EMAIL_CATCH_ALL says %s: make email puts it back."
              % (catch_all_now(rule, r.dest), POLICIES[r.policy]))
    rules = r.rules()
    if not rules:
        print("\nNo aliases yet: make alias NAME=shop makes one.")
        return 0
    rows = []
    for address, rule in sorted(rules.items()):
        state = state_of(rule, r.dest)
        kind, value = action_of(rule)
        if state == "forwards elsewhere":
            state = "forwards to " + value
        rows.append((address, state, r.estate.get(address, (str(rule.get("name") or ""),))[0]))
    width = max(len(row[0]) for row in rows)
    middle = max(len(row[1]) for row in rows)
    print()
    for address, state, note in rows:
        print(("  %-*s  %-*s  %s" % (width, address, middle, state, note)).rstrip())
    forwarding, burnt, used = counts(rules, r.dest)
    print("\n%d forward%s to EMAIL_FORWARD_TO and %d %s burnt. %d of %d rules used."
          % (forwarding, "s" if forwarding == 1 else "", burnt, "is" if burnt == 1 else "are", used, RULES))
    return 0


def add(r, name, note):
    note = " ".join(note.split())
    if len(note) > 256:
        stop(1, "NOTE is longer than the 256 characters Cloudflare keeps for a rule's name.")
    settings = r.settings()
    if settings.get("enabled") is not True:
        stop(1, "Email Routing is not on for %s yet: make email turns it on." % r.domain)
    dest = r.destination()
    if not dest or not dest.get("verified"):
        stop(1, "EMAIL_FORWARD_TO is not a verified destination yet, and Cloudflare forwards to no other: make "
                "email says what it waits for.")
    rules = r.rules()
    if name.strip():
        address = r.address(name)
    else:
        address = ""
        while not address or address in rules:
            address = "".join(secrets.choice(LETTERS) for _ in range(10)) + "@" + r.domain
    rule = rules.get(address)
    if rule is None:
        r.post(literal(address, r.forward(), note or "Made by make alias"), "the new alias")
        say("%s forwards to EMAIL_FORWARD_TO now." % address)
    else:
        state = state_of(rule, r.dest)
        kept = note or str(rule.get("name") or "Made by make alias")
        if state == "forwards elsewhere":
            stop(1, "%s already forwards to another mailbox, which make alias leaves as it is: make email MOVE=1 "
                    "points every alias that does at EMAIL_FORWARD_TO." % address)
        if state == "to a Worker":
            stop(1, "%s goes to a Worker, which make alias leaves as it is. Change it in Email Routing's rules in "
                    "the dashboard." % address)
        if state == "forwards" and kept == rule.get("name"):
            say("%s already forwards to EMAIL_FORWARD_TO." % address)
        else:
            r.put(rule, literal(address, r.forward(), kept, priority=rule.get("priority") or 0),
                  "the alias %s" % address)
            say("%s forwards to EMAIL_FORWARD_TO%s." % (address, " again" if state != "forwards" else ""))
    print(address)
    return 0


def burn(r, name):
    if not name.strip():
        stop(1, "Name the alias to burn: make alias-burn NAME=shop.")
    address = r.address(name)
    if address in r.estate:
        what, key = r.estate[address]
        stop(1, "%s is %s. Give %s another address first, or its mail would be dropped." % (address, what, key))
    rule = r.rules().get(address)
    if rule is not None and state_of(rule, r.dest) == "burnt":
        say("%s is already burnt." % address)
        return 0
    if rule is None:
        r.post(literal(address, [{"type": "drop"}], "Burnt by make alias-burn"), "the burnt alias")
    else:
        r.put(rule, literal(address, [{"type": "drop"}], str(rule.get("name") or "Burnt by make alias-burn"),
                            priority=rule.get("priority") or 0), "the alias %s" % address)
    say("%s is burnt: its mail is dropped from now on, whatever EMAIL_CATCH_ALL says. make alias NAME=%s puts "
        "it back." % (address, address.split("@")[0]))
    return 0


# What make smoke reports of Email Sending, counting the members' addresses
# and naming none.
def check_sending(r):
    out = []
    item = r.sending()
    if item is None or item.get("enabled") is not True:
        out.append(("bad", "Email Sending is %s for %s, so Cloudflare refuses Authentik's reset mail: make email "
                           "turns it on" % ("off" if item else "not set up", r.domain)))
    else:
        out.append(("pass", "Email Sending is on for %s" % r.domain))
        if item.get("preview_enabled") is not False:
            out.append(("bad", "Cloudflare keeps a copy of each message Authentik sends, reset links among them: "
                               "make email turns that off"))
    if r.members is None:
        return out
    found, odd, own = r.members
    held = r.destinations()
    unverified = sum(1 for a in found if not (held.get(a) or {}).get("verified"))
    if not found:
        out.append(("note", "no member has an address to send a reset to"))
    elif unverified:
        which = ("the member's address is" if len(found) == 1 else "%d of the %d members' addresses %s"
                 % (unverified, len(found), "is" if unverified == 1 else "are"))
        out.append(("note", "%s not a verified destination, so on Workers Free Cloudflare sends no reset there: "
                            "make email adds each, and its owner opens Cloudflare's link" % which))
    else:
        out.append(("pass", "%s a verified destination" % plural(
            len(found), "member's address is", "members' addresses are each")))
    if own:
        out.append(("note", "%s at %s itself, which no destination can be, so on Workers Free Cloudflare sends no "
                            "reset there" % (plural(own, "member's address is", "members' addresses are"),
                                             r.domain)))
    if odd:
        out.append(("note", "%s of the members' list did not read as an address" % plural(odd, "line", "lines")))
    return out


def check(r):
    out = []
    settings = r.settings()
    status = str(settings.get("status") or "unknown")
    if settings.get("enabled") is not True:
        out.append(("bad", "Email Routing is off for %s, so its aliases refuse every message: make email turns "
                           "it on" % r.domain))
    elif status not in ("ready", "unlocked"):
        out.append(("bad", "Cloudflare reports Email Routing on %s as %s: its Email Routing page in the dashboard "
                           "lists the records it wants" % (r.domain, status)))
    else:
        out.append(("pass", "Email Routing on %s is %s, with subaddressing %s" % (
            r.domain, status, "on" if settings.get("support_subaddress") is True else "off")))
        if settings.get("support_subaddress") is not True:
            out.append(("note", "subaddressing is off, so name+anything@%s is not name's alias: make email turns "
                                "it on" % r.domain))
    dest = r.destination()
    if dest is None:
        out.append(("bad", "EMAIL_FORWARD_TO is not a destination on the account, so no alias forwards: make "
                           "email adds it"))
    elif not dest.get("verified"):
        out.append(("bad", "EMAIL_FORWARD_TO has not opened Cloudflare's link, so no alias forwards: make email "
                           "says how"))
    else:
        out.append(("pass", "EMAIL_FORWARD_TO is a verified destination"))
    rule = r.catch_all()
    if catch_all_holds(r.policy, r.dest, rule):
        out.append(("pass", "every address without an alias is %s, as EMAIL_CATCH_ALL says" % POLICIES[r.policy]))
    else:
        out.append(("bad", "every address without an alias is %s, where EMAIL_CATCH_ALL says %s: make email puts "
                           "it back" % (catch_all_now(rule, r.dest), POLICIES[r.policy])))
    rules = r.rules()
    caught = r.policy == "forward" and catch_all_holds(r.policy, r.dest, rule)
    for address, (what, key) in sorted(r.estate.items()):
        state = state_of(rules[address], r.dest) if address in rules else "missing"
        if state in ("forwards", "forwards elsewhere", "to a Worker"):
            out.append(("pass", "%s, %s, has its alias" % (key, what)))
        elif state == "missing" and caught:
            out.append(("note", "%s, %s, has no alias of its own and reaches EMAIL_FORWARD_TO through the "
                                "catch-all: make email makes one" % (key, what)))
        elif state == "missing":
            out.append(("bad", "%s, %s, has no alias, so its mail is %s: make email makes one"
                               % (key, what, catch_all_now(rule, r.dest))))
        else:
            out.append(("bad", "%s, %s, has an alias that %s: make alias puts it back"
                               % (key, what, {"burnt": "is burnt", "off": "is off"}.get(state, "does nothing"))))
    astray = sum(1 for rule in rules.values() if state_of(rule, r.dest) == "forwards elsewhere")
    if astray:
        out.append(("note", "%d alias%s forward%s to another mailbox than EMAIL_FORWARD_TO: make email MOVE=1 "
                            "points %s at it" % (astray, "" if astray == 1 else "es", "s" if astray == 1 else "",
                                                 "it" if astray == 1 else "them all")))
    forwarding, burnt, used = counts(rules, r.dest)
    line = "%d alias%s forward%s to EMAIL_FORWARD_TO and %d %s burnt, %d of the %d rules a domain may hold" % (
        forwarding, "" if forwarding == 1 else "es", "s" if forwarding == 1 else "", burnt,
        "is" if burnt == 1 else "are", used, RULES)
    out.append(("note", line + ": delete burnt ones that draw no mail in the dashboard") if used >= CROWDED
               else ("pass", line))
    if r.sender:
        out += check_sending(r)
    for kind, text in out:
        print("%s\t%s" % (kind, text))
    return 0


def main(argv):
    usage = ("usage: email-aliases.py ENV {setup [--move] [--members FILE] | list | add [NAME] [NOTE] | burn NAME | "
             "check [--members FILE]}")
    verbs = {"setup": 0, "list": 0, "add": (0, 2), "burn": 1, "check": 0}
    if len(argv) < 2 or argv[1] not in verbs:
        sys.exit(usage)
    path, verb, args = argv[0], argv[1], argv[2:]
    move, members = False, None
    if verb in ("setup", "check"):
        rest = []
        while args:
            arg = args.pop(0)
            if arg == "--move" and verb == "setup" and not move:
                move = True
            elif arg == "--members" and args and members is None:
                members = read_members(args.pop(0))
            else:
                rest.append(arg)
        args = rest
    want = verbs[verb]
    low, high = want if isinstance(want, tuple) else (want, want)
    if not low <= len(args) <= high:
        sys.exit(usage)
    if verb == "check":
        WRAP[0] = False
    try:
        _, env = load(path)
    except OSError as err:
        sys.exit("cannot read %s: %s" % (path, err.strerror))
    if not env.get("EMAIL_ALIAS_DOMAIN", "").strip():
        if verb in ("setup", "check"):
            if verb == "setup":
                say("EMAIL_ALIAS_DOMAIN is empty, so there are no email aliases.")
            return 0
        stop(1, "EMAIL_ALIAS_DOMAIN is empty, so there are no email aliases. Set it, EMAIL_FORWARD_TO, "
                "EMAIL_CATCH_ALL and CF_EMAIL_API_TOKEN in .env, then run make email.")
    routing = Routing(env, members)
    if verb == "setup":
        return setup(routing, move)
    if verb == "list":
        return show(routing)
    if verb == "add":
        return add(routing, *(args + ["", ""])[:2])
    if verb == "burn":
        return burn(routing, args[0])
    return check(routing)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
