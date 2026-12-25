"""The firewall walk the VMs' validate.sh scripts share: each table nft
lists, read as nftables evaluates it, and the flows a host's model is held
to. Imported by those scripts' own checks, which name the model, with this
directory on sys.path. Standard library only.
"""
import ipaddress
import json
import re

ip, net = ipaddress.ip_address, ipaddress.ip_network

# What no container, and no account the stacks run as, may reach, whatever a
# private set says: the home ranges, the provider's shared range, loopback,
# link-local, this network, multicast and the reserved block.
HOME = [net(n) for n in ("0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16",
                         "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4", "240.0.0.0/4")]
WEB = {("tcp", 80), ("tcp", 443), ("udp", 443)}
# Beyond TCP and UDP, by family: every ICMP or ICMPv6 type nft has a name
# for (it lists any other as a number, which the walk cannot read).
ICMP = {4: ("icmp", "echo-reply destination-unreachable source-quench redirect echo-request"
            " router-advertisement router-solicitation time-exceeded parameter-problem timestamp-request"
            " timestamp-reply info-request info-reply address-mask-request address-mask-reply"),
        6: ("icmpv6", "destination-unreachable packet-too-big time-exceeded parameter-problem echo-request"
            " echo-reply mld-listener-query mld-listener-report mld-listener-done nd-router-solicit"
            " nd-router-advert nd-neighbor-solicit nd-neighbor-advert nd-redirect router-renumbering"
            " ind-neighbor-solicit ind-neighbor-advert mld2-listener-report")}
# What a VM's input chain takes from anywhere beyond SSH, DHCP and the Pi's
# published ports: the ICMP types the templates list, and the two Walk.pinged
# holds to LAN_IF. Fixed here, not read from a table, so a type added there
# fails until it is added here too.
LISTED = {("icmp", t) for t in "echo-request destination-unreachable time-exceeded".split()}
LISTED |= {("icmpv6", t) for t in ("destination-unreachable packet-too-big time-exceeded parameter-problem"
                                     " echo-request nd-router-advert nd-neighbor-solicit nd-neighbor-advert"
                                     " echo-reply mld-listener-query").split()}
DHCP = ("udp", 67, 68)


def edges(lo, hi):
    """An address span's edges and either side of them, and its middle."""
    top = 2 ** (32 if lo.version == 4 else 128) - 1
    return {(ipaddress.IPv6Address if lo.version == 6 else ipaddress.IPv4Address)(p)
            for p in (int(lo) - 1, int(lo), (int(lo) + int(hi)) // 2, int(hi), int(hi) + 1) if 0 <= p <= top}


def home(addr):
    return any(addr in h for h in HOME)


class Unreadable(Exception):
    pass

class Table:
    """One table as `nft -j list table` gives it, evaluated as the kernel
    evaluates it for a new connection: every chain on a hook sees it, the
    first verdict in each decides, else its policy, and a drop in any is
    final. A rule the evaluator cannot read is reported through fail and left
    out, so it never passes unread."""

    def __init__(self, path, label, fail):
        self.label, self.sets, self.chains, self.rules, self.named_protos = label, {}, {}, {}, set()
        with open(path, encoding="utf-8") as f:
            nodes = json.load(f)["nftables"]
        for node in nodes:
            if isinstance(node, dict) and "set" in node:
                self.sets[node["set"]["name"]] = node["set"]
            elif isinstance(node, dict) and "chain" in node:
                self.chains[node["chain"]["name"]] = node["chain"]
                self.rules.setdefault(node["chain"]["name"], [])
            elif isinstance(node, dict) and "rule" in node:
                self.rules.setdefault(node["rule"]["chain"], []).append(node["rule"])
        self.walked, self.hooks, self.met, self.source = {}, {}, set(), {}
        for name, chain in self.chains.items():
            if "hook" in chain:
                self.hooks.setdefault(chain["hook"], []).append(chain)
            self.walked[name] = []
            for rule in self.rules[name]:
                try:
                    self.walked[name].append(self.readable(rule))
                    self.source[name, len(self.walked[name]) - 1] = rule
                except Unreadable as e:
                    fail(f"the walk cannot read a rule in {label}'s chain {name}: it {e}: "
                         f"{json.dumps(rule.get('expr'))[:160]}")

    def strings(self, right):
        # A named set is the names it holds, as an address set is its
        # addresses below. Read as one name, `iifname @trusted accept` would
        # match no flow, whatever the set opened.
        if isinstance(right, str) and right.startswith("@"):
            if right[1:] not in self.sets:
                raise Unreadable(f"names {right}, which the table does not hold")
            right = {"set": self.sets[right[1:]].get("elem", [])}
        values = right["set"] if isinstance(right, dict) and "set" in right else right
        values = values if isinstance(values, list) else [values]
        if not all(isinstance(v, str) for v in values):
            raise Unreadable(f"compares with {json.dumps(right)}")
        return values

    def protocols(self, right):
        # nft lists ICMPv6 by its name in /etc/protocols. Each one the table
        # names is walked as well (below).
        names = {{"ipv6-icmp": "icmpv6"}.get(n, n) for n in self.strings(right)}
        self.named_protos.update(names)
        return names

    def spans(self, right, kind):
        # The addresses or ports a value holds, as (first, last) spans.
        if isinstance(right, str) and right.startswith("@"):
            if right[1:] not in self.sets:
                raise Unreadable(f"names {right}, which the table does not hold")
            return self.spans(self.sets[right[1:]].get("elem", []), kind)
        if isinstance(right, dict) and "set" in right:
            return self.spans(right["set"], kind)
        if isinstance(right, list):
            return [s for v in right for s in self.spans(v, kind)]
        if isinstance(right, dict) and isinstance(right.get("elem"), dict):
            return self.spans(right["elem"].get("val"), kind)
        try:
            if isinstance(right, dict) and isinstance(right.get("range"), list):
                return [tuple(map(int if kind == "port" else ip, right["range"]))]
            if kind == "port":
                return [(int(right), int(right))]
            if isinstance(right, dict) and isinstance(right.get("prefix"), dict):
                n = net(f"{right['prefix']['addr']}/{right['prefix']['len']}", strict=False)
                return [(n[0], n[-1])]
            return [(ip(right), ip(right))]
        except (TypeError, ValueError):
            raise Unreadable(f"compares with {json.dumps(right)}") from None

    def test(self, m):
        # Each match, made a test of a flow. A packet a payload match cannot
        # apply to, an IPv6 one to `ip saddr` or a UDP one to `tcp dport`,
        # fails it whatever the operator, as nft's implied dependency makes it.
        left, op, right = m.get("left"), m.get("op"), m.get("right")
        if op not in ("==", "!=", "in") or not isinstance(left, dict) or len(left) != 1:
            raise Unreadable(f"matches {json.dumps(m)}")
        want = op != "!="
        kind, what = next(iter(left.items()))
        key = what.get("key") if isinstance(what, dict) else None
        if kind == "meta" and key in ("iifname", "oifname", "iif", "oif"):
            side, names = key[0] + "if", self.strings(right)
            return lambda f: any(f[side] == n or (n.endswith("*") and f[side].startswith(n[:-1])) for n in names) == want
        # What no socket sent, the kernel's own neighbour discovery among it,
        # has no UID, and no rule that asks for one matches it, != included.
        if kind == "meta" and key == "skuid":
            uids = {int(u) for u in (right["set"] if isinstance(right, dict) and "set" in right else [right])}
            return lambda f: f.get("uid") is not None and (f["uid"] in uids) == want
        if kind == "meta" and key == "l4proto":
            names = self.protocols(right)
            return lambda f: (f["proto"] in names) == want
        if kind == "meta" and key in ("nfproto", "protocol"):
            names = set(self.strings(right))
            return lambda f: bool(names & ({"ipv4", "ip"} if f["src"].version == 4 else {"ipv6", "ip6"})) == want
        # Every flow walked is sent to one host, never broadcast or multicast.
        if kind == "meta" and key == "pkttype":
            one = bool({"host", "unicast"} & set(self.strings(right)))
            return lambda f: one == want
        # Every flow walked is a new connection, DNAT'd or not, but where the
        # walk says conntrack calls it otherwise.
        if kind == "ct" and key == "state":
            states = self.strings(right)
            return lambda f: (f.get("ct", "new") in states) == want
        if kind == "ct" and key == "status":
            dnat = "dnat" in self.strings(right)
            return lambda f: (f["dnat"] and dnat) == want
        if kind == "payload":
            proto, field = what.get("protocol"), what.get("field")
            if proto in ("ip", "ip6") and field in ("saddr", "daddr"):
                family, side = (4 if proto == "ip" else 6), ("src" if field == "saddr" else "dst")
                held = [(lo, hi) for lo, hi in self.spans(right, "addr") if lo.version == family]
                return lambda f: f[side].version == family and any(lo <= f[side] <= hi for lo, hi in held) == want
            if (proto, field) in (("ip", "protocol"), ("ip6", "nexthdr")):
                family, names = (4 if proto == "ip" else 6), self.protocols(right)
                return lambda f: f["src"].version == family and (f["proto"] in names) == want
            if proto in ("tcp", "udp", "th") and field in ("sport", "dport"):
                protos, held = (("tcp", "udp") if proto == "th" else (proto,)), self.spans(right, "port")
                return lambda f: f["proto"] in protos and any(lo <= f[field] <= hi for lo, hi in held) == want
            # An ICMP flow carries its type where a port would be.
            if proto in ("icmp", "icmpv6") and field == "type":
                names = self.strings(right)
                return lambda f: f["proto"] == proto and (f["dport"] in names) == want
        raise Unreadable(f"matches {json.dumps(left)}")

    def keeps_to_ports(self, m):
        # A th port is two bytes at a place in any transport header, a port
        # only in TCP's and UDP's: in GRE's it is the protocol carried, 2048
        # for IPv4. The walk gives other protocols no ports, so a rule
        # matching one is read only where it keeps to TCP and UDP.
        left = m["left"].get("payload") or {"protocol": "meta", "field": (m["left"].get("meta") or {}).get("key")}
        return m["op"] in ("==", "in") and (left["protocol"], left["field"]) in (
            ("meta", "l4proto"), ("ip", "protocol"), ("ip6", "nexthdr")) and self.protocols(m["right"]) <= {"tcp", "udp"}

    def readable(self, rule):
        tests, verdict, limited, th, kept, cast = [], None, False, False, False, False
        for e in rule.get("expr", []):
            if not isinstance(e, dict) or len(e) != 1 or verdict:
                raise Unreadable("is not matches and statements ending in one verdict")
            k, v = next(iter(e.items()))
            if k == "match":
                tests.append(self.test(v))
                th = th or (v["left"].get("payload") or {}).get("protocol") == "th"
                kept = kept or self.keeps_to_ports(v)
                cast = cast or (v["left"].get("meta") or {}).get("key") == "pkttype"
            elif k == "limit":
                limited = True
            elif k in ("accept", "drop", "reject", "return"):
                verdict = (k, None)
            elif k in ("jump", "goto") and isinstance(v, dict) and v.get("target") in self.rules:
                verdict = (k, v["target"])
            elif k not in ("counter", "log"):
                raise Unreadable(f"has a {k} statement")
        if limited and verdict:
            raise Unreadable("decides by a rate limit")
        if cast and verdict and verdict[0] != "drop":
            raise Unreadable("matches a packet's type and does not drop, while every flow walked is sent to one host")
        if th and not kept:
            raise Unreadable("matches a th port and does not keep to TCP and UDP, the protocols that have one")
        return tests, verdict

    def run(self, name, f, depth=0):
        for n, (tests, verdict) in enumerate(self.walked[name]):
            if verdict is None or not all(t(f) for t in tests):
                continue
            self.met.add((name, n))
            kind, target = verdict
            if kind != "jump" and kind != "goto":
                return {"accept": "pass", "return": None}.get(kind, "drop")
            if depth > 16:
                raise Unreadable("jumps more than 16 chains deep")
            got = self.run(target, f, depth + 1)
            if got or kind == "goto":
                return got
        return None

    def decide(self, hook, f):
        # Every chain on the hook sees the packet, and a drop in any of them
        # is final.
        for chain in self.hooks.get(hook, []):
            if (self.run(chain["name"], f) or {"accept": "pass"}.get(chain.get("policy", "accept"), "drop")) != "pass":
                return "drop"
        return "pass"

    def untried(self):
        """Each accept no walked flow met, which no expectation has judged: an
        opening keyed on what no flow carries, such as a source and a
        destination port together, passes otherwise. Loopback's and those of
        a connection already open are left out."""
        for (name, n), rule in self.source.items():
            if (name, n) in self.met or (self.walked[name][n][1] or ("",))[0] != "accept":
                continue
            matches = [e["match"] for e in rule["expr"] if "match" in e]
            key = lambda m, kind: (m["left"].get(kind) or {}).get("key") if isinstance(m["left"], dict) else None
            if any(key(m, "ct") == "state" and m["op"] in ("==", "in") and
                   set(self.strings(m["right"])) <= {"established", "related"} for m in matches):
                continue
            if any(key(m, "meta") in ("iif", "iifname") and m["op"] == "==" and m["right"] == "lo" for m in matches):
                continue
            yield f"no walked flow meets an accept in {self.label}'s chain {name}, so nothing judges it: " \
                  f"{json.dumps(rule['expr'])[:200]}"

    def named(self):
        """Every address and port the table names, walked at its edges and
        either side of them: a rule keyed on one is tried where it begins and
        ends, not only where one is feared."""
        addrs, ports = set(), {"sport": set(), "dport": set()}
        for s in self.sets.values():
            if s.get("type") in ("ipv4_addr", "ipv6_addr"):
                addrs |= {a for lo, hi in self.spans(s.get("elem", []), "addr") for a in edges(lo, hi)}
        for rule in (r for chain in self.rules.values() for r in chain):
            for e in rule.get("expr", []):
                m = e.get("match") or {}
                left, right = m.get("left") or {}, m.get("right")
                field = (left.get("payload") or {}).get("field")
                if field in ("saddr", "daddr") and not (isinstance(right, str) and right.startswith("@")):
                    addrs |= {a for lo, hi in self.spans(right, "addr") for a in edges(lo, hi)}
                elif field in ("sport", "dport"):
                    ports[field] |= {p for lo, hi in self.spans(right, "port") for p in (lo - 1, lo, hi, hi + 1)
                                     if 0 < p < 65536}
        return addrs, ports


class Walk:
    """Flows held to a model, each counted, each wrong one grouped by what it
    should have shown, with its first example."""

    def __init__(self):
        self.groups, self.total = {}, 0

    def expect(self, table, want, hook, label, iif, src, oif, dst, proto, sport, dport, dnat=False, uid=None, ct="new"):
        self.total += 1
        got = table.decide(hook, {"iif": iif or "", "oif": oif or "", "src": src, "dst": dst, "proto": proto,
                                  "sport": sport, "dport": dport, "dnat": dnat, "uid": uid, "ct": ct})
        if got != want:
            g = self.groups.setdefault(f"{table.label}: {label}", [0, ""])
            g[0] += 1
            at = lambda a, p: (f"[{a}]" if a.version == 6 else f"{a}") + (f":{p}" if isinstance(p, int) else "")
            kind = ("" if ct == "new" else f"{ct} ") + (f"{proto} {dport}" if isinstance(dport, str) else proto)
            who = f" as UID {uid}" if uid is not None else ""
            g[1] = g[1] or (f"{kind} from {at(src, sport)}{' on ' + iif if iif else ''}{who} to {at(dst, dport)}"
                            f"{' on ' + oif if oif else ''} {'passes' if got == 'pass' else 'is dropped'}")

    def pinged(self, table, lan_if, vm, near, far, flows, others):
        """What a VM's own table passes for smoke.sh's ping of ff02::1 to hear
        an answer, on LAN_IF alone, and that nothing passes with it. Without
        any of it the check that Proxmox passes no IPv6 could never fail (the
        estate's docs/decisions.md, A VM's own firewall lets its IPv6 check
        fail). NEAR are IPv4 senders and FAR the IPv6 addresses walked."""
        here = ip("fe80::2")

        def held(passes, hook, label, src, dst, flow, ct="new"):
            for on in (lan_if, "wg0") if passes else (lan_if,):
                iif, oif = (on, None) if hook == "input" else (None, on)
                self.expect(table, "pass" if passes and on == lan_if else "drop", hook, label, iif, src, oif, dst, *flow,
                            ct=ct)

        for src in far:
            held(True, "input", "the LAN's multicast querier, or no host may find this VM", src, here,
                 ("icmpv6", None, "mld-listener-query"))
        # conntrack keeps no connection for a ping sent to a group, so it calls
        # each answer invalid.
        for src in (*near, *far):
            for flow in flows + others[src.version]:
                answer = flow == ("icmpv6", None, "echo-reply")
                held(answer, "input", "an answer to smoke.sh's ping of ff02::1" if answer else
                     "nothing else that conntrack calls invalid reaches this VM", src, vm if src.version == 4 else here, flow,
                     ct="invalid")
        # What no account sent has no UID: the kernel's own. Of its IPv6 pass
        # its answers to who holds this VM's address and to which multicast
        # groups it hears. A host that hears the ping needs the first to answer
        # it, and a bridge that snoops the second.
        for dst in (ip("ff02::1"), *far):
            for flow in flows + others[6]:
                answer = flow in [("icmpv6", None, t) for t in ("nd-neighbor-advert", "mld-listener-report", "mld2-listener-report")]
                held(answer, "output", "the kernel's answers to its neighbours" if answer else
                     "nothing else of the kernel's own IPv6 leaves", here, dst, flow)

    def wrong(self):
        return sum(n for n, _ in self.groups.values())

    def report(self, limit=12):
        return [f"FAIL   {label}: {n} wrong, such as {example}" for label, (n, example) in list(self.groups.items())[:limit]]


def flows_for(tables, extra_ports=()):
    """The TCP and UDP flows every walk tries: the ports any of the tables
    name, at their edges, a set of well-known ones, and the extra given."""
    ports = {"sport": set(), "dport": set()}
    named = set()
    for t in tables:
        a, p = t.named()
        named |= a
        ports["sport"] |= p["sport"]
        ports["dport"] |= p["dport"]
    dports = dict.fromkeys([443, 80, 22, 53, 25, 465, 587, 123, 2222, 3000, 3128, 5000, 5353, 8006, 8080, 8086, 9000,
                            9999, *sorted(extra_ports), *sorted(ports["dport"])])
    flows = [(p, 40000, d) for p in ("tcp", "udp") for d in dports]
    flows += [(p, s, d) for p in ("tcp", "udp") for s in sorted(ports["sport"]) for d in (68, 443, 9999)]
    beyond = sorted((set().union(*(t.named_protos for t in tables)) - {"tcp", "udp", "icmp", "icmpv6"}) |
                    {"gre", "esp", "ah", "sctp"})
    others = {v: [(p, None, ty) for ty in types.split()] + [(b, None, None) for b in beyond]
              for v, (p, types) in ICMP.items()}
    return named, flows, others


def tables_of(path):
    """Each table a `nft -j list ruleset` holds, by family and name."""
    held = {}
    with open(path, encoding="utf-8") as f:
        nodes = json.load(f)["nftables"]
    for node in nodes:
        kind, body = next(iter(node.items()))
        if kind != "metainfo":
            held.setdefault(f"{body['family']} {body['name' if kind == 'table' else 'table']}", []).append(node)
    return held


# A statement naming a table: table, add, create, delete, destroy or flush
# table, with its family, which is ip where none is written.
NAMED_TABLE = re.compile(r"(?:^|[;{}\s])(?:(?:add|create|delete|destroy|flush)\s+)?table\s+"
                         r"(?:(ip|ip6|inet|arp|bridge|netdev)\s+)?([A-Za-z_][A-Za-z0-9_.-]*)")
FLUSH_RULESET = re.compile(r"(?:^|[;{}\s])flush\s+ruleset\b")


def named_tables(path):
    """Each table a file's own statements name, by family and name, and
    whether one flushes the whole ruleset. A table made and then deleted in
    the file leaves a scratch namespace as it found it, so only the text
    shows it would delete a table of that name on the host."""
    names, flushes = set(), False
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.split("#", 1)[0]
            flushes = flushes or bool(FLUSH_RULESET.search(line))
            names.update("%s %s" % (m.group(1) or "ip", m.group(2)) for m in NAMED_TABLE.finditer(line))
    return names, flushes


def alone(own, before_path, after_path):
    """What a file loaded whole did beside its own table: the tables it
    defined and the ones it changed."""
    before, after = tables_of(before_path), tables_of(after_path)
    return sorted(set(after) - set(before) - {own}), sorted(t for t in before if after.get(t) != before[t])


def held_alone(own, path, listing):
    """The lines a check prints of whether the file at PATH holds table OWN
    and nothing else. firewall.sh loads a file whole, so another table in it,
    a prerouting chain giving what arrives on LAN_IF the Pi's address, say,
    would take effect unwalked, and a flush or a delete in it, such as the
    `flush ruleset` heading Debian's own nftables.conf, would empty another's
    table. LISTING is validate-lib.sh's nft_listing prefix: the ruleset before
    the file and after it, beside a stand-in for another's table. The file's
    own text is held to its table too, since a table made and deleted within
    it leaves that namespace as it found it, and on the VM would delete a
    table of that name, such as fail2ban's."""
    beside, touched = alone(own, listing + "-before.json", listing + "-after.json")
    named, flushes = named_tables(path)
    others, file = sorted(named - {own}), f"FAIL table {own}'s file"
    out = []
    if flushes:
        out.append(f"{file} flushes the whole ruleset: on the VM that empties every other table")
    if others:
        out.append(f"{file} names table {', '.join(others)} beside its own: one made and deleted there leaves this"
                   " check's namespace as it found it, and on the VM deletes that table")
    if beside:
        out.append(f"{file} defines table {', '.join(beside)} beside it: firewall.sh would load it, and nothing here"
                   " walks it")
    if touched:
        out.append(f"{file} flushes, deletes or adds to table {', '.join(touched)}, standing here for another's:"
                   " firewall.sh would do the same to it")
    return out or [f"OK table {own}'s file holds that table alone, names no other, and leaves the tables beside it as"
                   " it found them"]
