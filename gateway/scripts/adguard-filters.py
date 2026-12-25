"""AdGuard Home's blocklists, blocked services and Custom filtering rules, as
config/static/adguard/ and .env give them. scripts/adguard-filters.sh runs it
and says what each mode does, with .env, AdGuard's address and the account in
its environment:

  adguard-filters.py all|rules|check|report|print-rules|print-topics

One process asks everything, over one session. Standard library only.
"""
import datetime
import ipaddress
import json
import os
import re
import sys
import time
import urllib.parse

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)
from adguard import AdGuard, Unread

CONFIG = os.path.join(HERE, "..", "config/static/adguard")
# The AdGuard DNS filter's two addresses (adguard-filters.sh).
FILTER_1, DNS_FILTER_SOURCE = os.environ["FILTER_1"], os.environ["DNS_FILTER_SOURCE"]


class Fault(Exception):
    """A names file, topics.tsv or .env value no rules can be written from."""


def words(xs):
    return ", ".join(xs[:-1]) + " and " + xs[-1] if len(xs) > 1 else "".join(xs)


def some(n):
    return "%d name%s" % (n, "" if n == 1 else "s")


def under(n):
    return some(n) + (" and those under it" if n == 1 else " and those under them")


def lines(path):
    """A file's lines that say something, with their numbers."""
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            if line.strip() and not line.lstrip().startswith("#"):
                yield n, line.rstrip("\n")


LABEL = re.compile(r"(?!-)[a-z0-9-]{1,63}(?<!-)")


def names(file, empty, keeps=False):
    """A names file's names in order, or a Fault naming each line it cannot
    take. With keeps, a line may begin @@ for a name kept under one the file
    names. The two come back apart: (named, kept)."""
    named, kept, problems = [], [], []
    for n, line in lines(os.path.join(CONFIG, file)):
        line, into = line.split("#", 1)[0].strip(), named
        if keeps and line.startswith("@@"):
            line, into = line[2:], kept
        labels = line.split(".")
        if (len(line) > 253 or len(labels) < 2 or labels[-1].isdigit()
                or not all(LABEL.fullmatch(part) for part in labels)):
            problems.append("line %d, %r, is not a host name in lower case, such as example.com" % (n, line))
        elif line in named or line in kept:
            problems.append("line %d names %s again" % (n, line))
        else:
            into.append(line)
    for group, mark in ((named, ""), (kept, "@@")):
        for name in group:
            above = [o for o in group if name.endswith("." + o)]
            if above:
                problems.append("%s%s is under %s%s, which already covers it" % (mark, name, mark, above[0]))
    for name in kept:
        if not any(name.endswith("." + o) for o in named):
            problems.append("@@%s is under no name the file refuses, so keeping it would only lift the "
                            "household's lists for it" % name)
    if not named and not problems:
        problems.append("it names nothing, so " + empty)
    if problems:
        raise Fault("config/static/adguard/%s: %s" % (file, "; ".join(problems)))
    return named, kept


# --- the blocks of rules -------------------------------------------------------
# AdGuard v1.0.3's urlfilter (v0.23.4) decides among the rules that match a name
# by $important first, then by exception over block (rules/network.go
# L440-L495), so an important rule for one client outranks every list and
# whatever the household's own rules say. An exception is what lets a name
# through whatever it is a CNAME for: AdGuard checks the targets in an answer
# against the rules unless an exception allowed the question
# (internal/dnsforward/process.go L562-L564, filter.go L132-L136), and
# Roborock's brokers are CNAMEs for AWS. $denyallow, the other way to write it,
# leaves the question to no rule, so the targets meet the block. A rule's
# pattern of '*' passes urlfilter's check of rules too wide to load only with a
# restriction such as $client (rules/network.go L295-L327). $client takes a
# range as written, and AdGuard matches a client's address inside it (proved on
# v1.0.3's check_host: docs/10-work-devices.md section 10).
def refusal(name, client):
    return "||%s^$client=%s,important" % (name, client)


def exception(name, client):
    return "@@" + refusal(name, client)


# What AdGuard must answer for a name: its reason, and the rules it matched, the
# one that decided first.
def refused(rule):
    return lambda reason, rules: reason == "FilteredBlackList" and rules[:1] == [rule]


def excepted(rule):
    return lambda reason, rules: reason == "NotFilteredWhiteList" and rules[:1] == [rule]


def untouched(client):
    return lambda reason, rules: not re.search(r"\$client=%s(,|$)" % re.escape(client), "".join(rules[:1]))


def allowed(reason, rules):
    return reason == "NotFilteredWhiteList" or reason.startswith("Rewritten")


def blocked(reason, rules):
    return reason.startswith("Filtered")


def resolves(reason, rules):
    return not blocked(reason, rules)


class Block:
    """One block of Custom filtering rules, between its BEGIN and END comments.
    Its names file is read while its variable is empty too, so a fault in it is
    met before the device is. ask gives what AdGuard must then answer, each
    question a name, who asks it, or "" for anyone, what the answer must be and
    what an answer that is not that means."""
    keeps = False

    def __init__(self):
        self.at, self.label, self.unset = os.environ.get(self.var, ""), self.whose, self.var + " is empty"
        self.named, self.kept = names(self.kind + ".txt", self.nothing, self.keeps)
        self.rules = []
        if self.at:
            self.judge()
            self.rules = self.marked(self.body(), "%s and config/static/adguard/%s.txt" % (self.var, self.kind))

    def judge(self):
        try:
            plain = str(ipaddress.IPv4Address(self.at)) == self.at
        except ValueError:
            plain = False
        if not plain:
            raise Fault("%s %r is not an IPv4 address written as four plain numbers, such as %s"
                        % (self.var, self.at, self.such))

    def marked(self, body, sources):
        note = ("! Written from %s by the gateway's make reload, which undoes an edit here (%s)"
                % (sources, self.page))
        return ["! BEGIN selfhost-gateway " + self.kind, note, *body, "! END selfhost-gateway " + self.kind]

    def place(self, rules):
        """Where the block lies among AdGuard's rules, or nowhere. A Fault
        unless its marks are one of each, in that order."""
        begins = [i for i, r in enumerate(rules) if r.strip().startswith("! BEGIN selfhost-gateway " + self.kind)]
        ends = [i for i, r in enumerate(rules) if r.strip() == "! END selfhost-gateway " + self.kind]
        if not begins and not ends:
            return None
        if len(begins) == 1 and len(ends) == 1 and begins[0] < ends[0]:
            return slice(begins[0], ends[0] + 1)
        raise Fault("AdGuard's Custom filtering rules hold %d BEGIN and %d END marks of %s block, not one of "
                    "each in that order: put them right in Filters, Custom filtering rules, then run this again"
                    % (len(begins), len(ends), self.whose))

    def held(self, rules):
        at = self.place(rules)
        return rules[at] if at else []

    def said(self, text):
        return text.format(at=self.at, n=len(self.named), some=some(len(self.named)), under=under(len(self.named)),
                           kept=len(self.kept))

    def hint(self, agh):
        return ""

    def verdict(self, mine):
        """check's line on the rules AdGuard holds, or nothing where none are due."""
        if mine == self.rules:
            return mine and "OK    AdGuard holds %s rules for %s: %s" % (self.whose, self.at, self.said(self.holds))
        if not self.rules:
            m = re.search(r"\$client=([0-9./]+)(?:,|$)", "\n".join(mine), re.M)
            return ("FAIL  AdGuard still holds %s rules, for %s, though %s is empty: make reload removes them"
                    % (self.whose, m.group(1) if m else "an address", self.var))
        if not mine:
            return "FAIL  AdGuard holds no rules for %s: make reload writes them" % self.said(self.lacks)
        return ("FAIL  AdGuard's rules for %s are not what %s and %s.txt give: edited in its UI, or either "
                "changed since: make reload writes them" % (self.who, self.var, self.kind))


class Vacuum(Block):
    """Refused every name, ahead of any exception anyone else's rules make, but
    those of vacuum.txt, whose important exceptions outrank that."""
    kind, var, such = "vacuum", "IOT_VACUUM_HOST", "192.168.30.20"
    who, whose, page = "the vacuum", "the vacuum's", "docs/09-iot.md section 8.3"
    nothing = "the vacuum would resolve nothing, its cloud included"
    holds = "every name refused it but {n}, and those under them"
    lacks = "the vacuum at {at}, so it resolves anything"
    works = "refuses {at} a name outside vacuum.txt, lets it resolve each name in it, and touches no one else"
    gives = "{at} may resolve {under}, nothing else"
    PROBE = "vacuum-probe.invalid"

    def body(self):
        return ["*$client=%s,important" % self.at] + [exception(n, self.at) for n in self.named]

    def ask(self):
        yield (self.PROBE, self.at, refused(self.rules[2]),
               "AdGuard does not refuse %s %s, a name outside vacuum.txt" % (self.at, self.PROBE))
        for n in self.named:
            yield n, self.at, allowed, "AdGuard does not let %s resolve %s" % (self.at, n)
        yield self.PROBE, "", untouched(self.at), "The vacuum's rule reaches beyond %s" % self.at

    def hint(self, agh):
        for c in agh.read("/clients").get("clients") or []:
            if covers(c, self.at) and c.get("use_global_settings") is False and c.get("filtering_enabled") is False:
                return ("\nThe persistent client %r has settings of its own with filtering off, so no rule "
                        "reaches it: turn filtering on there (Settings, Client settings)." % c.get("name"))
        return ("\nAdGuard holds the rules and has not applied them: its log says whether its engine refused "
                "one.")


class Refusals(Block):
    """Refused each name of its file, whatever the household's lists say."""

    def body(self):
        return [refusal(n, self.at) for n in self.named] + [exception(n, self.at) for n in self.kept]

    def ask(self):
        client, whom = self.asker()
        for n in self.named:
            yield ("probe." + n, client, refused(refusal(n, self.at)),
                   "AdGuard does not refuse %s probe.%s" % (whom, n))
        yield ("probe." + self.named[0], "", untouched(self.at),
               "The rules for %s reach beyond %s" % (whom, self.at))
        for n in self.kept:
            yield (n, client, excepted(exception(n, self.at)),
                   "AdGuard does not answer %s %s, which %s.txt keeps" % (whom, n, self.kind))

    def asker(self):
        return self.at, "%s at %s" % (self.who, self.at)


class Television(Refusals):
    kind, var, such = "tv", "TV_HOST", "192.168.1.40"
    who, whose, page = "the television", "the television's", "docs/09-iot.md section 6"
    nothing = "the television would be refused nothing"
    holds = "{some} refused it, whatever the household's lists and exceptions say"
    lacks = "the television at {at}, so it resolves what the household's lists let through of tv.txt"
    works = ("refuses the television at {at} each name in tv.txt, whatever the household's lists say, and "
             "touches no one else")
    gives = "{at} is refused {under}, whatever the household's lists say"


class Quest(Refusals):
    """The television's block with important exceptions of its own: each name
    marked @@ sits under one the file refuses, and is answered the Quest by the
    exception's rank, the CNAMEs that end in it too."""
    kind, var, such, keeps = "quest", "QUEST_HOST", "192.168.1.41", True
    who, whose = "the Quest", "the Quest's"
    page = "docs/decisions.md, The Quest is refused Meta's shared CDN"
    nothing = "the Quest would be refused nothing"
    holds = "{some} refused it and {kept} kept, whatever the household's lists and exceptions say"
    lacks = "the Quest at {at}, so it can fetch its system updates"
    works = ("refuses the Quest at {at} each name in quest.txt but those it keeps, whatever the household's "
             "lists say, and touches no one else")
    gives = "{at} is refused {under}, but for the {kept} it keeps, whatever the household's lists say"


class Work(Refusals):
    """The vacuum's block turned round: an exception for the whole range, so no
    household list refuses it anything, and each name of work.txt an important
    block, which outranks the exception."""
    kind, var = "work", "WORK_SUBNET"
    who, whose, page = "the work network", "the work network's", "docs/10-work-devices.md section 7"
    nothing = "the work network would be refused nothing"
    holds = "{some} refused it, and no household list"
    lacks = "the work network {at}, so it resolves work.txt's names and meets the household's lists"
    works = ("refuses the work network {at} each name in work.txt, lets it resolve the rest past every "
             "household list, and touches no one else")
    gives = "{at} is refused {under}, and no household list"
    PROBE = "work-probe.invalid"

    def judge(self):
        try:
            net = ipaddress.IPv4Network(self.at)
            plain = str(net) == self.at and net.prefixlen <= 30
        except ValueError:
            plain = False
        if not plain:
            raise Fault("WORK_SUBNET %r is not an IPv4 network of four addresses or more, its host bits clear "
                        "and written as four plain numbers and a prefix, such as 192.168.40.0/24" % self.at)
        self.client = str(net[2])  # as the router holds the first
        self.pass_rule = "@@*$client=" + self.at

    def body(self):
        return [self.pass_rule] + super().body()

    def asker(self):
        return self.client, "%s, in the work network," % self.client

    def ask(self):
        yield from super().ask()
        yield (self.PROBE, self.client, excepted(self.pass_rule),
               "AdGuard does not except %s from the household's rules for %s" % (self.client, self.PROBE))


class Media(Block):
    """Important exceptions alone, so a name of media.txt is answered the VM
    whatever any list or household rule refuses."""
    kind, var, such = "media", "VM_MEDIA_HOST", "192.168.0.22"
    who, whose = "the media VM", "the media VM's"
    page = "docs/decisions.md, The media VM resolves the names its own scripts call"
    nothing = "the media VM would be let past no list"
    holds = "{some} answered it, whatever the household's lists and rules say"
    lacks = ("the media VM at {at}, so the household's lists refuse it what they refuse of media.txt, "
             "Mullvad's API among them")
    works = ("answers the media VM at {at} each name in media.txt, whatever the household's lists say, and "
             "touches no one else")
    gives = "{at} is answered {under}, whatever the household's lists say"

    def body(self):
        return [exception(n, self.at) for n in self.named]

    def ask(self):
        for n in self.named:
            yield (n, self.at, excepted(exception(n, self.at)),
                   "AdGuard does not answer the media VM at %s %s, which media.txt names" % (self.at, n))
        yield self.named[0], "", untouched(self.at), "The media VM's rules reach beyond %s" % self.at


class Topics(Block):
    """The household's block, from the topics whose source is a names file, each
    read whether ADGUARD_BLOCK names it or not. Plain rules, so the work
    network's exception outranks them, and one the household makes too."""
    kind, var = "topics", "ADGUARD_BLOCK"
    whose, label = "the household's topics'", "the topics'"
    page = "docs/decisions.md, The household's blocked topics follow .env"
    unset = "ADGUARD_BLOCK names no topic of a names file"
    TOPIC = re.compile(r"! ADGUARD_BLOCK's ([a-z0-9_]+): ")

    def __init__(self, asked, work):
        self.work, self.named, self.kept, body = work, [], [], []
        for t in asked.files:
            these = names(t["file"], "its topic would refuse the household nothing")[0]
            if t["on"]:
                fresh = [n for n in these if n not in self.named]
                body += ["! ADGUARD_BLOCK's %s: %s" % (t["topic"], t["name"])] + ["||%s^" % n for n in fresh]
                self.named += fresh
        self.at = self.of(body)
        self.rules = self.marked(body, "ADGUARD_BLOCK and config/static/adguard/topics.tsv") if body else []
        both = ", {}the work network none" if work.at else ""
        self.works = "refuses the household each name of the topics' rules" + both.format("and ")
        self.gives = "the household is refused {under}" + both.format("")

    def of(self, rules):
        return words([m.group(1) for m in map(self.TOPIC.match, rules) if m])

    def ask(self):
        first = self.named[0]
        yield ("probe." + first, "", lambda reason, rules: reason == "FilteredBlackList" and "||%s^" % first in rules,
               "AdGuard does not refuse the household probe.%s by the topics' rule" % first)
        for n in self.named[1:]:
            yield "probe." + n, "", blocked, "AdGuard does not refuse the household probe." + n
        if self.work.at:
            yield ("probe." + first, self.work.client, excepted(self.work.pass_rule),
                   "The topics' rules reach %s, in the work network" % self.work.client)

    def verdict(self, mine):
        if mine == self.rules:
            return mine and ("OK    AdGuard holds the household's rules for ADGUARD_BLOCK's %s: %s refused it, "
                             "and those under them" % (self.at, some(len(self.named))))
        if not self.rules:
            return ("FAIL  AdGuard still holds the household's rules for %s, though ADGUARD_BLOCK names no "
                    "topic of a names file: make reload removes them" % (self.of(mine) or "its topics"))
        if not mine:
            return ("FAIL  AdGuard holds no rules for ADGUARD_BLOCK's %s, so the household resolves %s names: "
                    "make reload writes them" % (self.at, "their" if " and " in self.at else "its"))
        return ("FAIL  AdGuard's rules for ADGUARD_BLOCK's %s are not what topics.tsv and its names files "
                "give: edited in its UI, or either changed since: make reload writes them" % self.at)


# --- ADGUARD_BLOCK's topics and the services they come to ----------------------
WORD = re.compile(r"[a-z0-9_]+")
DEVICES = {"vacuum.txt", "tv.txt", "quest.txt", "work.txt", "media.txt"}
# An address of each service the household keeps unless ADGUARD_BLOCK names it.
# Steam is kept, since the Steam Machine and every stream to the Quest run on
# it (docs/decisions.md, Steam Link streams within the LAN).
KEPT = {"facebook": "facebook.com", "reddit": "reddit.com", "twitter": "x.com", "steam": "steampowered.com"}


def topics_file():
    """topics.tsv by topic, or a Fault naming each line it cannot take."""
    listed = {line.split("\t")[-1] for _, line in lines(os.path.join(CONFIG, "filters.tsv"))}
    out, problems = {}, []
    for n, line in lines(os.path.join(CONFIG, "topics.tsv")):
        cols = line.split("\t")
        if len(cols) != 4 or not all(c and c == c.strip() for c in cols):
            problems.append("line %d is not a topic, its services, its name and its source, a tab apart" % n)
            continue
        topic, services, name, source = cols
        row = {"topic": topic, "services": [] if services == "-" else services.split(","), "name": name}
        if not WORD.fullmatch(topic):
            problems.append("line %d's topic %r is not a word in lower case" % (n, topic))
        elif topic in out:
            problems.append("line %d names the topic %s again" % (n, topic))
        elif not all(WORD.fullmatch(s.removeprefix("group:")) for s in row["services"]):
            problems.append("line %d's services %r are not AdGuard's IDs, comma-separated, or a hyphen alone"
                            % (n, services))
        elif re.fullmatch(r"[a-z0-9_]+\.txt", source):
            if source in DEVICES:
                problems.append("line %d's names file %s is an appliance's or the work network's" % (n, source))
            elif not os.path.isfile(os.path.join(CONFIG, source)):
                problems.append("line %d's names file %s is not beside topics.tsv" % (n, source))
            else:
                out[topic] = dict(row, file=source)
        elif not re.match(r"https://[^\s/]+/\S*$", source):
            problems.append("line %d's source is neither an https URL nor a names file, such as delivery.txt" % n)
        elif source in listed:
            problems.append("line %d's list is in filters.tsv too, which adds it whatever ADGUARD_BLOCK says" % n)
        else:
            out[topic] = dict(row, url=source)
    if problems:
        raise Fault("config/static/adguard/topics.tsv: " + "; ".join(problems))
    return out


class Asked:
    """ADGUARD_BLOCK by topics.tsv: the topics it names, the list of each, the
    lists of those it does not name, each topic of a names file and the words that
    are no topic."""

    def __init__(self, value):
        self.value, self.known = "ADGUARD_BLOCK=" + value, topics_file()
        asked = value.split(",") if value else []
        problems = ["%r is not a word in lower case" % w for w in asked if not WORD.fullmatch(w)]
        if len(set(asked)) != len(asked):
            problems.append("it names a word twice")
        if problems:
            raise Fault("%s: %s. Write it comma-separated, such as tiktok,dating,gambling"
                        % (self.value, "; ".join(problems)))
        self.topics = [w for w in asked if w in self.known]
        self.others = [w for w in asked if w not in self.known]
        self.lists = self.sources(self.topics, "url")
        self.off = self.sources([t for t in self.known if t not in asked], "url")
        self.files = [dict(f, on=f["topic"] in asked) for f in self.sources(self.known, "file")]

    def sources(self, topics, kind):
        return [{k: self.known[t][k] for k in ("topic", "name", kind)} for t in topics if kind in self.known[t]]

    def printed(self, rules):
        return json.dumps({"topics": self.topics, "lists": self.lists, "off": self.off, "files": self.files,
                           "others": self.others, "known": list(self.known), "rules": rules})

    def services(self, catalogue):
        """The services it comes to in AdGuard's catalogue, and the addresses that
        prove them: (what AdGuard must do, the service, a name). A word is a topic,
        else a service, else a group, and one that is none is a Fault, as AdGuard
        v1.0.3 refuses an unknown ID whole (internal/filtering/blocked.go
        L103-L117)."""
        try:
            services = {s["id"]: s for s in catalogue["blocked_services"]}
            groups = {g["id"] for g in catalogue["groups"]}
        except (KeyError, TypeError):
            services = groups = None
        if not services or not groups:
            raise Fault("AdGuard's catalogue of services is not the JSON v1.0.3 serves")
        want, problems = set(), []

        def of(group):
            return {i for i, s in services.items() if s.get("group_id") == group}

        for topic in self.topics:
            for spec in self.known[topic]["services"]:
                group = spec.removeprefix("group:")
                if group != spec and group in groups:
                    want |= of(group)
                elif spec in services:
                    want.add(spec)
                else:
                    problems.append("topics.tsv's %s names %s, which AdGuard's catalogue does not hold" % (topic, spec))
        for word in self.others:
            if word in services:
                want.add(word)
            elif word in groups:
                want |= of(word)
            else:
                problems.append("%s is no topic of topics.tsv (%s), and no service or group of AdGuard's "
                                "catalogue, whose groups are %s"
                                % (word, ", ".join(self.known), ", ".join(sorted(groups))))
        if problems:
            raise Fault("%s: %s" % (self.value, "; ".join(problems)))
        probes = []
        for i, s in services.items():
            at = [m.group(1) for m in (re.fullmatch(r"\|\|([a-z0-9.-]+)\^", str(r)) for r in s.get("rules") or []) if m]
            if i in want and at:
                # The address a person would type, before any other of the service's.
                probes.append(("refused", i, min(at, key=lambda n: (n != KEPT.get(i), n != i + ".com",
                                                                   n.split(".")[0] != i))))
        return sorted(want), probes + [("kept", i, n) for i, n in KEPT.items() if i not in want]


def pausing(schedule):
    """Whether the schedule pauses the services now, as AdGuard's Weekly.Contains
    reads it (internal/schedule/schedule.go): the day's range in its zone, start
    inclusive and end exclusive, in milliseconds from midnight. A zone this host
    cannot read, "Local" among them, counts as pausing, so a refusal that did
    not happen stays a note."""
    if not scheduled(schedule):
        return False
    try:
        from zoneinfo import ZoneInfo
        now = datetime.datetime.now(ZoneInfo(schedule.get("time_zone") or "UTC"))
    except (ImportError, ValueError, KeyError):
        return True
    day = schedule.get(("mon", "tue", "wed", "thu", "fri", "sat", "sun")[now.weekday()]) or {}
    since = int((now - now.replace(hour=0, minute=0, second=0, microsecond=0)).total_seconds() * 1000)
    return int(day.get("start") or 0) <= since < int(day.get("end") or 0)


def scheduled(schedule):
    return any(k != "time_zone" and v for k, v in (schedule or {}).items())


# --- what AdGuard answers ------------------------------------------------------
class Engine:
    """AdGuard's answers for a name, by its own check_host. It loads a write in
    the background (internal/filtering/http.go L356-L358, EnableFilters(true)),
    which with this Pi's 65 MB of lists takes a while, so an answer that waits on
    one is asked for again until PATIENCE seconds after the last."""
    PATIENCE = 120

    def __init__(self, agh, patient):
        self.agh, self.until = agh, 0
        if patient:
            self.wrote()

    def wrote(self):
        self.until = time.monotonic() + self.PATIENCE

    def fault(self, name, client, good, wait):
        """What AdGuard does for NAME, asked by CLIENT, where that is not GOOD."""
        query = urllib.parse.urlencode({"name": name, "client": client} if client else {"name": name})
        while True:
            try:
                said = self.agh.read("/filtering/check_host?" + query)
                reason, rules = said.get("reason") or "", [str(r["text"]) for r in said.get("rules") or []]
                if good(reason, rules):
                    return ""
                did = (reason or "no answer") + (" by " + rules[0] if rules else "")
            except Unread as why:
                did = "check_host answered %s" % why
            if not wait or time.monotonic() > self.until:
                return did
            time.sleep(1)

    def fails(self, block, new):
        """Why AdGuard does not do what a block's rules say, or nothing. All of a
        new block's answers wait for the engine, and of one it held already the
        first alone, for an AdGuard that has only just started."""
        for n, (name, client, good, why) in enumerate(block.ask()):
            did = self.fault(name, client, good, new or n == 0)
            if did:
                return "%s: %s.%s" % (why, did, block.hint(self.agh) if n == 0 else "")
        return ""

    def services(self, probes, paused, new):
        """Each blocked service's own address refused the household, by its list
        or by the service, and each it keeps resolving: (what was proved, a note
        for each name the schedule's pause lets through, each failure). AdGuard
        asks its lists before its services and stops at the first that decides
        (internal/filtering/filtering.go L529-L538, L997-L1015), so a name both
        block is refused by the list. An exception that lets one resolve is a
        failure whatever the schedule says."""
        proved, notes, wrong = {"refused": [], "kept": []}, [], []
        for what, service, name in probes:
            did = (self.fault(name, "", resolves, new) if what == "kept" else
                   self.fault(name, "", blocked, new and not paused))
            if not did:
                proved[what].append(name)
            elif what == "kept":
                wrong.append("%s, which the service %s covers and ADGUARD_BLOCK does not name, is refused the "
                             "household: %s" % (name, service, did))
            elif paused and did.startswith("NotFilteredNotFound"):
                notes.append("%s, which the service %s covers, resolves while the schedule pauses the blocked "
                             "services" % (name, service))
            else:
                wrong.append("%s, which the service %s covers, resolves for the household: %s" % (name, service, did))
        return ("%s refused, %s resolving" % (" ".join(proved["refused"]) or "nothing",
                                              " ".join(proved["kept"]) or "nothing"), notes, wrong)


def read_status(agh):
    """AdGuard's lists and Custom filtering rules, or Unread. Read from an error
    page they would be empty, and every list posted again as though it were new."""
    status = agh.read("/filtering/status")
    if not isinstance(status, dict) or "enabled" not in status:
        raise Unread("its blocklist status is not the JSON v1.0.3 serves")
    return status


def covers(client, host):
    """Whether a persistent client is HOST, by its address or a range."""
    return any(i == host or "/" in i and ipaddress.ip_address(host) in ipaddress.ip_network(i, strict=False)
               for i in client.get("ids") or [])


def user_rules(status):
    return [str(r) for r in status.get("user_rules") or []]


def tell(what, text):
    print("  %-8s %s" % (what, text))


def failed(text):
    """A FAILED line, what follows its first line under it, and one to count."""
    print("  FAILED   " + text.replace("\n", "\n           "), file=sys.stderr)
    return 1


def answered(code, raw):
    return "HTTP %03d %s" % (code, raw[:300].decode(errors="replace").strip() or "no response")


# --- the lists -------------------------------------------------------------------
def add_list(agh, name, url):
    """AdGuard v1.0.3 downloads the list inside this request, with a client that
    gives up after five minutes, and answers 200 "OK <n> rules" only once it
    holds the list. Every refusal is a 400 carrying the reason
    (internal/filtering/http.go L66-L183, internal/home/httpclient.go L74-L78 and
    web.go L44). So the wait outlasts AdGuard's own."""
    return agh.ask("POST", "/filtering/add_url", {"name": name, "url": url, "whitelist": False}, 320)


def switch_list(agh, held, on):
    data = {"name": held.get("name") or held["url"], "url": held["url"], "enabled": on}
    return agh.ask("POST", "/filtering/set_url", {"url": held["url"], "whitelist": False, "data": data}, 180)


def topic_lists(status, asked):
    """Each topic's list beside what AdGuard holds of it, and what it needs:
    nothing, or to be added, enabled or disabled."""
    held = {}
    for f in status.get("filters") or []:
        held.setdefault(f.get("url"), f)
    for r in asked.lists:
        f = held.get(r["url"])
        yield r, f, "add" if f is None else "" if f.get("enabled") is True else "enable"
    for r in asked.off:
        f = held.get(r["url"])
        if f and f.get("enabled") is True:
            yield r, f, "disable"


def converge_topic_lists(agh, engine, asked):
    """Each topic's list as ADGUARD_BLOCK gives it, judged by what AdGuard holds
    afterwards. How many failed, and whether any was written."""
    bad, wrote = 0, False
    for r, f, needs in topic_lists(read_status(agh), asked):
        named = "%s, for ADGUARD_BLOCK's %s" % (r["name"], r["topic"])
        if not needs:
            tell("present", named)
            continue
        code, raw = add_list(agh, r["name"], r["url"]) if needs == "add" else switch_list(agh, f, needs == "enable")
        engine.wrote()
        wrote = True
        if {t["topic"]: more for t, _, more in topic_lists(read_status(agh), asked)}.get(r["topic"]):
            bad += failed("to %s %s\n%s" % (needs, named, answered(code, raw)))
        elif needs == "disable":
            tell("disabled", "%s, as ADGUARD_BLOCK no longer names %s" % (r["name"], r["topic"]))
        elif needs == "enable":
            tell("enabled", named)
        else:
            tell("added", "%s (%s)" % (named, raw[:300].decode(errors="replace").removeprefix("OK ").strip()))
    return bad, wrote


def lists_verdict(status, asked):
    """check's lines on the topics' lists."""
    good, bad = [], []
    for r, f, needs in topic_lists(status, asked):
        if needs == "add":
            bad.append("AdGuard does not hold %s, the list for ADGUARD_BLOCK's %s: make reload adds it"
                       % (r["name"], r["topic"]))
        elif needs == "enable":
            bad.append("%s, the list for ADGUARD_BLOCK's %s, is disabled in AdGuard: make reload enables it, or "
                       "take %s from ADGUARD_BLOCK" % (r["name"], r["topic"], r["topic"]))
        elif needs == "disable":
            bad.append("AdGuard applies %s, though ADGUARD_BLOCK does not name %s: make reload disables it"
                       % (r["name"], r["topic"]))
        elif not f.get("rules_count"):
            bad.append("%s, the list for ADGUARD_BLOCK's %s, holds no rules: its last download failed"
                       % (r["name"], r["topic"]))
        else:
            good.append("%s (%s rules)" % (r["topic"], format(f["rules_count"], ",")))
    if bad:
        return ["FAIL  " + b for b in bad]
    return ["OK    AdGuard applies the list of each topic ADGUARD_BLOCK names, %s, and no other topic's"
            % ", ".join(good) if good else
            "OK    AdGuard applies no topic's list, as ADGUARD_BLOCK names no topic of one"]


def same(url):
    """An address as validate.sh compares them: scheme and host in any case,
    without a default port, query or fragment."""
    m = re.match(r"([A-Za-z][A-Za-z0-9+.-]*://[^/?#]*)([^?#]*)", url)
    if not m:
        return re.sub(r"[?#].*", "", url, flags=re.S)
    head = m.group(1).lower()
    for scheme, port in (("https://", ":443"), ("http://", ":80")):
        if head.startswith(scheme):
            head = head.removesuffix(port)
    return head + m.group(2)


def listed(status):
    """Every URL AdGuard holds. The AdGuard DNS filter is present at either
    address, enabled or not, so filter_1 is named whenever AdGuard holds either:
    a filter_1 deleted beside a copy at the source address, or that copy turned
    off, is not added back."""
    urls = {str(f.get("url", "")) for k in ("filters", "whitelist_filters") for f in status.get(k) or []}
    if {same(str(f.get("url", ""))) for f in status.get("filters") or []} & {same(FILTER_1), same(DNS_FILTER_SOURCE)}:
        urls.add(FILTER_1)
    return urls


def second_copies(status):
    """Each enabled copy of the AdGuard DNS filter at its source address while
    filter_1 is enabled. Never the other way round: a filter_1 disabled on
    purpose leaves the other copy as the list."""
    on = [f for f in status.get("filters") or [] if f.get("enabled") is True]
    if not any(same(f["url"]) == same(FILTER_1) for f in on):
        return []
    return [f for f in on if same(f["url"]) == same(DNS_FILTER_SOURCE)]


def converge_lists(agh, engine):
    """filters.tsv's lists added where AdGuard holds none at their address, and a
    second copy of filter_1 disabled. The counts of each: added, already
    present, disabled, failed, and copies not disabled."""
    held = listed(read_status(agh))
    added = present = disabled = bad = undone = 0
    for _, line in lines(os.path.join(CONFIG, "filters.tsv")):
        name, _, url = line.partition("\t")
        if not url:
            print("  malformed line: " + name, file=sys.stderr)
            bad += 1
        elif url in held:
            tell("present", name)
            present += 1
        else:
            code, raw = add_list(agh, name, url)
            engine.wrote()
            said = raw[:300].decode(errors="replace").strip()
            if code == 200 and said.startswith("OK "):
                tell("added", "%s (%s)" % (name, said.removeprefix("OK ")))
                added += 1
            # Cut off before its answer: judged by what AdGuard holds.
            elif code // 100 != 4 and url in listed(read_status(agh)):
                tell("added", "%s (HTTP %03d, but AdGuard now holds it)" % (name, code))
                added += 1
            else:
                bad += failed("%s\n%s" % (name, answered(code, raw)))
    # Disabling is a filter write that unloads the copy and downloads nothing
    # (internal/filtering/filter.go L146-L160), and a disabled list is neither
    # refreshed nor loaded (L286, L680).
    for f in second_copies(read_status(agh)):
        copy = "%s at %s, a second copy of filter_1" % (f.get("name") or "AdGuard DNS filter", f["url"])
        code, raw = switch_list(agh, f, False)
        engine.wrote()
        if f["url"] in [c["url"] for c in second_copies(read_status(agh))]:
            undone += failed("to disable %s\n%s" % (copy, answered(code, raw)))
        else:
            tell("disabled", copy)
            disabled += 1
    return added, present, disabled, bad, undone


# --- the blocked services --------------------------------------------------------
def write_services(agh, current, want):
    """What AdGuard holds of the household's blocked services once they are as
    ADGUARD_BLOCK gives them, their schedule kept, and whether they were already.
    A Fault where AdGuard did not take them."""
    if sorted(current.get("ids") or []) == want:
        return current, True
    body = {"ids": want, **({"schedule": current["schedule"]} if current.get("schedule") else {})}
    code, raw = agh.ask("PUT", "/blocked_services/update", body)
    now = agh.read("/blocked_services/get")
    if code != 200 or sorted(now.get("ids") or []) != want:
        raise Fault(answered(code, raw))
    return now, False


def services_verdict(asked, current, want):
    held = set(current.get("ids") or [])
    if held == set(want):
        if not held:
            return "OK    AdGuard blocks no service for the household, as %s gives" % asked.value
        return ("OK    AdGuard blocks %d service%s for the household, as %s gives%s"
                % (len(held), "" if len(held) == 1 else "s", asked.value,
                   ", paused at the times its schedule sets" if scheduled(current.get("schedule")) else ""))
    extra, missing = sorted(held - set(want)), sorted(set(want) - held)
    apart = ["it blocks %s, which it does not name" % ", ".join(extra)] if extra else []
    apart += ["it lets through %s" % ", ".join(missing)] if missing else []
    return ("FAIL  AdGuard's blocked services are not what %s gives (%s): changed on its Blocked services page, "
            "or .env since. make reload sets them" % (asked.value, " and ".join(apart)))


# --- the work network's client -----------------------------------------------------
class Client:
    """The persistent client this owns, by its name: made while WORK_SUBNET is
    set, and removed once it is empty. Its own settings, not the household's:
    rules on, so the block reaches it, and safe browsing, parental control, safe
    search and blocked services off, as the exception lifts the lists. The query
    log and the statistics ignore it. Its tags, upstreams and schedule are left
    as they are."""
    NAME = "Work network"

    def __init__(self, subnet, answer):
        self.subnet = subnet
        self.want = {"ids": [subnet], "use_global_settings": False, "filtering_enabled": True,
                     "parental_enabled": False, "safebrowsing_enabled": False,
                     "use_global_blocked_services": False, "blocked_services": [],
                     "ignore_querylog": True, "ignore_statistics": True}
        clients = answer.get("clients") or []
        self.mine = next((c for c in clients if c.get("name") == self.NAME), None)
        self.taken = next((c.get("name") for c in clients
                           if c is not self.mine and subnet and subnet in (c.get("ids") or [])), None)

    def fits(self):
        return (all((self.mine.get(k) or []) == v if k == "blocked_services" else self.mine.get(k) == v
                    for k, v in self.want.items()) and not (self.mine.get("safe_search") or {}).get("enabled"))

    def needs(self):
        """The call that puts the client right and its body, or nothing."""
        if not self.subnet:
            return ("delete", {"name": self.NAME}) if self.mine else None
        if self.mine is None:
            engines = ("bing", "duckduckgo", "ecosia", "google", "pixabay", "yandex", "youtube")
            return "add", dict(self.want, name=self.NAME, tags=[], upstreams=[],
                               safe_search=dict.fromkeys(("enabled",) + engines, False))
        if self.fits():
            return None
        safe = dict(self.mine.get("safe_search") or {}, enabled=False)
        return "update", {"name": self.NAME, "data": dict(self.mine, **self.want, safe_search=safe)}

    def verdict(self):
        if self.taken:
            return ("FAIL  the persistent client %r holds WORK_SUBNET %s, so the work network's lookups follow its "
                    "settings: take the range from it, then make reload" % (self.taken, self.subnet))
        needs = self.needs()
        if not needs:
            return self.mine and ("OK    AdGuard's persistent client %r holds the work network %s, out of the query "
                                  "log and statistics, with nothing of the household's but its rules"
                                  % (self.NAME, self.subnet))
        return "FAIL  " + {
            "delete": "AdGuard still holds the persistent client %r, though WORK_SUBNET is empty: make reload "
                      "removes it" % self.NAME,
            "add": "AdGuard has no persistent client for the work network %s, so its lookups fill the query log and "
                   "meet the household's safe browsing: make reload makes it" % self.subnet,
            "update": "AdGuard's persistent client %r is not as WORK_SUBNET gives it: edited in its UI: make reload "
                      "puts it right" % self.NAME}[needs[0]]


def converge_client(agh, subnet):
    """Judged by what AdGuard holds afterwards. 1 where it failed."""
    what = "the work network's client"
    try:
        client = Client(subnet, agh.read("/clients"))
        if client.taken:
            return failed("%s: the persistent client %r already holds WORK_SUBNET %s, and AdGuard lets no two clients "
                          "share one: take it from that client, then make reload" % (what, client.taken, subnet))
        needs = client.needs()
        if needs:
            code, raw = agh.ask("POST", "/clients/" + needs[0], needs[1])
            if code != 200 or Client(subnet, agh.read("/clients")).needs():
                return failed("%s: %s" % (what, answered(code, raw)))
    except Unread as why:
        return failed("%s: reading AdGuard's clients: %s" % (what, why))
    if subnet:
        tell({"add": "added", "update": "replaced"}[needs[0]] if needs else "present",
             "%s, %s, out of the query log and statistics" % (what, subnet))
    elif needs:
        tell("removed", what + ", now that WORK_SUBNET is empty")
    else:
        tell("none", what + ": WORK_SUBNET is empty")
    return 0


# --- the modes ----------------------------------------------------------------------
def write_rules(agh, engine, blocks):
    """Every block put where it belongs in one write, as AdGuard loads its whole
    engine again after each: what became of each block, or the Fault that kept it
    as it was. The rules around them are left as they are, read afresh, as an
    edit made while a list was downloading would be lost."""
    rules, became = user_rules(read_status(agh)), {}
    for b in blocks:
        try:
            at = b.place(rules)
        except Fault as why:
            became[b] = why
            continue
        if (rules[at] if at else []) == b.rules:
            became[b] = "present" if b.rules else "none"
        elif at:
            became[b] = "replaced" if b.rules else "removed"
            rules[at] = b.rules
        else:
            became[b] = "added"
            rules += b.rules
    written = [b for b in blocks if became[b] in ("added", "replaced", "removed")]
    if written:
        code, raw = agh.ask("POST", "/filtering/set_rules", {"rules": rules}, 60)
        engine.wrote()
        now = user_rules(read_status(agh))
        for b in written:
            if code != 200 or b.held(now) != b.rules:
                became[b] = Fault(answered(code, raw))
    return became


def converge(agh, asked, blocks):
    """The topics' lists, the blocked services, the blocks and the work network's
    client, each written, then judged by what AdGuard holds and answers. The lists
    and services follow ADGUARD_BLOCK only once AdGuard's catalogue knows each of
    its words, so a mistyped word changes neither. How many failed."""
    engine, bad, services = Engine(agh, True), 0, None
    try:
        want, probes = asked.services(agh.read("/blocked_services/all"))
    except (Fault, Unread) as why:
        bad += failed("the topics' lists and the blocked services, left as they were: %s" % why)
    else:
        bad, listed_now = converge_topic_lists(agh, engine, asked)
        try:
            services = write_services(agh, agh.read("/blocked_services/get"), want)
        except (Fault, Unread) as why:
            bad += failed("the blocked services: %s" % why)
    became = write_rules(agh, engine, blocks)
    if services:
        current, already = services
        proved, notes, wrong = engine.services(probes, pausing(current.get("schedule")), listed_now or not already)
        if wrong:
            bad += failed("\n".join(["the blocked services are set, but not working:"] + wrong))
        else:
            tell("present" if already else "set", "the blocked services: %d for the household, %s" % (len(want), proved))
            for note in notes:
                print("           note: " + note)
    for b in blocks:
        now, what = became[b], b.label + " rules"
        if isinstance(now, Fault):
            bad += failed("%s: %s" % (what, now))
        elif now == "none":
            tell(now, "%s: %s" % (what, b.unset))
        elif now == "removed":
            tell(now, "%s, now that %s" % (what, b.unset))
        else:
            why = engine.fails(b, now != "present")
            if why:
                bad += failed("%s are %s, but not working:\n%s" % (what, now, why))
            else:
                tell(now, "%s: %s" % (what, b.said(b.gives)))
    return bad + converge_client(agh, os.environ.get("WORK_SUBNET", ""))


def check(agh, asked, blocks):
    """OK, FAIL and note lines on what converge writes, for smoke.sh to relay."""
    engine = Engine(agh, False)
    try:
        status = read_status(agh)
    except Unread as why:
        print("FAIL  could not read AdGuard's lists and rules: %s" % why)
        status = None
    else:
        print("\n".join(lists_verdict(status, asked)))
    try:
        want, probes = asked.services(agh.read("/blocked_services/all"))
        current = agh.read("/blocked_services/get")
    except (Fault, Unread) as why:
        print("FAIL  the blocked services were not checked: %s" % why)
    else:
        print(services_verdict(asked, current, want))
        proved, notes, wrong = engine.services(probes, pausing(current.get("schedule")), False)
        if wrong:
            print("\n".join("FAIL  " + w for w in wrong))
        else:
            print("\n".join(["OK    AdGuard answers the household as ADGUARD_BLOCK gives: " + proved]
                            + ["note  " + n for n in notes]))
    for b in blocks if status else []:
        try:
            mine = b.held(user_rules(status))
        except Fault as why:
            print("FAIL  %s" % why)
            continue
        said = b.verdict(mine)
        if said:
            print(said)
        if b.rules and mine == b.rules:
            why = engine.fails(b, False)
            print("FAIL  " + why.replace("\n", " ") if why else "OK    AdGuard " + b.said(b.works))
    try:
        said = Client(os.environ.get("WORK_SUBNET", ""), agh.read("/clients")).verdict()
    except Unread as why:
        said = "FAIL  could not read AdGuard's clients: %s" % why
    if said:
        print(said)


def everything(agh, asked, blocks):
    added, present, disabled, bad, undone = converge_lists(agh, Engine(agh, True))
    unruled = converge(agh, asked, blocks)
    print("\n%d added, %d already present, %d disabled, %d failed."
          % (added, present, disabled, bad + undone + bool(unruled)))
    if added:
        print("""
AdGuard downloaded each list as it was added, and the counts above are its own.
These lists total roughly 65 MB of rules, most of it HaGeZi's Threat
Intelligence Feeds. Watch AdGuard's memory on a 4 GB Pi.""")
    if disabled:
        print("""
AdGuard holds the AdGuard DNS filter as filter_1. Each copy at the list's
source address, which filters.tsv named until October 2026, is disabled now
and may be deleted in Filters, DNS blocklists: nothing adds one back.""")
    if bad:
        print("""
AdGuard refuses a list it cannot download, so a FAILED list is not loaded.
Check that its URL is still live and that the Pi reaches it, then run this again.""", file=sys.stderr)
    if undone:
        print("""
AdGuard may still load the AdGuard DNS filter twice: as filter_1, and at
%s.
Disable the second in Filters, DNS blocklists, or run this again.""" % DNS_FILTER_SOURCE, file=sys.stderr)
    return bad + undone + unruled


# --- the vacuum's report --------------------------------------------------------------
def when(stamp):
    """An RFC 3339 time, AdGuard's nanoseconds cut to what Python reads."""
    return datetime.datetime.fromisoformat(re.sub(r"(\.\d{6})\d+", r"\1", stamp.replace("Z", "+00:00")))


def shown(moment):
    return moment.astimezone().strftime("%Y-%m-%d %H:%M")


def log_entries(agh, host, since):
    """HOST's queries from the query log, newest first, until SINCE or the log's
    end. A quoted term matches an address whole
    (internal/querylog/searchcriterion.go L66-L79), and each page continues from
    the oldest entry the last one read (search.go L145-L172). It names no limit:
    AdGuard then answers 500 entries a page and reads at most 50,000 of the log
    for them (searchparams.go L11-L15, search.go L229). From v1.0.1, a limit or an
    offset lifts that bound, so a page short of 500 reads to the end of the log
    (http.go L349-L366)."""
    query = {"search": '"%s"' % host}
    for _ in range(400):
        page = agh.read("/querylog?" + urllib.parse.urlencode(query), 120)
        for e in page.get("data") or []:
            if e.get("client") == host and when(e["time"]) >= since:
                yield e
        oldest = page.get("oldest") or ""
        if not oldest or oldest == query.get("older_than") or when(oldest) < since:
            return
        query["older_than"] = oldest


def report(agh, vacuum, days):
    """What the vacuum asked AdGuard over the last DAYS days, name by name."""
    host = vacuum.at
    config, clients = agh.read("/querylog/config"), agh.read("/clients").get("clients") or []
    since = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=days)
    asked, times = {}, []
    for e in log_entries(agh, host, since):
        t, reason = when(e["time"]), e.get("reason", "")
        rule = ([str(r.get("text", "")) for r in e.get("rules") or []] or [""])[0]
        did = ("refused, its rule" if reason == "FilteredBlackList" and rule.startswith("*$client=%s," % host)
               else "refused, a list" if reason.startswith("Filtered") else "answered")
        name = str((e.get("question") or {}).get("name", "")).lower().rstrip(".")
        count, last, said = asked.get(name, (0, t, did))
        asked[name] = (count + 1, max(t, last), did if t >= last else said)
        times.append(t)
    if not asked:
        print("AdGuard's query log holds no query from %s in the last %s days. Why it may not:" % (host, days))
        if config.get("enabled") is False:
            print("  - the query log is off (Settings, General settings)")
        if config.get("anonymize_client_ip"):
            print("  - it anonymises client addresses, so no entry names %s" % host)
        for c in clients:
            if covers(c, host) and c.get("ignore_querylog"):
                print("  - the persistent client %r keeps its queries out of the log" % c.get("name"))
        print("  - the robot is not at %s, or asks another resolver (docs/09-iot.md section 8.2)" % host)
        return
    print("What %s asked AdGuard, %s to %s: %d queries for %d names."
          % (host, shown(min(times)), shown(max(times)), len(times), len(asked)))
    for title, listed_too in (("Not in vacuum.txt, so refused it while its rules are on:", False),
                              ("In vacuum.txt, so allowed:", True)):
        rows = sorted((-count, name, last, did) for name, (count, last, did) in asked.items()
                      if any(name == n or name.endswith("." + n) for n in vacuum.named) == listed_too)
        print("\n" + title)
        if not rows:
            print("  none")
            continue
        print("  %7s  %-16s  %-17s  %s" % ("queries", "last asked", "last answer", "name"))
        for count, name, last, did in rows:
            print("  %7d  %-16s  %-17s  %s" % (-count, shown(last), did, name or "(the root)"))
    print("\nA name the robot needs, and is refused, goes in config/static/adguard/vacuum.txt,")
    print("and make reload writes it. 'refused, a list' is a blocklist's, which an exception")
    print("in vacuum.txt overrides for the robot alone.")
    kept = config.get("interval")
    if isinstance(kept, (int, float)) and kept < days * 86400000:
        print("AdGuard keeps %g days of query log, fewer than the %s asked for." % (kept / 86400000, days))


# --- the sign-in ------------------------------------------------------------------------
# AdGuard v1.0.3 answers a login four ways: 302 before its setup wizard, when
# every path but the wizard's redirects to it, 403 for a wrong name or password,
# 429 once an address has failed five times, for block_auth_min (15 minutes by
# default), and 200 with a session cookie.
def refusal_of(code, url):
    return {
        0: "Could not reach AdGuard at %s. Its admin interface must listen on\n"
           "port 3000, the port Traefik, the healthcheck and every script use." % url,
        302: "AdGuard's setup wizard has not been run, so there is no account yet. This\n"
             "script configures blocklists, not the instance: run the wizard first\n"
             "(docs/01-install.md, Post-install), then this again.",
        403: "AdGuard refused ADGUARD_USER and ADGUARD_PASSWORD: they are not the account the\n"
             "setup wizard created. The name is case-sensitive. make validate names any .env\n"
             "line that the scripts read differently from what was typed. A forgotten\n"
             "password is set anew in AdGuard's own file (docs/01-install.md, Post-install,\n"
             "step 1).",
        429: "AdGuard is refusing logins from this host after five failures, for 15 minutes by default. "
             "Correct the values, wait, then run this again.",
    }.get(code, "Unexpected response from AdGuard login: HTTP %03d" % code)


def main(mode):
    sys.stdout.reconfigure(line_buffering=True)
    days = os.environ.get("DAYS") or "7"
    try:
        vacuum, work = Vacuum(), Work()
        blocks = [vacuum, Television(), Quest(), work, Media()]
        if mode == "print-rules":
            for b in blocks:
                for rule in b.rules:
                    print(rule)
            return 0
        asked = Asked(os.environ["ADGUARD_BLOCK"])
        blocks.append(Topics(asked, work))
    except Fault as why:
        if mode == "check":
            print("FAIL  %s" % why)
            return 0
        print(why, file=sys.stderr)
        return 1
    if mode == "print-topics":
        print(asked.printed(blocks[-1].rules))
        return 0
    if mode == "report":
        if not vacuum.at:
            print("IOT_VACUUM_HOST is empty: set it in .env to the robot's reserved address (docs/09-iot.md\n"
                  "section 8.2, step 6). The report reads the query log alone, so it can run before make reload.",
                  file=sys.stderr)
            return 1
        if not re.fullmatch(r"[1-9][0-9]{0,3}", days):
            print("DAYS is a whole number of days, such as 7.", file=sys.stderr)
            return 2
    url = os.environ["ADGUARD_URL"]
    agh = AdGuard(url)
    try:
        code, _ = agh.sign_in(os.environ["ADGUARD_USER"], os.environ["ADGUARD_PASSWORD"])
        if code != 200 and mode == "check":
            print("FAIL  AdGuard refused the login with HTTP %03d, so its rules were not read: make "
                  "adguard-filters says why" % code)
            return 0
        if code != 200:
            print(refusal_of(code, url), file=sys.stderr)
            return 1
        if mode == "check":
            check(agh, asked, blocks)
        elif mode == "report":
            report(agh, vacuum, int(days))
        else:
            return bool((everything if mode == "all" else converge)(agh, asked, blocks))
        return 0
    except Unread as why:
        print("Could not read AdGuard: %s" % why, file=sys.stderr)
        return 1
    except (AttributeError, KeyError, TypeError) as why:
        # smoke.sh drops what --check says on its stderr, a traceback among it.
        if mode != "check":
            raise
        print("FAIL  an answer of AdGuard's is not the JSON v1.0.3 serves, so its check ended early: %r" % why)
        return 0
    finally:
        agh.sign_out()


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except KeyboardInterrupt:
        sys.exit(130)
