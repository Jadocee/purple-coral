"""Every router that offers one network IPv6, asked by a solicitation sent there.

  router-adverts.py IFACE [SECONDS]

Sends one ICMPv6 router solicitation on IFACE, as a device does when it joins,
and prints a line for each advertisement that comes within SECONDS, 4 by
default, in which a router must have answered (RFC 4861 §6.2.6):

  router=fe80::1 mac=02:00:00:00:00:01 lifetime=1800 prefixes=2001:db8::/64 dns=2001:db8::53

lifetime is the seconds a device may use the router as its way out, 0 for no
way out. prefixes and dns list the networks and the DNS servers it gives a
device, each empty when it gives none. One it gives for 0 seconds it is taking
back, and is left out.

The solicitation names no sender, so a router keeps nothing of it, and what it
sends back is the advertisement every device on IFACE gets every few minutes
anyway. This host takes nothing from the answer either. Both directions go
through a packet socket (tools/lanask.py), so it needs root, or CAP_NET_RAW.
Exits 0 once the solicitation is sent, whatever answers, and 2 when it cannot
be or the arguments are wrong.
"""

import os
import struct
import sys
from ipaddress import IPv6Address

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from lanask import ask, checksum

ETH_P_IPV6 = 0x86DD
ICMPV6 = 58
ALL_NODES = b"\x33\x33\x00\x00\x00\x01"
ALL_ROUTERS = b"\x33\x33\x00\x00\x00\x02"


def solicit(mac):
    body = b"\x85" + bytes(7)
    ends = bytes(16) + IPv6Address("ff02::2").packed
    body = body[:2] + struct.pack("!H", checksum(ends + struct.pack("!II", len(body), ICMPV6) + body)) + body[4:]
    return ALL_ROUTERS + mac + struct.pack("!HIHBB", ETH_P_IPV6, 6 << 28, len(body), ICMPV6, 255) + ends + body


def advert(frame):
    """What an advertisement offers, as a line, or None for a frame that is no
    advertisement a device takes, as one from beyond the network is not."""
    if len(frame) < 54 or frame[12:14] != b"\x86\xdd" or frame[20:22] != bytes([ICMPV6, 255]):
        return None
    router = IPv6Address(frame[22:38])
    body = frame[54:54 + struct.unpack("!H", frame[18:20])[0]]
    if len(body) < 16 or body[:2] != b"\x86\x00" or not router.is_link_local:
        return None
    prefixes, dns, i = [], [], 16
    while i + 8 <= len(body) and body[i + 1]:
        option = body[i:i + body[i + 1] * 8]
        i += len(option)
        if option[4:8] == bytes(4):
            continue
        if option[0] == 3 and len(option) == 32:
            prefixes.append("%s/%d" % (IPv6Address(option[16:]), option[2]))
        elif option[0] == 25:
            dns += [str(IPv6Address(option[n:n + 16])) for n in range(8, len(option) - 15, 16)]
    return "router=%s mac=%s lifetime=%d prefixes=%s dns=%s" % (
        router, frame[6:12].hex(":"), struct.unpack("!H", body[6:8])[0], ",".join(prefixes), ",".join(dns))


if __name__ == "__main__":
    sys.exit(ask(sys.argv, "a router solicitation", ETH_P_IPV6, solicit, advert, ALL_NODES))
