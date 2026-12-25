"""The parts of a VM's two firewalls that every VM has alike, for the
firewall_values and proxmox_firewall of each scripts/lib.sh, which import this
from STACK_TOOLS: the values its own ruleset is rendered from, and the file
Proxmox keeps around it (each docs/01-proxmox.md). It reads the environment
load_env exported and needs the standard library alone.
"""
import ipaddress
import re
import sys

RESERVED = ("0.0.0.0/8", "10.0.0.0/8", "100.64.0.0/10", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12",
            "192.168.0.0/16", "224.0.0.0/4", "240.0.0.0/4")


def address(name, value, shown, containers=None):
    """Why VALUE is not one LAN host's address outside CONTAINERS, a line each."""
    try:
        a = ipaddress.IPv4Address(value)
    except ValueError:
        return [f"{shown} is not an IPv4 address"]
    out = []
    if containers and a in ipaddress.ip_network(containers):
        out.append(f"{name} {a} is inside {containers}, the stack's container networks")
    if not a.is_private:
        out.append(f"{name} {a} is not a private address")
    elif a.is_unspecified or a.is_loopback or a.is_link_local or a.is_reserved:
        out.append(f"{name} {a} is not a LAN host's address: it is unspecified, loopback, link-local or reserved")
    return out


def values(env, containers=None):
    """Why LAN_IF, PI_LAN_IP, DNS_SERVERS and ADMIN_SUBNET cannot go into a
    ruleset as they stand, a line each. nft -c takes a range or a second
    address where one belongs, which would admit another host."""
    out = []
    if not re.fullmatch(r"[A-Za-z0-9_.-]{1,15}", env.get("LAN_IF", "")):
        out.append(f"LAN_IF={env.get('LAN_IF', '')!r} is not an interface name")
    out += address("PI_LAN_IP", env.get("PI_LAN_IP", ""), f"PI_LAN_IP={env.get('PI_LAN_IP', '')!r}", containers)
    for s in env.get("DNS_SERVERS", "").split(","):
        out += address("DNS_SERVERS", s.strip(), f"DNS_SERVERS entry {s!r}", containers)
    try:
        admin = ipaddress.IPv4Network(env.get("ADMIN_SUBNET", ""), strict=True)
        if admin.prefixlen < 24:
            out.append(f"ADMIN_SUBNET {admin} is wider than a /24: SSH would be open to most of the LAN")
    except ValueError:
        out.append(f"ADMIN_SUBNET={env.get('ADMIN_SUBNET', '')!r} is not an IPv4 network with its host bits clear")
    return out


def proxmox(env, host, pi_rule, https, extra=()):
    """The file Proxmox keeps around the VM whose address HOST names, or a stop
    that says which value it cannot use. PI_RULE is what follows the Pi's
    address in its own rule, HTTPS the comment on the Pi's 443, and EXTRA the
    rules this VM alone has, before the internet's."""
    try:
        vm = ipaddress.IPv4Address(env.get(host, ""))
        pi = ipaddress.IPv4Address(env.get("PI_LAN_IP", ""))
        admin = ipaddress.IPv4Network(env.get("ADMIN_SUBNET", ""), strict=True)
        resolvers = [ipaddress.IPv4Address(s.strip()) for s in env.get("DNS_SERVERS", "").split(",") if s.strip()]
    except ValueError as e:
        sys.exit(f"cannot render Proxmox's firewall for this VM: {e}")
    if not resolvers:
        sys.exit("cannot render Proxmox's firewall for this VM: DNS_SERVERS is empty")
    public = [ipaddress.ip_network("0.0.0.0/0")]
    for r in map(ipaddress.ip_network, RESERVED):
        public = [p for n in public
                  for p in (n.address_exclude(r) if r.subnet_of(n) else () if n.subnet_of(r) else (n,))]
    public = sorted(ipaddress.collapse_addresses(public))
    dns = ",".join(map(str, resolvers))
    lines = ["[OPTIONS]", "enable: 1", "dhcp: 0", "ipfilter: 1", "macfilter: 1", "ndp: 0", "radv: 0",
             "policy_in: DROP", "policy_out: DROP", "log_level_in: nolog", "log_level_out: info",
             "", "[IPSET ipfilter-net0]", str(vm),
             "", "[RULES]",
             f"IN ACCEPT -source {pi} {pi_rule}",
             f"IN ACCEPT -source {admin} -p tcp -dport 22 # SSH from the admin range",
             f"IN ACCEPT -source {admin} -p icmp # ping from the admin range",
             f"OUT ACCEPT -dest {dns} -p udp -dport 53 # DNS",
             f"OUT ACCEPT -dest {dns} -p tcp -dport 53 # DNS",
             f"OUT ACCEPT -dest {pi} -p tcp -dport 443 # {https}",
             f"OUT ACCEPT -dest {pi} -p tcp -dport 3128 # Squid, which refuses every destination at home",
             *extra]
    chunks = [public[i:i + 10] for i in range(0, len(public), 10)]
    for n, chunk in enumerate(chunks, 1):
        lines.append(f"OUT ACCEPT -dest {','.join(map(str, chunk))} # the internet, {n} of {len(chunks)}")
    lines += ["IN DROP # everything else, whatever policy_in says",
              "OUT DROP -log info # everything else, whatever policy_out says"]
    return "\n".join(lines)
