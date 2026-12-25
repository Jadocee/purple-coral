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
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

usage() { echo "Usage: $0 [--rules | --check | --report | --print-rules | --print-topics]" >&2; exit 2; }
MODE=all
case "${1:-}" in
  "") ;;
  --rules) MODE=rules ;;
  --check) MODE=check ;;
  --report) MODE=report ;;
  --print-rules) MODE=print ;;
  --print-topics) MODE=topics ;;
  *) usage ;;
esac
[[ $# -le 1 ]] || usage

load_env "${ROOT}/.env"

LISTS="${ROOT}/config/static/adguard/filters.tsv"
TOPICS="${ROOT}/config/static/adguard/topics.tsv"
NAMES="${ROOT}/config/static/adguard/vacuum.txt"
TV_NAMES="${ROOT}/config/static/adguard/tv.txt"
QUEST_NAMES="${ROOT}/config/static/adguard/quest.txt"
WORK_NAMES="${ROOT}/config/static/adguard/work.txt"
MEDIA_NAMES="${ROOT}/config/static/adguard/media.txt"
for f in "${LISTS}" "${TOPICS}" "${NAMES}" "${TV_NAMES}" "${QUEST_NAMES}" "${WORK_NAMES}" "${MEDIA_NAMES}"; do
  [[ -f "${f}" ]] || { echo "Missing ${f}" >&2; exit 1; }
done

# A .env from before ADGUARD_BLOCK takes .env.example's topics, so an existing
# house gets the default a new one does. Set empty, it blocks nothing.
if [[ -z "${ADGUARD_BLOCK+set}" ]]; then
  ADGUARD_BLOCK="$(sed -n 's/^ADGUARD_BLOCK=//p' "${ROOT}/.env.example" 2>/dev/null)"
fi

# The two blocks, their reading back, and the vacuum's report. AdGuard v1.0.3's
# urlfilter (v0.23.4) decides among the rules that match a name by
# $important first, then by exception over block (rules/network.go
# L440-L495), so the block refuses the vacuum everything, ahead of any
# exception anyone else's rules make, and each name of vacuum.txt is an
# important exception, which outranks it. An exception is what lets a name
# through whatever it is a CNAME for: AdGuard checks the targets in an answer
# against the rules unless an exception allowed the question
# (internal/dnsforward/process.go L562-L564, filter.go L132-L136), and
# Roborock's brokers are CNAMEs for AWS. $denyallow, the other way to write
# it, leaves the question to no rule, so the targets meet the block. A
# rule's pattern of '*' passes urlfilter's check of rules too wide to load
# only with a restriction such as $client (rules/network.go L295-L327).
# The work network's block turns that round: an exception for its whole
# range, so no household list refuses it anything, and each name of work.txt
# an important block, which outranks the exception. $client takes the range
# as written, and AdGuard matches a client's address inside it (proved on
# v1.0.3's check_host: docs/10-work-devices.md section 10). The Quest's block
# is the television's with important exceptions of its own: each name of
# quest.txt marked @@ sits under a name it refuses, and is answered the Quest
# by the exception's rank, the CNAMEs that end in it too. The media VM's
# block is important exceptions alone, so a name of media.txt is answered
# that VM whatever any list or household rule refuses.
RULES_PY="$(cat <<'PY'
import datetime, glob, ipaddress, json, os, re, sys

BLOCKS = {
    "vacuum": ("! BEGIN selfhost-gateway vacuum", "! END selfhost-gateway vacuum",
               "! Written from IOT_VACUUM_HOST and config/static/adguard/vacuum.txt by the gateway's "
               "make reload, which undoes an edit here (docs/09-iot.md section 8.3)"),
    "work": ("! BEGIN selfhost-gateway work", "! END selfhost-gateway work",
             "! Written from WORK_SUBNET and config/static/adguard/work.txt by the gateway's "
             "make reload, which undoes an edit here (docs/10-work-devices.md section 7)"),
    "tv": ("! BEGIN selfhost-gateway tv", "! END selfhost-gateway tv",
           "! Written from TV_HOST and config/static/adguard/tv.txt by the gateway's "
           "make reload, which undoes an edit here (docs/09-iot.md section 6)"),
    "quest": ("! BEGIN selfhost-gateway quest", "! END selfhost-gateway quest",
              "! Written from QUEST_HOST and config/static/adguard/quest.txt by the gateway's "
              "make reload, which undoes an edit here (docs/decisions.md, The Quest is refused "
              "Meta's shared CDN)"),
    "media": ("! BEGIN selfhost-gateway media", "! END selfhost-gateway media",
              "! Written from VM_MEDIA_HOST and config/static/adguard/media.txt by the gateway's "
              "make reload, which undoes an edit here (docs/decisions.md, The media VM resolves "
              "the names its own scripts call)"),
    "topics": ("! BEGIN selfhost-gateway topics", "! END selfhost-gateway topics",
               "! Written from ADGUARD_BLOCK and config/static/adguard/topics.tsv by the gateway's "
               "make reload, which undoes an edit here (docs/decisions.md, The household's blocked "
               "topics follow .env)"),
}
WHOSE = {"vacuum": "the vacuum's", "work": "the work network's", "tv": "the television's",
         "quest": "the Quest's", "media": "the media VM's", "topics": "the household's topics'"}
WHO = {"vacuum": "the vacuum", "work": "the work network", "tv": "the television", "quest": "the Quest",
       "media": "the media VM"}
VAR = {"vacuum": "IOT_VACUUM_HOST", "work": "WORK_SUBNET", "tv": "TV_HOST", "quest": "QUEST_HOST",
       "media": "VM_MEDIA_HOST"}
EMPTY = {"vacuum": "the vacuum would resolve nothing, its cloud included",
         "work": "the work network would be refused nothing",
         "tv": "the television would be refused nothing",
         "quest": "the Quest would be refused nothing",
         "media": "the media VM would be let past no list",
         "topics": "its topic would refuse the household nothing"}
LABEL = re.compile(r"(?!-)[a-z0-9-]{1,63}(?<!-)")
TOPIC = re.compile(r"! ADGUARD_BLOCK's ([a-z0-9_]+): ")


def names(path, kind, keeps=False):
    """A names file's names, in order, or exit 1 naming each line it cannot take.
    With keeps, a line may begin @@ for a name kept under one the file names,
    and the two come back apart: (named, kept)."""
    out, kept, problems = [], [], []
    with open(path, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            line = raw.split("#", 1)[0].strip()
            if not line:
                continue
            into = out
            if keeps and line.startswith("@@"):
                line, into = line[2:], kept
            labels = line.split(".")
            if (len(line) > 253 or len(labels) < 2 or labels[-1].isdigit()
                    or not all(LABEL.fullmatch(l) for l in labels)):
                problems.append("line %d, %r, is not a host name in lower case, such as example.com" % (n, line))
            elif line in out or line in kept:
                problems.append("line %d names %s again" % (n, line))
            else:
                into.append(line)
    for group, mark in ((out, ""), (kept, "@@")):
        for name in group:
            above = [o for o in group if name.endswith("." + o)]
            if above:
                problems.append("%s%s is under %s%s, which already covers it" % (mark, name, mark, above[0]))
    for name in kept:
        if not any(name.endswith("." + o) for o in out):
            problems.append("@@%s is under no name the file refuses, so keeping it would only lift the "
                            "household's lists for it" % name)
    if not out and not problems:
        problems.append("it names nothing, so " + EMPTY[kind])
    if problems:
        sys.exit("config/static/adguard/%s: %s" % (os.path.basename(path), "; ".join(problems)))
    return (out, kept) if keeps else out


def block(kind, path, value):
    return {"vacuum": vacuum, "work": work, "tv": tv, "quest": quest, "media": media,
            "topics": topics}[kind](path, value)


def plain(kind, host, example):
    try:
        ok = str(ipaddress.IPv4Address(host)) == host
    except ValueError:
        ok = False
    if not ok:
        sys.exit("%s %r is not an IPv4 address written as four plain numbers, such as %s"
                 % (VAR[kind], host, example))


def vacuum(path, host):
    allowed = names(path, "vacuum")
    if not host:
        return []
    plain("vacuum", host, "192.168.30.20")
    begin, end, note = BLOCKS["vacuum"]
    return ([begin, note, "*$client=%s,important" % host]
            + ["@@||%s^$client=%s,important" % (n, host) for n in allowed] + [end])


def work(path, subnet):
    refused = names(path, "work")
    if not subnet:
        return []
    try:
        net = ipaddress.IPv4Network(subnet)
        ok = str(net) == subnet and net.prefixlen <= 30
    except ValueError:
        ok = False
    if not ok:
        sys.exit("WORK_SUBNET %r is not an IPv4 network of four addresses or more, its host bits clear "
                 "and written as four plain numbers and a prefix, such as 192.168.40.0/24" % subnet)
    begin, end, note = BLOCKS["work"]
    return ([begin, note, "@@*$client=%s" % subnet]
            + ["||%s^$client=%s,important" % (n, subnet) for n in refused] + [end])


def tv(path, host):
    refused = names(path, "tv")
    if not host:
        return []
    plain("tv", host, "192.168.1.40")
    begin, end, note = BLOCKS["tv"]
    return [begin, note] + ["||%s^$client=%s,important" % (n, host) for n in refused] + [end]


def quest(path, host):
    refused, kept = names(path, "quest", keeps=True)
    if not host:
        return []
    plain("quest", host, "192.168.1.41")
    begin, end, note = BLOCKS["quest"]
    return ([begin, note] + ["||%s^$client=%s,important" % (n, host) for n in refused]
            + ["@@||%s^$client=%s,important" % (n, host) for n in kept] + [end])


def media(path, host):
    kept = names(path, "media")
    if not host:
        return []
    plain("media", host, "192.168.0.22")
    begin, end, note = BLOCKS["media"]
    return [begin, note] + ["@@||%s^$client=%s,important" % (n, host) for n in kept] + [end]


def topics(path, value):
    """The household's block, from TOPICS_PY's resolve: every names file read, the
    rules written for those ADGUARD_BLOCK names. Plain rules, so the work network's
    exception outranks them, and an exception the household makes too."""
    out, seen = [], set()
    for t in json.loads(value).get("files") or []:
        refused = names(os.path.join(path, t["file"]), "topics")
        if t["on"]:
            out.append("! ADGUARD_BLOCK's %s: %s" % (t["topic"], t["name"]))
            out += ["||%s^" % n for n in refused if n not in seen]
            seen.update(refused)
    if not out:
        return []
    begin, end, note = BLOCKS["topics"]
    return [begin, note] + out + [end]


def words(xs):
    return ", ".join(xs[:-1]) + " and " + xs[-1] if len(xs) > 1 else "".join(xs)


def held(path, kind):
    """AdGuard's user rules, and where a block lies in them: (rules, start, end)."""
    with open(path) as f:
        d = json.load(f)
    # An instance with no rules answers null, as Go writes an empty slice.
    if not isinstance(d, dict) or not isinstance(d.get("user_rules") or [], list):
        raise ValueError
    rules = [str(r) for r in d.get("user_rules") or []]
    begin, end, _ = BLOCKS[kind]
    starts = [i for i, r in enumerate(rules) if r.strip().startswith(begin)]
    ends = [i for i, r in enumerate(rules) if r.strip() == end]
    if not starts and not ends:
        return rules, None, None
    if len(starts) == 1 and len(ends) == 1 and starts[0] < ends[0]:
        return rules, starts[0], ends[0]
    raise LookupError("AdGuard's Custom filtering rules hold %d BEGIN and %d END marks of %s "
                      "block, not one of each in that order: put them right in Filters, Custom "
                      "filtering rules, then run this again" % (len(starts), len(ends), WHOSE[kind]))


def address(lines):
    for line in lines:
        m = re.search(r"\$client=([0-9./]+)(?:,|$)", line)
        if m:
            return m.group(1)
    return "an address"


def counted(want):
    """The names a block holds: one rule each."""
    return sum(1 for r in want if r.startswith(("||", "@@||")))


def verdict(kind, want, mine):
    """held's OK or FAIL line for one block, or nothing for one that is rightly absent."""
    n = counted(want)
    if kind == "topics":
        return topical(want, mine, n)
    if mine == want:
        if not want:
            return ""
        if kind == "vacuum":
            return ("OK    AdGuard holds the vacuum's rules for %s: every name refused it but %d, "
                    "and those under them" % (address(want), n))
        if kind == "tv":
            return ("OK    AdGuard holds the television's rules for %s: %d name%s refused it, "
                    "whatever the household's lists and exceptions say" % (address(want), n, "" if n == 1 else "s"))
        if kind == "quest":
            kept = sum(1 for r in want if r.startswith("@@||"))
            return ("OK    AdGuard holds the Quest's rules for %s: %d name%s refused it and %d kept, "
                    "whatever the household's lists and exceptions say"
                    % (address(want), n - kept, "" if n - kept == 1 else "s", kept))
        if kind == "media":
            return ("OK    AdGuard holds the media VM's rules for %s: %d name%s answered it, "
                    "whatever the household's lists and rules say" % (address(want), n, "" if n == 1 else "s"))
        return ("OK    AdGuard holds the work network's rules for %s: %d name%s refused it, and "
                "no household list" % (address(want), n, "" if n == 1 else "s"))
    what = VAR[kind]
    if not want:
        return ("FAIL  AdGuard still holds %s rules, for %s, though %s is empty: make reload removes "
                "them" % (WHOSE[kind], address(mine), what))
    if not mine:
        if kind == "vacuum":
            return ("FAIL  AdGuard holds no rules for the vacuum at %s, so it resolves anything: "
                    "make reload writes them" % address(want))
        if kind == "tv":
            return ("FAIL  AdGuard holds no rules for the television at %s, so it resolves what "
                    "the household's lists let through of tv.txt: make reload writes them" % address(want))
        if kind == "quest":
            return ("FAIL  AdGuard holds no rules for the Quest at %s, so it can fetch its system "
                    "updates: make reload writes them" % address(want))
        if kind == "media":
            return ("FAIL  AdGuard holds no rules for the media VM at %s, so the household's lists "
                    "refuse it what they refuse of media.txt, Mullvad's API among them: make reload "
                    "writes them" % address(want))
        return ("FAIL  AdGuard holds no rules for the work network %s, so it resolves work.txt's "
                "names and meets the household's lists: make reload writes them" % address(want))
    return ("FAIL  AdGuard's rules for %s are not what %s and %s.txt give: edited in its UI, or either "
            "changed since: make reload writes them" % (WHO[kind], what, kind))


def topical(want, mine, n):
    named = lambda lines: [m.group(1) for r in lines for m in [TOPIC.match(r)] if m]
    said = lambda lines: words(named(lines))
    if mine == want:
        if not want:
            return ""
        return ("OK    AdGuard holds the household's rules for ADGUARD_BLOCK's %s: %d name%s refused it, "
                "and those under them" % (said(want), n, "" if n == 1 else "s"))
    if not want:
        return ("FAIL  AdGuard still holds the household's rules for %s, though ADGUARD_BLOCK names no "
                "topic of a names file: make reload removes them" % (said(mine) or "its topics"))
    if not mine:
        return ("FAIL  AdGuard holds no rules for ADGUARD_BLOCK's %s, so the household resolves %s "
                "names: make reload writes them" % (said(want), "its" if len(named(want)) == 1 else "their"))
    return ("FAIL  AdGuard's rules for ADGUARD_BLOCK's %s are not what topics.tsv and its names files "
            "give: edited in its UI, or either changed since: make reload writes them" % said(want))


def main(argv):
    cmd = argv[1]
    if cmd == "block":
        print(json.dumps(block(argv[2], argv[3], argv[4])))
        return 0
    if cmd in ("merge", "held"):
        kind, want = argv[2], json.loads(argv[4])
        try:
            rules, start, end = held(argv[3], kind)
        except LookupError as e:
            print(e)
            return 3
        except (OSError, ValueError):
            return 1
        mine = rules[start:end + 1] if start is not None else []
        if cmd == "merge":
            if mine == want:
                print("present" if want else "none")
                return 0
            if start is None:
                new, kind = rules + want, "added"
            else:
                new, kind = rules[:start] + want + rules[end + 1:], "replaced" if want else "removed"
            print("%s\t%s" % (kind, json.dumps({"rules": new})))
            return 0
        said = verdict(kind, want, mine)
        if said:
            print(said)
        return 0 if mine == want else 1
    if cmd == "judge":
        # A check_host answer: "ok", or what AdGuard did instead.
        with open(argv[2]) as f:
            d = json.load(f)
        reason, want_rule = d.get("reason", ""), argv[4]
        texts = [str(r.get("text", "")) for r in d.get("rules") or [] if isinstance(r, dict)]
        first = texts[0] if texts else ""
        if argv[3] == "refused":
            good = reason == "FilteredBlackList" and first == want_rule
        elif argv[3] == "allowed":
            good = reason == "NotFilteredWhiteList" or reason.startswith("Rewritten")
        elif argv[3] == "excepted":
            good = reason == "NotFilteredWhiteList" and first == want_rule
        elif argv[3] == "ruled":
            good = reason == "FilteredBlackList" and want_rule in texts
        elif argv[3] == "blocked":
            good = reason.startswith("Filtered")
        elif argv[3] == "kept":
            good = not reason.startswith("Filtered")
        else:
            good = not re.search(r"\$client=%s(,|$)" % re.escape(want_rule), first)
        print("ok" if good else "%s%s" % (reason or "no answer", (" by " + first) if first else ""))
        return 0
    if cmd == "oldest":
        # The next page's older_than, or nothing once the log or the days run out.
        with open(argv[2]) as f:
            d = json.load(f)
        oldest = d.get("oldest") or ""
        if oldest and oldest != argv[4] and when(oldest) >= when(argv[3]):
            print(oldest)
        return 0
    if cmd == "report":
        return report(*argv[2:])
    return 2


def when(stamp):
    """An RFC 3339 time, AdGuard's nanoseconds cut to what Python reads."""
    stamp = re.sub(r"(\.\d{6})\d+", r"\1", stamp.replace("Z", "+00:00"))
    return datetime.datetime.fromisoformat(stamp)


def report(pages, host, days, names_path, since, config_path, clients_path):
    allowed = names(names_path, "vacuum")
    covered = lambda q: any(q == n or q.endswith("." + n) for n in allowed)
    cutoff = when(since)
    asked, first, last, total = {}, None, None, 0
    for page in sorted(glob.glob(os.path.join(pages, "page-*.json"))):
        with open(page) as f:
            for e in json.load(f).get("data") or []:
                if e.get("client") != host:
                    continue
                t = when(e.get("time", ""))
                if t < cutoff:
                    continue
                q = str((e.get("question") or {}).get("name", "")).lower().rstrip(".")
                rules = [str(r.get("text", "")) for r in e.get("rules") or [] if isinstance(r, dict)]
                reason = e.get("reason", "")
                if reason == "FilteredBlackList" and rules and rules[0].startswith("*$client=%s," % host):
                    did = "refused, its rule"
                elif reason == "FilteredBlackList" or reason.startswith("Filtered"):
                    did = "refused, a list"
                else:
                    did = "answered"
                total += 1
                first = t if first is None or t < first else first
                last = t if last is None or t > last else last
                seen = asked.setdefault(q, {"count": 0, "last": t, "did": did})
                seen["count"] += 1
                if t >= seen["last"]:
                    seen["last"], seen["did"] = t, did
    with open(config_path) as f:
        config = json.load(f)
    with open(clients_path) as f:
        clients = json.load(f).get("clients") or []
    mine = [c for c in clients if any(i == host or ("/" in i and ipaddress.ip_address(host) in
                                                    ipaddress.ip_network(i, strict=False))
                                      for i in c.get("ids") or [])]
    if not asked:
        print("AdGuard's query log holds no query from %s in the last %s days. Why it may not:" % (host, days))
        if config.get("enabled") is False:
            print("  - the query log is off (Settings, General settings)")
        if config.get("anonymize_client_ip"):
            print("  - it anonymises client addresses, so no entry names %s" % host)
        for c in mine:
            if c.get("ignore_querylog"):
                print("  - the persistent client %r keeps its queries out of the log" % c.get("name"))
        print("  - the robot is not at %s, or asks another resolver (docs/09-iot.md section 8.2)" % host)
        return 0
    span = "%s to %s" % (first.astimezone().strftime("%Y-%m-%d %H:%M"), last.astimezone().strftime("%Y-%m-%d %H:%M"))
    print("What %s asked AdGuard, %s: %d queries for %d names." % (host, span, total, len(asked)))
    for title, keep in (("Not in vacuum.txt, so refused it while its rules are on:", False),
                        ("In vacuum.txt, so allowed:", True)):
        rows = sorted(((q, s) for q, s in asked.items() if covered(q) == keep),
                      key=lambda r: (-r[1]["count"], r[0]))
        print()
        print(title)
        if not rows:
            print("  none")
            continue
        print("  %7s  %-16s  %-17s  %s" % ("queries", "last asked", "last answer", "name"))
        for q, s in rows:
            print("  %7d  %-16s  %-17s  %s" % (s["count"], s["last"].astimezone().strftime("%Y-%m-%d %H:%M"),
                                               s["did"], q or "(the root)"))
    print()
    print("A name the robot needs, and is refused, goes in config/static/adguard/vacuum.txt,")
    print("and make reload writes it. 'refused, a list' is a blocklist's, which an exception")
    print("in vacuum.txt overrides for the robot alone.")
    retention = config.get("interval")
    if isinstance(retention, (int, float)) and retention < int(days) * 86400000:
        print("AdGuard keeps %g days of query log, fewer than the %s asked for." % (retention / 86400000, days))
    return 0


sys.exit(main(sys.argv))
PY
)"

for kind in vacuum tv quest work media; do
  case "${kind}" in
    vacuum) set -- "${NAMES}" "${IOT_VACUUM_HOST:-}" ;;
    tv) set -- "${TV_NAMES}" "${TV_HOST:-}" ;;
    quest) set -- "${QUEST_NAMES}" "${QUEST_HOST:-}" ;;
    work) set -- "${WORK_NAMES}" "${WORK_SUBNET:-}" ;;
    media) set -- "${MEDIA_NAMES}" "${VM_MEDIA_HOST:-}" ;;
  esac
  if ! made="$(python3 -I -c "${RULES_PY}" block "${kind}" "$@" 2>&1)"; then
    [[ "${MODE}" == check ]] && { printf 'FAIL  %s\n' "${made}"; exit 0; }
    printf '%s\n' "${made}" >&2
    exit 1
  fi
  case "${kind}" in
    vacuum) want="${made}" ;;
    tv) want_tv="${made}" ;;
    quest) want_quest="${made}" ;;
    work) want_work="${made}" ;;
    media) want_media="${made}" ;;
  esac
done
set --
if [[ "${MODE}" == print ]]; then
  python3 -I -c 'import json, sys
rules = [r for a in sys.argv[1:] for r in json.loads(a)]
if rules:
    print("\n".join(rules))' "${want}" "${want_tv}" "${want_quest}" "${want_work}" "${want_media}"
  exit 0
fi

# ADGUARD_BLOCK's topics, from topics.tsv, and the household's blocked
# services, from AdGuard's catalogue (docs/decisions.md, The household's
# blocked topics follow .env). resolve gives, as JSON, the topics named, the
# list of each, the lists of the topics it does not name, the words that are
# no topic, and, given /control/blocked_services/all, the services all of them
# come to, or exits 1 naming each word or line it cannot take. A word is a
# topic, else a service, else a group, as AdGuard v1.0.3 refuses an unknown ID
# whole (internal/filtering/blocked.go L103-L117). AdGuard asks its lists
# before its blocked services and stops at the first that decides
# (internal/filtering/filtering.go L529-L538, L997-L1015), so a name both
# block is refused by the list: probes names an address of each blocked
# service, with what AdGuard must answer for it, and one of each service the
# household keeps unless ADGUARD_BLOCK names it, which must resolve. A kept
# service, once named, is probed at that same address. Steam is kept, since the
# Steam Machine and every stream to the Quest run on it (docs/decisions.md,
# Steam Link streams within the LAN).
# paused exits 0 while the schedule pauses the services
# (internal/schedule/schedule.go, Weekly.Contains).
TOPICS_PY="$(cat <<'PY'
import datetime, json, os, re, sys

WORD = re.compile(r"[a-z0-9_]+")
FILE = re.compile(r"[a-z0-9_]+\.txt")
OWN = {"vacuum.txt", "tv.txt", "quest.txt", "work.txt", "media.txt"}
KEPT = {"facebook": "facebook.com", "reddit": "reddit.com", "twitter": "x.com", "steam": "steampowered.com"}


def rows(path, filters):
    with open(filters, encoding="utf-8") as f:
        held = {l.rstrip("\n").split("\t")[-1] for l in f if l.strip() and not l.lstrip().startswith("#")}
    out, problems = {}, []
    with open(path, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            line = raw.rstrip("\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            cols = line.split("\t")
            if len(cols) != 4 or not all(c and c == c.strip() for c in cols):
                problems.append("line %d is not a topic, its services, its name and its source, a tab apart" % n)
                continue
            topic, services, name, source = cols
            specs = [] if services == "-" else services.split(",")
            if not WORD.fullmatch(topic):
                problems.append("line %d's topic %r is not a word in lower case" % (n, topic))
            elif topic in out:
                problems.append("line %d names the topic %s again" % (n, topic))
            elif not all(WORD.fullmatch(x[6:] if x.startswith("group:") else x) for x in specs):
                problems.append("line %d's services %r are not AdGuard's IDs, comma-separated, or a hyphen alone" % (n, services))
            elif FILE.fullmatch(source):
                if source in OWN:
                    problems.append("line %d's names file %s is an appliance's or the work network's" % (n, source))
                elif not os.path.isfile(os.path.join(os.path.dirname(path), source)):
                    problems.append("line %d's names file %s is not beside topics.tsv" % (n, source))
                else:
                    out[topic] = {"topic": topic, "services": specs, "name": name, "file": source}
            elif not re.match(r"https://[^\s/]+/\S*$", source):
                problems.append("line %d's source is neither an https URL nor a names file, such as delivery.txt" % n)
            elif source in held:
                problems.append("line %d's list is in filters.tsv too, which adds it whatever ADGUARD_BLOCK says" % n)
            else:
                out[topic] = {"topic": topic, "services": specs, "name": name, "url": source}
    if problems:
        sys.exit("config/static/adguard/topics.tsv: " + "; ".join(problems))
    return out


def resolve(value, path, filters, catalogue=None):
    known = rows(path, filters)
    words = value.split(",") if value else []
    problems = []
    for w in words:
        if not WORD.fullmatch(w):
            problems.append("%r is not a word in lower case" % w)
    if len(set(words)) != len(words):
        problems.append("it names a word twice")
    if problems:
        sys.exit("ADGUARD_BLOCK=%s: %s. Write it comma-separated, such as tiktok,dating,gambling"
                 % (value, "; ".join(problems)))
    chosen = [known[w] for w in words if w in known]
    out = {"topics": [r["topic"] for r in chosen],
           "lists": [{k: r[k] for k in ("topic", "name", "url")} for r in chosen if "url" in r],
           "off": [{k: r[k] for k in ("topic", "name", "url")} for t, r in known.items()
                   if t not in words and "url" in r],
           "files": [{"topic": t, "name": r["name"], "file": r["file"], "on": t in words}
                     for t, r in known.items() if "file" in r],
           "others": [w for w in words if w not in known], "known": list(known)}
    if catalogue is None:
        return out
    services = [x for x in catalogue.get("blocked_services") or [] if isinstance(x, dict)]
    ids = {x.get("id") for x in services}
    groups = {g.get("id") for g in catalogue.get("groups") or [] if isinstance(g, dict)}
    if not ids or not groups:
        raise ValueError
    want = set()

    def group(g):
        want.update(x["id"] for x in services if x.get("group_id") == g)

    for r in chosen:
        for spec in r["services"]:
            if spec.startswith("group:") and spec[6:] in groups:
                group(spec[6:])
            elif spec in ids:
                want.add(spec)
            else:
                problems.append("topics.tsv's %s names %s, which AdGuard's catalogue does not hold" % (r["topic"], spec))
    for w in out["others"]:
        if w in ids:
            want.add(w)
        elif w in groups:
            group(w)
        else:
            problems.append("%s is no topic of topics.tsv (%s), and no service or group of AdGuard's catalogue, "
                            "whose groups are %s" % (w, ", ".join(known), ", ".join(sorted(groups))))
    if problems:
        sys.exit("ADGUARD_BLOCK=%s: %s" % (value, "; ".join(problems)))
    out["services"] = sorted(want)
    out["probes"] = []
    for x in services:
        if x["id"] in want:
            names = [m.group(1) for r in x.get("rules") or [] for m in [re.fullmatch(r"\|\|([a-z0-9.-]+)\^", str(r))] if m]
            own = [n for n in names if n == KEPT.get(x["id"])] or \
                [n for n in names if n == x["id"] + ".com"] or \
                [n for n in names if n.split(".")[0] == x["id"]] or names
            if own:
                out["probes"].append(["refused", x["id"], own[0]])
    out["probes"] += [["kept", k, n] for k, n in KEPT.items() if k not in want]
    return out


def load(path):
    with open(path) as f:
        return json.load(f)


def schedule(current):
    sched = (current or {}).get("schedule") or {}
    return any(k != "time_zone" and v for k, v in sched.items())


def pausing(current):
    """Whether the schedule pauses the services now, as AdGuard's Weekly.Contains
    reads it: the day's range in its zone, start inclusive and end exclusive, in
    milliseconds from midnight. A zone this host cannot read, "Local" among
    them, counts as pausing, so a refusal that did not happen stays a note."""
    if not schedule(current):
        return False
    sched = current["schedule"]
    try:
        from zoneinfo import ZoneInfo
        now = datetime.datetime.now(ZoneInfo(sched.get("time_zone") or "UTC"))
    except (ImportError, ValueError, KeyError):
        return True
    day = sched.get(("mon", "tue", "wed", "thu", "fri", "sat", "sun")[now.weekday()]) or {}
    since = int((now - now.replace(hour=0, minute=0, second=0, microsecond=0)).total_seconds() * 1000)
    return int(day.get("start") or 0) <= since < int(day.get("end") or 0)


def main(argv):
    cmd = argv[1]
    if cmd == "resolve":
        catalogue = load(argv[5]) if len(argv) > 5 else None
        try:
            print(json.dumps(resolve(argv[2], argv[3], argv[4], catalogue)))
        except (ValueError, KeyError, TypeError, AttributeError):
            print("AdGuard's catalogue of services is not the JSON v1.0.3 serves", file=sys.stderr)
            return 1
        return 0
    if cmd == "paused":
        return 0 if pausing(load(argv[2])) else 1
    want = json.loads(argv[3])
    if cmd == "services":
        current = load(argv[2])
        if current is not None and not isinstance(current, dict):
            return 1
        held = sorted((current or {}).get("ids") or [])
        if held == want["services"]:
            print("present")
            return 0
        payload = {"ids": want["services"]}
        if (current or {}).get("schedule"):
            payload["schedule"] = current["schedule"]
        print("update\t" + json.dumps(payload))
        return 0
    if cmd == "services-held":
        current = load(argv[2])
        held = sorted((current or {}).get("ids") or [])
        word = "ADGUARD_BLOCK=%s" % ",".join(want["topics"] + want["others"])
        if held == want["services"]:
            if not held:
                print("OK    AdGuard blocks no service for the household, as %s gives" % word)
            else:
                print("OK    AdGuard blocks %d service%s for the household, as %s gives%s"
                      % (len(held), "" if len(held) == 1 else "s", word,
                         ", paused at the times its schedule sets" if schedule(current) else ""))
            return 0
        extra = sorted(set(held) - set(want["services"]))
        missing = sorted(set(want["services"]) - set(held))
        parts = (["it blocks %s, which it does not name" % ", ".join(extra)] if extra else []) + \
                (["it lets through %s" % ", ".join(missing)] if missing else [])
        print("FAIL  AdGuard's blocked services are not what %s gives (%s): changed on its Blocked services "
              "page, or .env since. make reload sets them" % (word, " and ".join(parts)))
        return 0
    status = load(argv[2])
    if not isinstance(status, dict) or "enabled" not in status:
        return 1
    held = {}
    for f in status.get("filters") or []:
        if isinstance(f, dict):
            held.setdefault(str(f.get("url", "")), f)

    def payload(f, url, on):
        return json.dumps({"url": url, "whitelist": False,
                           "data": {"name": f.get("name") or url, "url": url, "enabled": on}})

    if cmd == "lists":
        for r in want["lists"]:
            f = held.get(r["url"])
            if f is None:
                print("add\t%s\t%s\t%s" % (json.dumps({"name": r["name"], "url": r["url"], "whitelist": False}),
                                          r["topic"], r["name"]))
            elif f.get("enabled") is not True:
                print("enable\t%s\t%s\t%s" % (payload(f, r["url"], True), r["topic"], r["name"]))
            else:
                print("present\t-\t%s\t%s" % (r["topic"], r["name"]))
        for r in want["off"]:
            f = held.get(r["url"])
            if f is not None and f.get("enabled") is True:
                print("disable\t%s\t%s\t%s" % (payload(f, r["url"], False), r["topic"], r["name"]))
        return 0
    if cmd == "lists-held":
        bad, good = [], []
        for r in want["lists"]:
            f = held.get(r["url"])
            if f is None:
                bad.append("AdGuard does not hold %s, the list for ADGUARD_BLOCK's %s: make reload adds it"
                           % (r["name"], r["topic"]))
            elif f.get("enabled") is not True:
                bad.append("%s, the list for ADGUARD_BLOCK's %s, is disabled in AdGuard: make reload enables it, "
                           "or take %s from ADGUARD_BLOCK" % (r["name"], r["topic"], r["topic"]))
            elif not f.get("rules_count"):
                bad.append("%s, the list for ADGUARD_BLOCK's %s, holds no rules: its last download failed"
                           % (r["name"], r["topic"]))
            else:
                good.append("%s (%s rules)" % (r["topic"], "{:,}".format(f["rules_count"])))
        for r in want["off"]:
            f = held.get(r["url"])
            if f is not None and f.get("enabled") is True:
                bad.append("AdGuard applies %s, though ADGUARD_BLOCK does not name %s: make reload disables it"
                           % (r["name"], r["topic"]))
        for b in bad:
            print("FAIL  " + b)
        if not bad and good:
            print("OK    AdGuard applies the list of each topic ADGUARD_BLOCK names, %s, and no other topic's"
                  % ", ".join(good))
        elif not bad:
            print("OK    AdGuard applies no topic's list, as ADGUARD_BLOCK names no topic of one")
        return 0
    return 2


sys.exit(main(sys.argv))
PY
)"

# ADGUARD_BLOCK as topics.tsv and the words AdGuard must know, or exit 1. With
# a catalogue, the services too.
resolved="$(python3 -I -c "${TOPICS_PY}" resolve "${ADGUARD_BLOCK}" "${TOPICS}" "${LISTS}" 2>&1)" || {
  [[ "${MODE}" == check ]] && { printf 'FAIL  %s\n' "${resolved}"; exit 0; }
  printf '%s\n' "${resolved}" >&2
  exit 1
}
# The household's block of rules, from the topics whose source is a names
# file. Every such file is read, so one ADGUARD_BLOCK leaves out is refused
# here too, as vacuum.txt is while IOT_VACUUM_HOST is empty.
want_topics="$(python3 -I -c "${RULES_PY}" block topics "${ROOT}/config/static/adguard" "${resolved}" 2>&1)" || {
  [[ "${MODE}" == check ]] && { printf 'FAIL  %s\n' "${want_topics}"; exit 0; }
  printf '%s\n' "${want_topics}" >&2
  exit 1
}
if [[ "${MODE}" == topics ]]; then
  python3 -I -c 'import json, sys
d = json.loads(sys.argv[1])
d["rules"] = json.loads(sys.argv[2])
print(json.dumps(d))' "${resolved}" "${want_topics}"
  exit 0
fi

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
if [[ -z "${ADGUARD_URL:-}" ]]; then
  agh_ip="$(stack_fixed_address adguardhome gw_dns 2>/dev/null)"
  if [[ ! "${agh_ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    checked FAIL "the stacks give gw-adguardhome no address on gw_dns, so AdGuard's rules were not read"
    echo "The stacks give gw-adguardhome no address on gw_dns: make validate says why." >&2
    exit 1
  fi
  ADGUARD_URL="http://${agh_ip}:3000"
fi

if [[ -z "${ADGUARD_USER:-}" || -z "${ADGUARD_PASSWORD:-}" ]]; then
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

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT
COOKIES="${WORK}/cookies"
BODY="${WORK}/body"
: >"${COOKIES}"

api() {  # api METHOD PATH [JSON] [SECONDS]: the body goes to ${BODY}, the HTTP status to stdout
  local method="$1" path="$2" body="${3:-}" max="${4:-30}"
  local args=(-sS --max-time "${max}" -o "${BODY}" -w '%{http_code}'
              -b "${COOKIES}" -c "${COOKIES}" -X "${method}" "${ADGUARD_URL}${path}")
  # --data-binary, so a body given as @file is read from it whole, newlines
  # and all: a long list of the operator's rules would pass the limit on an
  # argument's length.
  [[ -n "${body}" ]] && args+=(-H 'Content-Type: application/json' --data-binary "${body}")
  : >"${BODY}"
  curl "${args[@]}"
}

# AdGuard's blocklist status into ${BODY}, or a failure.
read_status() {
  local code
  code="$(api GET /control/filtering/status)"
  [[ "${code}" == 200 ]] && return 0
  echo "Could not read AdGuard's blocklists: HTTP ${code} $(head -c 200 "${BODY}")" >&2
  return 1
}

# AdGuard's blocklist status, read from argv[2], or exit 1 for anything but the
# JSON v1.0.3 serves. The AdGuard DNS filter is present at either address,
# enabled or not, so "urls" names filter_1 whenever AdGuard holds either: a
# filter_1 deleted beside a copy at the source address, or that copy turned
# off, is not added back. "twice" gives the set_url payload and a label for
# each enabled copy at the source address while filter_1 is enabled. Addresses
# are compared as validate.sh compares them: scheme and host in any case,
# without a default port, query or fragment.
STATUS_PY="$(cat <<'PY'
import json, re, sys

mode, path, filter_1, source = sys.argv[1:5]


def same(url):
    url = re.sub(r"[?#].*", "", url, flags=re.S)
    m = re.match(r"[A-Za-z][A-Za-z0-9+.-]*://[^/]*", url)
    if not m:
        return url
    head = m.group(0).lower()
    head = re.sub(r"^(https://.*):443$", r"\1", head)
    head = re.sub(r"^(http://.*):80$", r"\1", head)
    return head + url[m.end():]


try:
    with open(path) as f:
        d = json.load(f)
except (OSError, ValueError):
    sys.exit(1)
if not isinstance(d, dict) or "enabled" not in d:
    sys.exit(1)
blocks = [f for f in (d.get("filters") or []) if isinstance(f, dict)]
allows = [f for f in (d.get("whitelist_filters") or []) if isinstance(f, dict)]
held = [(f, same(str(f.get("url", "")))) for f in blocks]
held = [(f, at) for f, at in held if at in (same(filter_1), same(source))]
if mode == "urls":
    for f in blocks + allows:
        print(f.get("url", ""))
    if held:
        print(filter_1)
elif any(f.get("enabled") is True and at == same(filter_1) for f, at in held):
    for f, at in held:
        if f.get("enabled") is True and at == same(source):
            name = f.get("name") or "AdGuard DNS filter"
            payload = {"url": f["url"], "whitelist": False, "data": {"name": name, "url": f["url"], "enabled": False}}
            print(json.dumps(payload) + "\t" + " ".join(("%s at %s" % (name, f["url"])).split()))
PY
)"

# Every URL AdGuard holds, or a failure. A list read from an error page would
# be empty, and every list would then be posted again as though it were new.
listed_urls() {
  read_status || return 1
  python3 -c "${STATUS_PY}" urls "${BODY}" "${FILTER_1}" "${DNS_FILTER_SOURCE}" ||
    { echo "AdGuard's blocklist status is not the JSON v1.0.3 serves." >&2; return 1; }
}

# Each enabled copy of the AdGuard DNS filter at its source address while
# filter_1 is enabled, nothing otherwise, or a failure. Never the other way
# round: a filter_1 disabled on purpose leaves the other copy as the list.
dns_filter_twice() {
  read_status || return 1
  python3 -c "${STATUS_PY}" twice "${BODY}" "${FILTER_1}" "${DNS_FILTER_SOURCE}" ||
    { echo "AdGuard's blocklist status is not the JSON v1.0.3 serves." >&2; return 1; }
}

# The credentials travel through the environment and a pipe, never argv, where
# every local user could read them from the process list.
export ADGUARD_USER ADGUARD_PASSWORD
login_code="$(python3 -c 'import json, os
print(json.dumps({"name": os.environ["ADGUARD_USER"], "password": os.environ["ADGUARD_PASSWORD"]}))' |
  curl -sS --max-time 30 -o /dev/null -w '%{http_code}' -c "${COOKIES}" \
    -H 'Content-Type: application/json' --data-binary @- \
    "${ADGUARD_URL}/control/login" 2>/dev/null)"

# AdGuard v1.0.3 answers a login four ways: 302 before its setup wizard, when
# every path but the wizard's redirects to it, 403 for a wrong name or password,
# 429 once an address has failed five times, for block_auth_min (15 minutes by
# default), and 200 with a session cookie.
[[ "${login_code}" == 200 ]] ||
  checked FAIL "AdGuard refused the login with HTTP ${login_code}, so its rules were not read: make adguard-filters says why"
case "${login_code}" in
  200) ;;
  000) cat >&2 <<ERR
Could not reach AdGuard at ${ADGUARD_URL}. Its admin interface must listen on
port 3000, the port Traefik, the healthcheck and every script use.
ERR
       exit 1 ;;
  302) cat >&2 <<ERR
AdGuard's setup wizard has not been run, so there is no account yet. This
script configures blocklists, not the instance: run the wizard first
(docs/01-install.md, Post-install), then this again.
ERR
       exit 1 ;;
  403) cat >&2 <<'ERR'
AdGuard refused ADGUARD_USER and ADGUARD_PASSWORD: they are not the account the
setup wizard created. The name is case-sensitive. make validate names any .env
line that the scripts read differently from what was typed. A forgotten
password is set anew in AdGuard's own file (docs/01-install.md, Post-install,
step 1).
ERR
       exit 1 ;;
  429) echo "AdGuard is refusing logins from this host after five failures, for 15 minutes by default. Correct the values, wait, then run this again." >&2
       exit 1 ;;
  *)   echo "Unexpected response from AdGuard login: HTTP ${login_code}" >&2; exit 1 ;;
esac

# --- the vacuum's rules -------------------------------------------------------
host="${IOT_VACUUM_HOST:-}"
PROBE=vacuum-probe.invalid

# What AdGuard decides for a name, asked as a client would ask it, judged by
# RULES_PY's judge: "ok", or what it did instead. With no client, AdGuard's
# settings for everyone.
decides() {  # decides NAME CLIENT EXPECT RULE
  local q="name=$1" code
  [[ -n "$2" ]] && q+="&client=$2"
  code="$(api GET "/control/filtering/check_host?${q}")"
  [[ "${code}" == 200 ]] || { echo "HTTP ${code} from check_host"; return 0; }
  python3 -I -c "${RULES_PY}" judge "${BODY}" "$3" "$4" 2>/dev/null || echo "an answer that is not v1.0.3's JSON"
}

# AdGuard rebuilds its engine after a write in the background
# (internal/filtering/http.go L356-L358, EnableFilters(true)), which with this
# Pi's 65 MB of lists takes a while, so the first answer is waited for.
# Then each name of vacuum.txt is allowed it, and nobody else is touched.
applied() {
  local tries=0 limit=60 verdict name code
  local block_rule="*\$client=${host},important"
  [[ "${MODE}" == check ]] && limit=1
  until verdict="$(decides "${PROBE}" "${host}" refused "${block_rule}")"; [[ "${verdict}" == ok ]]; do
    tries=$((tries + 1))
    if (( tries >= limit )); then
      echo "AdGuard does not refuse ${host} ${PROBE}, a name outside vacuum.txt: ${verdict}."
      code="$(api GET /control/clients)"
      if [[ "${code}" == 200 ]] && python3 -I -c '
import ipaddress, json, sys
host = ipaddress.ip_address(sys.argv[2])
for c in json.load(open(sys.argv[1])).get("clients") or []:
    ids = c.get("ids") or []
    if any(i == sys.argv[2] or ("/" in i and host in ipaddress.ip_network(i, strict=False)) for i in ids) \
       and c.get("use_global_settings") is False and c.get("filtering_enabled") is False:
        print("The persistent client %r has settings of its own with filtering off, so no rule "
              "reaches it: turn filtering on there (Settings, Client settings)." % c.get("name"))
        sys.exit(0)
sys.exit(1)' "${BODY}" "${host}"; then
        :
      else
        echo "AdGuard holds the rules and has not applied them: its log says whether its engine refused one."
      fi
      return 1
    fi
    sleep 2
  done
  while IFS= read -r name; do
    verdict="$(decides "${name}" "${host}" allowed "")"
    [[ "${verdict}" == ok ]] || { echo "AdGuard does not let ${host} resolve ${name}: ${verdict}."; return 1; }
  done < <(python3 -I -c 'import json, re, sys
for r in json.loads(sys.argv[1]):
    m = re.match(r"@@\|\|([^^]+)\^", r)
    if m:
        print(m.group(1))' "${want}")
  verdict="$(decides "${PROBE}" "" untouched "${host}")"
  [[ "${verdict}" == ok ]] || { echo "The vacuum's rule reaches beyond ${host}: ${verdict}."; return 1; }
  return 0
}

# --- the work network's rules and client -------------------------------------
work_net="${WORK_SUBNET:-}"
WORK_PROBE=work-probe.invalid
# The persistent client this script owns, by its name: made while WORK_SUBNET
# is set, and removed once it is empty.
WORK_CLIENT="Work network"

# Each name a block refuses, refused CLIENT by the block's own important rule
# for SCOPE, and nobody else touched by the first. The first is waited for as
# applied() waits. Prints the first name, or why not.
refuses() {  # refuses WANT CLIENT SCOPE WHO
  local tries=0 limit=60 verdict name
  local -a refused
  mapfile -t refused < <(python3 -I -c 'import json, re, sys
for r in json.loads(sys.argv[1]):
    m = re.match(r"\|\|([^^]+)\^", r)
    if m:
        print(m.group(1))' "$1")
  [[ "${MODE}" == check ]] && limit=1
  until verdict="$(decides "probe.${refused[0]}" "$2" refused "||${refused[0]}^\$client=$3,important")"
        [[ "${verdict}" == ok ]]; do
    tries=$((tries + 1))
    if (( tries >= limit )); then
      echo "AdGuard does not refuse $4 probe.${refused[0]}: ${verdict}."
      return 1
    fi
    sleep 2
  done
  for name in "${refused[@]:1}"; do
    verdict="$(decides "probe.${name}" "$2" refused "||${name}^\$client=$3,important")"
    [[ "${verdict}" == ok ]] || { echo "AdGuard does not refuse $4 probe.${name}: ${verdict}."; return 1; }
  done
  verdict="$(decides "probe.${refused[0]}" "" untouched "$3")"
  [[ "${verdict}" == ok ]] || { echo "The rules for $4 reach beyond $3: ${verdict}."; return 1; }
  printf '%s\n' "${refused[0]}"
}

# Each name of work.txt refused an address inside the work network, its
# third, as the router holds the first, a name outside it excepted from every
# household rule, and nobody else touched.
work_applied() {
  local verdict client
  client="$(python3 -I -c 'import ipaddress, sys; print(ipaddress.ip_network(sys.argv[1])[2])' "${work_net}")" ||
    { echo "WORK_SUBNET ${work_net} gives no address to ask as."; return 1; }
  verdict="$(refuses "${want_work}" "${client}" "${work_net}" "${client}, in the work network,")" ||
    { printf '%s\n' "${verdict}"; return 1; }
  verdict="$(decides "${WORK_PROBE}" "${client}" excepted "@@*\$client=${work_net}")"
  [[ "${verdict}" == ok ]] ||
    { echo "AdGuard does not except ${client} from the household's rules for ${WORK_PROBE}: ${verdict}."; return 1; }
  return 0
}

# --- the television's rules --------------------------------------------------
tv_host="${TV_HOST:-}"

# Each name of tv.txt refused the television by its own rule, whatever the
# household's lists say, and nobody else touched.
tv_applied() {
  local verdict
  verdict="$(refuses "${want_tv}" "${tv_host}" "${tv_host}" "the television at ${tv_host}")" ||
    { printf '%s\n' "${verdict}"; return 1; }
  return 0
}

# --- the Quest's rules -------------------------------------------------------
quest_host="${QUEST_HOST:-}"

# Each name quest.txt refuses, refused the Quest by its own rule, whatever the
# household's lists say, nobody else touched, and each name it keeps answered
# the Quest by its own exception.
quest_applied() {
  local verdict name
  verdict="$(refuses "${want_quest}" "${quest_host}" "${quest_host}" "the Quest at ${quest_host}")" ||
    { printf '%s\n' "${verdict}"; return 1; }
  while IFS= read -r name; do
    verdict="$(decides "${name}" "${quest_host}" excepted "@@||${name}^\$client=${quest_host},important")"
    [[ "${verdict}" == ok ]] ||
      { echo "AdGuard does not answer the Quest at ${quest_host} ${name}, which quest.txt keeps: ${verdict}."; return 1; }
  done < <(python3 -I -c 'import json, re, sys
for r in json.loads(sys.argv[1]):
    m = re.match(r"@@\|\|([^^]+)\^", r)
    if m:
        print(m.group(1))' "${want_quest}")
  return 0
}

# --- the media VM's rules ---------------------------------------------------
media_host="${VM_MEDIA_HOST:-}"

# Each name of media.txt answered the media VM by its own exception, the
# first waited for as applied() waits, and nobody else touched by it.
media_applied() {
  local tries=0 limit=60 verdict name
  local -a kept
  mapfile -t kept < <(python3 -I -c 'import json, re, sys
for r in json.loads(sys.argv[1]):
    m = re.match(r"@@\|\|([^^]+)\^", r)
    if m:
        print(m.group(1))' "${want_media}")
  [[ "${MODE}" == check ]] && limit=1
  until verdict="$(decides "${kept[0]}" "${media_host}" excepted "@@||${kept[0]}^\$client=${media_host},important")"
        [[ "${verdict}" == ok ]]; do
    tries=$((tries + 1))
    if (( tries >= limit )); then
      echo "AdGuard does not answer the media VM at ${media_host} ${kept[0]}, which media.txt names: ${verdict}."
      return 1
    fi
    sleep 2
  done
  for name in "${kept[@]:1}"; do
    verdict="$(decides "${name}" "${media_host}" excepted "@@||${name}^\$client=${media_host},important")"
    [[ "${verdict}" == ok ]] ||
      { echo "AdGuard does not answer the media VM at ${media_host} ${name}, which media.txt names: ${verdict}."; return 1; }
  done
  verdict="$(decides "${kept[0]}" "" untouched "${media_host}")"
  [[ "${verdict}" == ok ]] || { echo "The media VM's rules reach beyond ${media_host}: ${verdict}."; return 1; }
  return 0
}

# --- the household's topic rules ---------------------------------------------
# Each name the topics' block refuses, refused the household, the first by
# the block's own rule, waited for as applied() waits, and with WORK_SUBNET
# set, the first excepted for the work network, whose exception outranks a
# plain rule.
topics_applied() {
  local tries=0 limit=60 verdict name client
  local -a refused
  mapfile -t refused < <(python3 -I -c 'import json, re, sys
for r in json.loads(sys.argv[1]):
    m = re.fullmatch(r"\|\|([^^]+)\^", r)
    if m:
        print(m.group(1))' "${want_topics}")
  [[ "${MODE}" == check ]] && limit=1
  until verdict="$(decides "probe.${refused[0]}" "" ruled "||${refused[0]}^")"; [[ "${verdict}" == ok ]]; do
    tries=$((tries + 1))
    if (( tries >= limit )); then
      echo "AdGuard does not refuse the household probe.${refused[0]} by the topics' rule: ${verdict}."
      return 1
    fi
    sleep 2
  done
  for name in "${refused[@]:1}"; do
    verdict="$(decides "probe.${name}" "" blocked "")"
    [[ "${verdict}" == ok ]] || { echo "AdGuard does not refuse the household probe.${name}: ${verdict}."; return 1; }
  done
  [[ -n "${work_net}" ]] || return 0
  client="$(python3 -I -c 'import ipaddress, sys; print(ipaddress.ip_network(sys.argv[1])[2])' "${work_net}")" ||
    { echo "WORK_SUBNET ${work_net} gives no address to ask as."; return 1; }
  verdict="$(decides "probe.${refused[0]}" "${client}" excepted "@@*\$client=${work_net}")"
  [[ "${verdict}" == ok ]] ||
    { echo "The topics' rules reach ${client}, in the work network: ${verdict}."; return 1; }
  return 0
}

# --- the topics: their lists and the blocked services --------------------------
# AdGuard's catalogue into ${WORK}/catalogue.json, and ADGUARD_BLOCK resolved
# against it, or why not.
catalogue() {
  local code
  code="$(api GET /control/blocked_services/all)"
  [[ "${code}" == 200 ]] || { echo "HTTP ${code} reading AdGuard's catalogue of services"; return 1; }
  cp "${BODY}" "${WORK}/catalogue.json"
  python3 -I -c "${TOPICS_PY}" resolve "${ADGUARD_BLOCK}" "${TOPICS}" "${LISTS}" "${WORK}/catalogue.json" 2>&1
}

# Each blocked service's own address refused the household, by its list or by
# the service, and the services it keeps resolving, given the resolved JSON.
# Prints what it proved, then a note: line for each name the schedule's pause
# lets resolve, or each failure alone and returns 1. An exception rule that
# lets one resolve is a failure whatever the schedule says.
services_applied() {
  local full="$1" kind id name verdict paused=0 refused=() kept=() notes=() wrong=()
  [[ "$(api GET /control/blocked_services/get)" == 200 ]] &&
    python3 -I -c "${TOPICS_PY}" paused "${BODY}" && paused=1
  while IFS=$'\t' read -r kind id name; do
    [[ -n "${kind}" ]] || continue
    if [[ "${kind}" == refused ]]; then
      verdict="$(decides "${name}" "" blocked "")"
      if [[ "${verdict}" == ok ]]; then
        refused+=("${name}")
      elif (( paused )) && [[ "${verdict}" == NotFilteredNotFound* ]]; then
        notes+=("note:${name}, which the service ${id} covers, resolves while the schedule pauses the blocked services")
      else
        wrong+=("${name}, which the service ${id} covers, resolves for the household: ${verdict}")
      fi
    else
      verdict="$(decides "${name}" "" kept "")"
      if [[ "${verdict}" == ok ]]; then kept+=("${name}")
      else wrong+=("${name}, which the service ${id} covers and ADGUARD_BLOCK does not name, is refused the household: ${verdict}")
      fi
    fi
  done < <(python3 -I -c 'import json, sys
for p in json.loads(sys.argv[1])["probes"]:
    print("\t".join(p))' "${full}")
  if (( ${#wrong[@]} )); then
    printf '%s\n' "${wrong[@]}"
    return 1
  fi
  printf '%s refused, %s resolving' "${refused[*]:-nothing}" "${kept[*]:-nothing}"
  (( ${#notes[@]} == 0 )) || printf '\n%s' "${notes[@]}"
}

# Each topic's list as ADGUARD_BLOCK gives it: added or enabled while it is
# named, disabled once it is not, judged by what AdGuard holds afterwards.
converge_topics() {
  local plan did payload topic name code response after rc=0
  read_status || return 1
  plan="$(python3 -I -c "${TOPICS_PY}" lists "${BODY}" "${resolved}")" ||
    { printf '  FAILED   the topics'"'"' lists: AdGuard'"'"'s blocklist status is not the JSON v1.0.3 serves\n' >&2; return 1; }
  while IFS=$'\t' read -r did payload topic name; do
    [[ -n "${did}" ]] || continue
    case "${did}" in
      present) printf '  present  %s, for ADGUARD_BLOCK'"'"'s %s\n' "${name}" "${topic}"; continue ;;
      add) code="$(api POST /control/filtering/add_url "${payload}" 320)" ;;
      *) code="$(api POST /control/filtering/set_url "${payload}" 180)" ;;
    esac
    response="$(head -c 300 "${BODY}")"
    if ! read_status || ! after="$(python3 -I -c "${TOPICS_PY}" lists "${BODY}" "${resolved}")" ||
       awk -F'\t' -v t="${topic}" '$3 == t && $1 != "present" { left = 1 } END { exit !left }' <<<"${after}"; then
      printf '  FAILED   to %s %s, for ADGUARD_BLOCK'"'"'s %s\n           HTTP %s %s\n' \
        "${did}" "${name}" "${topic}" "${code}" "${response:-no response}" >&2
      rc=1
      continue
    fi
    case "${did}" in
      add) printf '  added    %s, for ADGUARD_BLOCK'"'"'s %s (%s)\n' "${name}" "${topic}" "${response#OK }" ;;
      enable) printf '  enabled  %s, for ADGUARD_BLOCK'"'"'s %s\n' "${name}" "${topic}" ;;
      disable) printf '  disabled %s, as ADGUARD_BLOCK no longer names %s\n' "${name}" "${topic}" ;;
    esac
  done <<<"${plan}"
  return "${rc}"
}

# The household's blocked services as ADGUARD_BLOCK gives them, against
# AdGuard's own catalogue, its schedule kept, judged by what AdGuard holds and
# refuses afterwards.
converge_services() {  # converge_services RESOLVED
  local full="$1" code plan response after why count
  code="$(api GET /control/blocked_services/get)"
  [[ "${code}" == 200 ]] ||
    { printf '  FAILED   the blocked services: HTTP %s reading them\n' "${code}" >&2; return 1; }
  plan="$(python3 -I -c "${TOPICS_PY}" services "${BODY}" "${full}")" ||
    { printf '  FAILED   the blocked services: AdGuard'"'"'s answer is not the JSON v1.0.3 serves\n' >&2; return 1; }
  count="$(python3 -I -c 'import json, sys; print(len(json.loads(sys.argv[1])["services"]))' "${full}")"
  if [[ "${plan}" != present ]]; then
    printf '%s' "${plan#*$'\t'}" >"${WORK}/services.json"
    code="$(api PUT /control/blocked_services/update "@${WORK}/services.json")"
    response="$(head -c 200 "${BODY}")"
    if [[ "${code}" != 200 ]] || [[ "$(api GET /control/blocked_services/get)" != 200 ]] ||
       ! after="$(python3 -I -c "${TOPICS_PY}" services "${BODY}" "${full}")" || [[ "${after}" != present ]]; then
      printf '  FAILED   the blocked services: HTTP %s %s\n' "${code}" "${response}" >&2
      return 1
    fi
  fi
  if ! why="$(services_applied "${full}")"; then
    printf '  FAILED   the blocked services are set, but not working:\n' >&2
    printf '%s\n' "${why}" | sed 's/^/           /' >&2
    return 1
  fi
  printf '  %-8s the blocked services: %s for the household, %s\n' \
    "$([[ "${plan}" == present ]] && echo present || echo set)" "${count}" "${why%%$'\n'*}"
  if [[ "${why}" == *$'\n'* ]]; then
    printf '%s\n' "${why#*$'\n'}" | sed 's/^note:/           note: /'
  fi
}

# The work network's persistent client against WORK_SUBNET, from AdGuard's
# clients in argv[2]. plan prints none, present, taken and the reason, or the
# call that puts it right (add, update or delete) and its payload, tab apart.
# held prints smoke's OK or FAIL line, or nothing when no client is wanted or
# held. Its own settings, not the household's: rules on, so the block
# reaches it, and safe browsing, parental control, safe search and blocked
# services off, as the exception lifts the lists. The query log and the
# statistics ignore it. Its tags, upstreams and schedule are left as they are.
CLIENT_PY="$(cat <<'PY'
import json, sys

mode, path, name, subnet = sys.argv[1:5]
with open(path) as f:
    d = json.load(f)
if not isinstance(d, dict) or not isinstance(d.get("clients") or [], list):
    sys.exit(1)
clients = [c for c in d.get("clients") or [] if isinstance(c, dict)]
mine = next((c for c in clients if c.get("name") == name), None)
taken = next((c for c in clients if c is not mine and subnet in (c.get("ids") or [])), None) if subnet else None
want = {"ids": [subnet], "use_global_settings": False, "filtering_enabled": True,
        "parental_enabled": False, "safebrowsing_enabled": False,
        "use_global_blocked_services": False, "blocked_services": [],
        "ignore_querylog": True, "ignore_statistics": True}


def fits(c):
    return (all(c.get(k) == v for k, v in want.items() if k != "blocked_services")
            and not (c.get("blocked_services") or [])
            and not (c.get("safe_search") or {}).get("enabled"))


if mode == "plan":
    if not subnet:
        print("delete\t" + json.dumps({"name": name}) if mine else "none")
    elif taken:
        print("taken\tthe persistent client %r already holds WORK_SUBNET %s, and AdGuard lets no two "
              "clients share one: take it from that client, then make reload" % (taken.get("name"), subnet))
    elif mine is None:
        data = dict(want, name=name, tags=[], upstreams=[],
                    safe_search={"enabled": False, "bing": False, "duckduckgo": False, "ecosia": False,
                                 "google": False, "pixabay": False, "yandex": False, "youtube": False})
        print("add\t" + json.dumps(data))
    elif fits(mine):
        print("present")
    else:
        data = dict(mine)
        data.update(want)
        data["safe_search"] = dict(mine.get("safe_search") or {}, enabled=False)
        print("update\t" + json.dumps({"name": name, "data": data}))
elif mode == "held":
    if not subnet:
        if mine:
            print("FAIL  AdGuard still holds the persistent client %r, though WORK_SUBNET is empty: "
                  "make reload removes it" % name)
    elif taken:
        print("FAIL  the persistent client %r holds WORK_SUBNET %s, so the work network's lookups follow "
              "its settings: take the range from it, then make reload" % (taken.get("name"), subnet))
    elif mine is None:
        print("FAIL  AdGuard has no persistent client for the work network %s, so its lookups fill the "
              "query log and meet the household's safe browsing: make reload makes it" % subnet)
    elif fits(mine):
        print("OK    AdGuard's persistent client %r holds the work network %s, out of the query log and "
              "statistics, with nothing of the household's but its rules" % (name, subnet))
    else:
        print("FAIL  AdGuard's persistent client %r is not as WORK_SUBNET gives it: edited in its UI: make "
              "reload puts it right" % name)
PY
)"

# held's line for a block, read afresh, since applied() and work_applied()
# leave check_host's answers in ${BODY}. Returns 0 when the block is as wanted.
held_ok() {  # held_ok KIND WANT
  local said
  read_status || { printf 'FAIL  could not read AdGuard'"'"'s rules: HTTP %s\n' "$(head -c 120 "${BODY}")"; return 1; }
  said="$(python3 -I -c "${RULES_PY}" held "$1" "${BODY}" "$2")"
  case $? in
    0) [[ -n "${said}" ]] && printf '%s\n' "${said}"; return 0 ;;
    3) printf 'FAIL  %s\n' "${said}"; return 1 ;;
    *) [[ -n "${said}" ]] || said="FAIL  AdGuard's rules are not the JSON v1.0.3 serves"
       printf '%s\n' "${said}"
       return 1 ;;
  esac
}

if [[ "${MODE}" == check ]]; then
  if read_status; then
    python3 -I -c "${TOPICS_PY}" lists-held "${BODY}" "${resolved}" ||
      printf 'FAIL  AdGuard'"'"'s blocklist status is not the JSON v1.0.3 serves\n'
  else
    printf 'FAIL  could not read AdGuard'"'"'s blocklists, so the topics'"'"' lists are unchecked\n'
  fi
  if ! full="$(catalogue)"; then
    printf 'FAIL  the blocked services were not checked: %s\n' "${full//$'\n'/ }"
  elif [[ "$(api GET /control/blocked_services/get)" != 200 ]]; then
    printf 'FAIL  could not read AdGuard'"'"'s blocked services\n'
  else
    python3 -I -c "${TOPICS_PY}" services-held "${BODY}" "${full}" ||
      printf 'FAIL  AdGuard'"'"'s blocked services are not the JSON v1.0.3 serves\n'
    if why="$(services_applied "${full}")"; then
      printf 'OK    AdGuard answers the household as ADGUARD_BLOCK gives: %s\n' "${why%%$'\n'*}"
      if [[ "${why}" == *$'\n'* ]]; then
        printf '%s\n' "${why#*$'\n'}" | sed 's/^note:/note  /'
      fi
    else
      printf '%s\n' "${why}" | sed 's/^/FAIL  /'
    fi
  fi
  if held_ok vacuum "${want}" && [[ -n "${host}" ]]; then
    if why="$(applied)"; then
      printf 'OK    AdGuard refuses %s a name outside vacuum.txt, lets it resolve each name in it, and touches no one else\n' "${host}"
    else
      printf 'FAIL  %s\n' "${why//$'\n'/ }"
    fi
  fi
  if held_ok tv "${want_tv}" && [[ -n "${tv_host}" ]]; then
    if why="$(tv_applied)"; then
      printf 'OK    AdGuard refuses the television at %s each name in tv.txt, whatever the household'"'"'s lists say, and touches no one else\n' "${tv_host}"
    else
      printf 'FAIL  %s\n' "${why//$'\n'/ }"
    fi
  fi
  if held_ok quest "${want_quest}" && [[ -n "${quest_host}" ]]; then
    if why="$(quest_applied)"; then
      printf 'OK    AdGuard refuses the Quest at %s each name in quest.txt but those it keeps, whatever the household'"'"'s lists say, and touches no one else\n' "${quest_host}"
    else
      printf 'FAIL  %s\n' "${why//$'\n'/ }"
    fi
  fi
  if held_ok media "${want_media}" && [[ -n "${media_host}" ]]; then
    if why="$(media_applied)"; then
      printf 'OK    AdGuard answers the media VM at %s each name in media.txt, whatever the household'"'"'s lists say, and touches no one else\n' "${media_host}"
    else
      printf 'FAIL  %s\n' "${why//$'\n'/ }"
    fi
  fi
  if held_ok work "${want_work}" && [[ -n "${work_net}" ]]; then
    if why="$(work_applied)"; then
      printf 'OK    AdGuard refuses the work network %s each name in work.txt, lets it resolve the rest past every household list, and touches no one else\n' "${work_net}"
    else
      printf 'FAIL  %s\n' "${why//$'\n'/ }"
    fi
  fi
  if held_ok topics "${want_topics}" && [[ "${want_topics}" != "[]" ]]; then
    if why="$(topics_applied)"; then
      printf 'OK    AdGuard refuses the household each name of the topics'"'"' rules%s\n' \
        "$([[ -n "${work_net}" ]] && echo ", and the work network none")"
    else
      printf 'FAIL  %s\n' "${why//$'\n'/ }"
    fi
  fi
  code="$(api GET /control/clients)"
  if [[ "${code}" != 200 ]]; then
    printf 'FAIL  could not read AdGuard'"'"'s clients: HTTP %s\n' "${code}"
  elif ! python3 -I -c "${CLIENT_PY}" held "${BODY}" "${WORK_CLIENT}" "${work_net}"; then
    printf 'FAIL  AdGuard'"'"'s clients are not the JSON v1.0.3 serves\n'
  fi
  exit 0
fi

# Each page of the query log naming the vacuum, newest first, until the days
# or the log run out. A quoted term matches an address whole
# (internal/querylog/searchcriterion.go L66-L79), and each page continues
# from the oldest entry the last one read (search.go L145-L172). It names no
# limit: AdGuard then answers 500 entries a page and reads at most 50,000 of
# the log for them (searchparams.go L11-L15, search.go L229). From v1.0.1, a
# limit or an offset lifts that bound, so a page short of 500 reads to the
# end of the log (http.go L349-L366).
if [[ "${MODE}" == report ]]; then
  [[ -n "${host}" ]] || {
    echo "IOT_VACUUM_HOST is empty: set it in .env to the robot's reserved address (docs/09-iot.md" >&2
    echo "section 8.2, step 6). The report reads the query log alone, so it can run before make reload." >&2
    exit 1
  }
  days="${DAYS:-7}"
  [[ "${days}" =~ ^[1-9][0-9]{0,3}$ ]] || { echo "DAYS is a whole number of days, such as 7." >&2; exit 2; }
  since="$(date -u -d "-${days} days" +%Y-%m-%dT%H:%M:%SZ)"
  for ep in querylog/config clients; do
    code="$(api GET "/control/${ep}")"
    [[ "${code}" == 200 ]] || { echo "Could not read /control/${ep}: HTTP ${code}" >&2; exit 1; }
    cp "${BODY}" "${WORK}/${ep//\//_}.json"
  done
  older="" page=0
  while (( page < 400 )); do
    q="search=%22${host}%22"
    [[ -n "${older}" ]] && q+="&older_than=$(python3 -I -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "${older}")"
    code="$(api GET "/control/querylog?${q}" "" 120)"
    [[ "${code}" == 200 ]] || { echo "Could not read AdGuard's query log: HTTP ${code}" >&2; exit 1; }
    page=$((page + 1))
    cp "${BODY}" "${WORK}/page-$(printf '%04d' "${page}").json"
    older="$(python3 -I -c "${RULES_PY}" oldest "${BODY}" "${since}" "${older}")" || exit 1
    [[ -n "${older}" ]] || break
  done
  python3 -I -c "${RULES_PY}" report "${WORK}" "${host}" "${days}" "${NAMES}" "${since}" \
    "${WORK}/querylog_config.json" "${WORK}/clients.json"
  exit $?
fi

# A block written as WANT holds it, judged by what AdGuard holds and does
# afterwards.
converge_rules() {  # converge_rules KIND WANT
  local kind="$1" wanted="$2" whose empty value plan rc did code response after why count kept
  case "${kind}" in
    vacuum) whose="the vacuum's rules" empty="IOT_VACUUM_HOST is empty" value="${host}" ;;
    tv) whose="the television's rules" empty="TV_HOST is empty" value="${tv_host}" ;;
    quest) whose="the Quest's rules" empty="QUEST_HOST is empty" value="${quest_host}" ;;
    work) whose="the work network's rules" empty="WORK_SUBNET is empty" value="${work_net}" ;;
    media) whose="the media VM's rules" empty="VM_MEDIA_HOST is empty" value="${media_host}" ;;
    *) whose="the topics' rules" empty="ADGUARD_BLOCK names no topic of a names file" value=""
       [[ "${wanted}" == "[]" ]] || value=on ;;
  esac
  read_status || return 1
  plan="$(python3 -I -c "${RULES_PY}" merge "${kind}" "${BODY}" "${wanted}")"
  rc=$?
  case ${rc} in
    0) ;;
    3) printf '  FAILED   %s: %s\n' "${whose}" "${plan}" >&2; return 1 ;;
    *) printf '  FAILED   %s: AdGuard'"'"'s rules are not the JSON v1.0.3 serves\n' "${whose}" >&2; return 1 ;;
  esac
  case "${plan}" in
    none) printf '  none     %s: %s\n' "${whose}" "${empty}"; return 0 ;;
    present) did=present ;;
    *) did="${plan%%$'\t'*}"
       printf '%s' "${plan#*$'\t'}" >"${WORK}/rules.json"
       code="$(api POST /control/filtering/set_rules "@${WORK}/rules.json" 60)"
       response="$(head -c 200 "${BODY}")"
       if [[ "${code}" != 200 ]] || ! read_status ||
          ! after="$(python3 -I -c "${RULES_PY}" merge "${kind}" "${BODY}" "${wanted}")" ||
          [[ "${after}" != present && "${after}" != none ]]; then
         printf '  FAILED   %s: HTTP %s %s\n' "${whose}" "${code}" "${response}" >&2
         return 1
       fi ;;
  esac
  if [[ -z "${value}" ]]; then
    printf '  removed  %s, now that %s\n' "${whose}" "${empty}"
    return 0
  fi
  case "${kind}" in
    vacuum) why="$(applied)" || rc=1 ;;
    tv) why="$(tv_applied)" || rc=1 ;;
    quest) why="$(quest_applied)" || rc=1 ;;
    work) why="$(work_applied)" || rc=1 ;;
    media) why="$(media_applied)" || rc=1 ;;
    *) why="$(topics_applied)" || rc=1 ;;
  esac
  if (( rc != 0 )); then
    printf '  FAILED   %s are %s, but not working:\n' "${whose}" "${did}" >&2
    printf '%s\n' "${why}" | sed 's/^/           /' >&2
    return 1
  fi
  count="$(python3 -I -c 'import json, sys
print(sum(1 for r in json.loads(sys.argv[1]) if r.startswith(("||", "@@||"))))' "${wanted}")"
  if [[ "${kind}" == vacuum ]]; then
    printf '  %-8s the vacuum'"'"'s rules: %s may resolve %d names and those under them, nothing else\n' \
      "${did}" "${host}" "${count}"
  elif [[ "${kind}" == tv ]]; then
    printf '  %-8s the television'"'"'s rules: %s is refused %d names and those under them, whatever the household'"'"'s lists say\n' \
      "${did}" "${tv_host}" "${count}"
  elif [[ "${kind}" == quest ]]; then
    kept="$(python3 -I -c 'import json, sys
print(sum(1 for r in json.loads(sys.argv[1]) if r.startswith("@@||")))' "${wanted}")"
    count=$((count - kept))
    printf '  %-8s the Quest'"'"'s rules: %s is refused %d %s, but for the %d it keeps, whatever the household'"'"'s lists say\n' \
      "${did}" "${quest_host}" "${count}" \
      "$( ((count == 1)) && echo 'name and those under it' || echo 'names and those under them')" "${kept}"
  elif [[ "${kind}" == media ]]; then
    printf '  %-8s the media VM'"'"'s rules: %s is answered %d %s, whatever the household'"'"'s lists say\n' \
      "${did}" "${media_host}" "${count}" \
      "$( ((count == 1)) && echo 'name and those under it' || echo 'names and those under them')"
  elif [[ "${kind}" == topics ]]; then
    printf '  %-8s the topics'"'"' rules: the household is refused %d %s and those under them%s\n' \
      "${did}" "${count}" "$( ((count == 1)) && echo name || echo names)" \
      "$([[ -n "${work_net}" ]] && echo ", the work network none")"
  else
    printf '  %-8s the work network'"'"'s rules: %s is refused %d %s and those under them, and no household list\n' \
      "${did}" "${work_net}" "${count}" "$( ((count == 1)) && echo name || echo names)"
  fi
  return 0
}

# The work network's persistent client as WORK_SUBNET gives it, judged by
# what AdGuard holds afterwards.
converge_client() {
  local code plan did response after
  code="$(api GET /control/clients)"
  [[ "${code}" == 200 ]] ||
    { printf '  FAILED   the work network'"'"'s client: HTTP %s reading AdGuard'"'"'s clients\n' "${code}" >&2; return 1; }
  plan="$(python3 -I -c "${CLIENT_PY}" plan "${BODY}" "${WORK_CLIENT}" "${work_net}")" ||
    { printf '  FAILED   the work network'"'"'s client: AdGuard'"'"'s clients are not the JSON v1.0.3 serves\n' >&2; return 1; }
  did="${plan%%$'\t'*}"
  case "${did}" in
    none) printf '  none     the work network'"'"'s client: WORK_SUBNET is empty\n'; return 0 ;;
    present) printf '  present  the work network'"'"'s client, %s, out of the query log and statistics\n' "${work_net}"; return 0 ;;
    taken) printf '  FAILED   the work network'"'"'s client: %s\n' "${plan#*$'\t'}" >&2; return 1 ;;
    add|update|delete) ;;
    *) printf '  FAILED   the work network'"'"'s client: no plan for it\n' >&2; return 1 ;;
  esac
  printf '%s' "${plan#*$'\t'}" >"${WORK}/client.json"
  code="$(api POST "/control/clients/${did}" "@${WORK}/client.json")"
  response="$(head -c 200 "${BODY}")"
  if [[ "${code}" != 200 ]] || [[ "$(api GET /control/clients)" != 200 ]] ||
     ! after="$(python3 -I -c "${CLIENT_PY}" plan "${BODY}" "${WORK_CLIENT}" "${work_net}")" ||
     [[ "${after}" != present && "${after}" != none ]]; then
    printf '  FAILED   the work network'"'"'s client: HTTP %s %s\n' "${code}" "${response}" >&2
    return 1
  fi
  case "${did}" in
    delete) printf '  removed  the work network'"'"'s client, now that WORK_SUBNET is empty\n' ;;
    add) printf '  added    the work network'"'"'s client, %s, out of the query log and statistics\n' "${work_net}" ;;
    update) printf '  replaced the work network'"'"'s client, %s, out of the query log and statistics\n' "${work_net}" ;;
  esac
  return 0
}

# The topics' lists and the services follow ADGUARD_BLOCK only once AdGuard's
# catalogue knows each of its words, so a mistyped word changes neither.
converge_all() {
  local rc=0 full
  if full="$(catalogue)"; then
    converge_topics || rc=1
    converge_services "${full}" || rc=1
  else
    printf '  FAILED   the topics'"'"' lists and the blocked services, left as they were: %s\n' "${full//$'\n'/ }" >&2
    rc=1
  fi
  converge_rules vacuum "${want}" || rc=1
  converge_rules tv "${want_tv}" || rc=1
  converge_rules quest "${want_quest}" || rc=1
  converge_rules work "${want_work}" || rc=1
  converge_rules media "${want_media}" || rc=1
  converge_rules topics "${want_topics}" || rc=1
  converge_client || rc=1
  return "${rc}"
}

if [[ "${MODE}" == rules ]]; then
  converge_all
  exit $?
fi

existing="$(listed_urls)" || exit 1

added=0 present=0 failed=0
while IFS=$'\t' read -r name url; do
  [[ -z "${name}" || "${name}" == \#* ]] && continue
  [[ -n "${url}" ]] || { echo "  malformed line: ${name}" >&2; failed=$((failed + 1)); continue; }

  if grep -qxF "${url}" <<<"${existing}"; then
    printf '  present  %s\n' "${name}"
    present=$((present + 1))
    continue
  fi

  payload="$(python3 -c 'import json,sys; print(json.dumps({"name":sys.argv[1],"url":sys.argv[2],"whitelist":False}))' \
             "${name}" "${url}")"
  # AdGuard v1.0.3 downloads the list inside this request, with a client
  # that gives up after five minutes, and answers 200 "OK <n> rules" only once
  # it holds the list. Every refusal is a 400 carrying the reason
  # (internal/filtering/http.go L66-L183, internal/home/httpclient.go L74-L78
  # and web.go L44). So the wait outlasts AdGuard's own, and a request cut off
  # before its answer is judged by what AdGuard holds afterwards.
  code="$(api POST /control/filtering/add_url "${payload}" 320)"
  response="$(head -c 300 "${BODY}")"
  if [[ "${code}" == 200 && "${response}" == "OK "* ]]; then
    printf '  added    %s (%s)\n' "${name}" "${response#OK }"
    added=$((added + 1))
  elif [[ "${code}" != 4* ]] && grep -qxF "${url}" <<<"$(listed_urls 2>/dev/null)"; then
    printf '  added    %s (HTTP %s, but AdGuard now holds it)\n' "${name}" "${code}"
    added=$((added + 1))
  else
    printf '  FAILED   %s\n           HTTP %s %s\n' "${name}" "${code}" "${response:-no response}" >&2
    failed=$((failed + 1))
  fi
done < "${LISTS}"

# Disabling is a filter write that unloads the copy and downloads nothing
# (internal/filtering/filter.go L146-L160), and a disabled list is neither
# refreshed nor loaded (L286, L680). Judged, like an add, by what AdGuard holds
# afterwards.
disabled=0 undisabled=0
if ! twice="$(dns_filter_twice)"; then
  undisabled=1
else
  while IFS=$'\t' read -r payload copy; do
    [[ -n "${payload}" ]] || continue
    code="$(api POST /control/filtering/set_url "${payload}" 180)"
    response="$(head -c 300 "${BODY}")"
    if [[ "${code}" != 4* ]] && after="$(dns_filter_twice 2>/dev/null)" &&
       ! grep -qxF "${payload}"$'\t'"${copy}" <<<"${after}"; then
      printf '  disabled %s, a second copy of filter_1\n' "${copy}"
      disabled=$((disabled + 1))
    else
      printf '  FAILED   to disable %s, a second copy of filter_1\n           HTTP %s %s\n' \
        "${copy}" "${code}" "${response:-no response}" >&2
      undisabled=$((undisabled + 1))
    fi
  done <<<"${twice}"
fi

unruled=0
converge_all || unruled=1

echo
echo "${added} added, ${present} already present, ${disabled} disabled, $((failed + undisabled + unruled)) failed."
[[ ${added} -gt 0 ]] && cat <<'NOTE'

AdGuard downloaded each list as it was added, and the counts above are its own.
These lists total roughly 65 MB of rules, most of it HaGeZi's Threat
Intelligence Feeds. Watch AdGuard's memory on a 4 GB Pi.
NOTE
[[ ${disabled} -gt 0 ]] && cat <<'NOTE'

AdGuard holds the AdGuard DNS filter as filter_1. Each copy at the list's
source address, which filters.tsv named until October 2026, is disabled now
and may be deleted in Filters, DNS blocklists: nothing adds one back.
NOTE
[[ ${failed} -gt 0 ]] && cat >&2 <<'NOTE'

AdGuard refuses a list it cannot download, so a FAILED list is not loaded.
Check that its URL is still live and that the Pi reaches it, then run this again.
NOTE
[[ ${undisabled} -gt 0 ]] && cat >&2 <<NOTE

AdGuard may still load the AdGuard DNS filter twice: as filter_1, and at
${DNS_FILTER_SOURCE}.
Disable the second in Filters, DNS blocklists, or run this again.
NOTE
exit $(( failed + undisabled + unruled > 0 ? 1 : 0 ))
