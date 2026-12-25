"""The firewall Proxmox keeps around a VM, walked as Proxmox evaluates it and
held to what docs/01-proxmox.md promises. Imported from tools/ by the VMs'
validate.sh, which name what is their VM's own. Standard library only.

Past the source filter, each rule of the direction in order, the first match
deciding, else the policy. A rule's addresses decide the family it exists in.
The internet the file lists is held to the complement of the set the VM's own
ruleset calls private, so the two firewalls agree on what is home.
media/docs/records.md records the same file read by Proxmox's own compiler and
simulator, and smoke.sh proves the host enforces it.
"""
import ipaddress
import os
import re

ip, net = ipaddress.ip_address, ipaddress.ip_network

WANT = {"enable": ("1", "the firewall is off"), "dhcp": ("0", "DHCP passes, for an address that is fixed"),
        "ipfilter": ("1", "the VM may send as any address"), "macfilter": ("1", "the VM may send as any MAC"),
        "ndp": ("0", "IPv6 neighbour discovery passes"), "radv": ("0", "the VM may advertise itself as an IPv6 router"),
        "policy_in": ("DROP", "what no rule admits reaches the VM"),
        "policy_out": ("DROP", "what no rule admits leaves the VM")}
LEVELS = ("emerg", "alert", "crit", "err", "warning", "notice", "info", "debug", "nolog")
PROBES = ([("tcp", p) for p in (22, 53, 80, 443, 445, 3128, 8006)]
          + [("udp", p) for p in (53, 67, 68, 123, 137, 1900, 5353)] + [("icmp", None)])


def addresses(value):
    nets = [net(a) for a in value.split(",")]
    if len({n.version for n in nets}) != 1:
        raise ValueError("mixes IPv4 and IPv6")
    return nets


def read_rule(line):
    """One line of [RULES] as its parts, or ValueError for one this cannot
    read."""
    words = line.split(" #", 1)[0].split()
    if len(words) < 2 or words[0] not in ("IN", "OUT") or words[1] not in ("ACCEPT", "DROP", "REJECT"):
        raise ValueError("is not DIRECTION ACTION")
    rule, flags = {"dir": words[0], "action": words[1]}, words[2:]
    if len(flags) % 2:
        raise ValueError("has a flag without a value")
    for flag, value in zip(flags[::2], flags[1::2]):
        if flag in ("-source", "-dest"):
            rule[flag] = addresses(value)
        elif flag == "-p" or flag == "-log" and value in LEVELS:
            rule[flag] = value
        elif flag == "-dport" and rule.get("-p") in ("tcp", "udp"):
            rule[flag] = [(int(s[0]), int(s[-1])) for s in (p.split(":") for p in value.split(","))]
        else:
            raise ValueError(f"uses {flag}, which the walk does not model")
    return rule


def edges(n):
    """A block's first, middle and last address and its two neighbours: where
    the file's internet and the complement of the private set differ at all,
    one of them changes at a boundary, so an address either side is walked.
    Each is made in its block's own family: ::1 is an integer below 2**32, and
    taken as IPv4 it would walk 0.0.0.1, never the address the rule names."""
    lo, hi = int(n.network_address), int(n.broadcast_address)
    make = ipaddress.IPv4Address if n.version == 4 else ipaddress.IPv6Address
    return {make(p) for p in (lo - 1, lo, (lo + hi) // 2, hi, hi + 1) if 0 <= p < 2 ** n.max_prefixlen}


def walk(host, template, published=(), spoofed=(), internet=(("tcp", 443), ("udp", 51820)), devices=(), to_devices=(),
         from_pi=None):
    """The lines a check prints of the file in PVEFW, over the values in the
    environment. HOST names the VM's address, and TEMPLATE its own ruleset.
    PUBLISHED are the ports the Pi must reach, SPOOFED addresses the VM must
    not send as beyond a fixed few, INTERNET the protocols and ports it must
    reach out there. DEVICES are addresses at home let in to TO_DEVICES'
    protocols and ports and nothing else. FROM_PI are the only protocols and
    ports the Pi may open here, where it may not open every one."""
    env, out, wrong, count = os.environ, [], [], 0

    def fail(msg):
        out.append("FAIL " + msg)

    vm, pi, admin = ip(env[host]), ip(env["PI_LAN_IP"]), net(env["ADMIN_SUBNET"])
    resolvers = [ip(s.strip()) for s in env["DNS_SERVERS"].split(",") if s.strip()]
    with open(template, encoding="utf-8") as fh:
        block = re.search(r"set private \{.*?elements = \{([^}]*)\}", fh.read(), re.S)
    private = [net(e.strip()) for e in block.group(1).split(",")] if block else []
    if not private:
        fail(f"the walk found no private set in {template}, so what the Proxmox file calls the internet was NOT checked")

    sections, current = {}, None
    for raw in env["PVEFW"].splitlines():
        line = raw.strip()
        head = re.fullmatch(r"\[(OPTIONS|RULES|IPSET ([A-Za-z0-9_-]+))\]", line)
        if head:
            current = head.group(1)
            sections[current] = []
        elif line:
            sections.setdefault(current, []).append(line)
    extra = set(sections) - {"OPTIONS", "IPSET ipfilter-net0", "RULES"}
    if extra:
        fail(f"the Proxmox file has sections the walk does not model: {sorted(map(str, extra))}")
    options = dict(l.split(": ", 1) for l in sections.get("OPTIONS", []) if ": " in l)
    for key, (value, why) in WANT.items():
        if options.get(key) != value:
            fail(f"the Proxmox file sets {key}: {options.get(key)} rather than {value}: {why}")
    held = sections.get("IPSET ipfilter-net0")
    if held != [str(vm)]:
        fail(f"ipfilter-net0 is {held}, not {host} alone: the VM may send as another address")
    rules = []
    for line in sections.get("RULES", []):
        try:
            rules.append(read_rule(line))
        except ValueError as e:
            fail(f"the walk cannot read the Proxmox rule {line!r}: it {e}")

    def verdict(direction, src, dst, proto, dport, policies):
        if direction == "OUT" and src.version == 4 and src != vm:
            return "DROP"
        for r in rules:
            family = {n.version for key in ("-source", "-dest") for n in r.get(key, [])}
            if r["dir"] != direction or (family and src.version not in family):
                continue
            if any(not any(a in n for n in r[key]) for key, a in (("-source", src), ("-dest", dst)) if key in r):
                continue
            if "-p" in r and r["-p"] != proto:
                continue
            if "-dport" in r and not any(lo <= (dport or -1) <= hi for lo, hi in r["-dport"]):
                continue
            return r["action"]
        return policies.get("policy_in" if direction == "IN" else "policy_out", "ACCEPT")

    # Proxmox reads an option it cannot parse as its default, and policy_out's
    # is ACCEPT, so every flow is walked a second time with both policies read
    # so.
    def expect(accept, direction, src, dst, proto, port, label):
        nonlocal count
        count += 1
        shown = f"{direction} {src} -> {dst} {proto}{'/' + str(port) if port else ''}"
        got = verdict(direction, src, dst, proto, port, options)
        if (got == "ACCEPT") != accept:
            wrong.append(f"{label}: {shown} is {got}")
        elif verdict(direction, src, dst, proto, port, {}) != got:
            wrong.append(f"{label}: {shown} is {got} only by the policy, which an unreadable option line would make ACCEPT")

    # The grants vmfirewall.py renders for every VM, and no others.
    def allowed(dst, proto, port):
        return (dst in resolvers and port == 53 and proto in ("tcp", "udp")
                or dst == pi and proto == "tcp" and port in (443, 3128))

    # Beside a fixed few, every port span a rule names, at both ends and either
    # side of them, over TCP and UDP, and every protocol a rule names: a grant
    # on a port or protocol of its own is walked where it begins and ends, not
    # only where one is feared.
    spans = {p for r in rules for lo, hi in r.get("-dport", []) for p in (lo - 1, lo, hi, hi + 1) if 1 <= p <= 65535}
    probes = list(dict.fromkeys(PROBES + [("tcp", p) for p in published]
                                + [(proto, p) for p in sorted(spans) for proto in ("tcp", "udp")]
                                + [(r["-p"], None) for r in rules if "-p" in r]))

    # Out.
    for r in resolvers:
        for proto in ("udp", "tcp"):
            expect(True, "OUT", vm, r, proto, 53, "DNS to DNS_SERVERS")
    expect(True, "OUT", vm, pi, "tcp", 443, "Traefik on the Pi's 443")
    expect(True, "OUT", vm, pi, "tcp", 3128, "Squid on the Pi")
    public = [net("0.0.0.0/0")]
    for r in private:
        public = [p for n in public
                  for p in (n.address_exclude(r) if r.subnet_of(n) else () if n.subnet_of(r) else (n,))]
    named = [n for r in rules if r["dir"] == "OUT" for n in r.get("-dest", []) if n.version == 4]
    for a in sorted(set().union(*(edges(n) for n in (*public, *private, *named)))):
        if any(a in n for n in private):
            for proto, port in probes:
                if not allowed(a, proto, port):
                    expect(False, "OUT", vm, a, proto, port, "home, broadcast and multicast")
        else:
            for proto, port in internet:
                expect(True, "OUT", vm, a, proto, port, "the internet")
    for a in (pi, *resolvers):
        for proto, port in probes:
            if not allowed(a, proto, port):
                expect(False, "OUT", vm, a, proto, port, "the Pi and the resolvers, past their grants")
    # A container's own address among them, as one would leave the VM were its
    # traffic not made the VM's own.
    for src in (pi, vm + 1, *map(ip, spoofed)):
        expect(False, "OUT", src, ip("1.1.1.1"), "tcp", 443, f"a source other than {host}")
    # IPv6 at a few addresses of its own and at the edges of every IPv6 block a
    # rule names, each to each and both ways, on every port probed: an accept
    # keyed on one IPv6 host, link-local or otherwise, is met where it begins.
    six = sorted({*map(ip, ("fe80::1", "fe80::2", "ff02::1", "fd00::1", "2606:4700:4700::1111")),
                  *(a for r in rules for key in ("-source", "-dest") for n in r.get(key, []) if n.version == 6
                    for a in edges(n))})
    for src in six:
        for a in six:
            for proto, port in [*probes, ("icmpv6", None)] if a != src else ():
                expect(False, "OUT", src, a, proto, port, "IPv6")
                expect(False, "IN", src, a, proto, port, "IPv6 in")

    # In. Beside a fixed few, every IPv4 address an IN rule names, at its
    # edges, as a sender and as where it sends: an accept keyed on one host at
    # home, or on an address but the VM's own (a broadcast, a container's
    # routed through the VM) is otherwise never met.
    ssh_and_ping = (("tcp", 22), ("icmp", None))
    for proto, port in [*ssh_and_ping, ("tcp", 443), *(("tcp", p) for p in published)] if from_pi is None else from_pi:
        expect(True, "IN", pi, vm, proto, port, "the Pi, to what it opens here")
    for proto, port in probes if from_pi is not None else ():
        if (proto, port) not in (*from_pi, *(ssh_and_ping if pi in admin else ())):
            expect(False, "IN", pi, vm, proto, port, "the Pi, past what it opens here")
    named_in = {key: {a for r in rules if r["dir"] == "IN" for n in r.get(key, []) if n.version == 4 for a in edges(n)}
                for key in ("-source", "-dest")}
    targets = sorted({vm, *named_in["-dest"]})
    for a in sorted({admin.network_address, admin.broadcast_address, *(s for s in named_in["-source"] if s in admin)}):
        expect(True, "IN", a, vm, "tcp", 22, "SSH from ADMIN_SUBNET")
        expect(True, "IN", a, vm, "icmp", None, "ping from ADMIN_SUBNET")
        for dst in targets:
            for proto, port in probes if a != pi else ():
                if (proto, port) not in ssh_and_ping:
                    expect(False, "IN", a, dst, proto, port, "ADMIN_SUBNET, past SSH and ping")
    known = {ip(d) for d in devices}
    lan = net(f"{vm}/24", strict=False)
    strangers = {lan.network_address + 1, lan.broadcast_address - 1, vm - 1, admin.network_address - 1,
                 *resolvers, ip("8.8.8.8"), *named_in["-source"]} - {pi, vm, *known, *admin}
    for a in sorted(strangers):
        for dst in targets:
            for proto, port in probes:
                expect(False, "IN", a, dst, proto, port, "any other host")
    for d in sorted(known):
        for proto, port in dict.fromkeys([*probes, *to_devices]):
            expect((proto, port) in to_devices, "IN", d, vm, proto, port,
                   "a device let in, to its ports and nothing else")

    if wrong:
        fail(f"the Proxmox file decides {len(wrong)} of {count} walked flows wrongly:")
        out.extend("FAIL   " + w for w in wrong[:12])
    elif not out:
        pi_in = "the Pi" if from_pi is None else "the Pi's " + ", ".join(f"{p} {n}" for p, n in from_pi)
        out.append(f"OK Proxmox's firewall for this VM, walked over {count} flows. In, {pi_in} and ADMIN_SUBNET's SSH and"
                   f" ping{', and the devices it names, to their own ports' if known else ''}. Out, DNS_SERVERS, the Pi's"
                   " 443 and 3128, and the public IPv4 internet. Nothing over IPv6, nothing sent as another address, and"
                   " so whatever the policies read")
    return out
