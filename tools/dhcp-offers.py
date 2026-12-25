"""Every DHCP server's offer on one network, to a DISCOVER sent there.

  dhcp-offers.py IFACE [SECONDS]

Sends one DHCPDISCOVER on IFACE from IFACE's own hardware address, asking
for the reply by broadcast, and prints a line for each server that offers
within SECONDS, 4 by default:

  server=192.0.2.1 mac=02:00:00:00:00:01 dns=192.0.2.2,198.51.100.1

dns lists the DNS servers the offer hands a device, in its order, and is
empty when it hands none. No REQUEST follows, so no server makes a lease.

Both directions go through a packet socket (tools/lanask.py), so it needs
root, or CAP_NET_RAW, and takes no UDP port, which a DHCP client on IFACE may
hold. Exits 0 once the DISCOVER is sent, whatever answers, and 2 when it cannot
be or the arguments are wrong.
"""

import os
import socket
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from lanask import ask, checksum

ETH_P_IP = 0x0800
COOKIE = b"\x63\x82\x53\x63"


def discover(mac, xid):
    bootp = struct.pack("!BBBBIHH4s4s4s4s16s64s128s", 1, 1, 6, 0, xid, 0, 0x8000,
                        bytes(4), bytes(4), bytes(4), bytes(4), mac + bytes(10), bytes(64), bytes(128))
    options = COOKIE + bytes([53, 1, 1, 55, 4, 1, 3, 6, 54, 255])
    payload = (bootp + options).ljust(300, b"\0")
    udp = struct.pack("!HHHH", 68, 67, 8 + len(payload), 0) + payload
    ip = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(udp), int.from_bytes(os.urandom(2), "big"), 0, 64,
                     socket.IPPROTO_UDP, 0, bytes(4), b"\xff" * 4)
    ip = ip[:10] + struct.pack("!H", checksum(ip)) + ip[12:]
    return b"\xff" * 6 + mac + struct.pack("!H", ETH_P_IP) + ip + udp


def offer(frame, xid):
    """What an offer to xid hands out, as a line, or None when the frame is no
    such offer."""
    if len(frame) < 14 + 20 or frame[12:14] != b"\x08\x00":
        return None
    ip = frame[14:]
    ihl = (ip[0] & 0x0F) * 4
    if ip[0] >> 4 != 4 or ip[9] != socket.IPPROTO_UDP or len(ip) < ihl + 8 + 240:
        return None
    if struct.unpack("!H", ip[ihl + 2:ihl + 4])[0] != 68:
        return None
    bootp = ip[ihl + 8:]
    if bootp[0] != 2 or struct.unpack("!I", bootp[4:8])[0] != xid or bootp[236:240] != COOKIE:
        return None
    fields, i = {}, 240
    while i < len(bootp) and bootp[i] != 255:
        if bootp[i] == 0:
            i += 1
            continue
        if i + 1 >= len(bootp):
            break
        code, size = bootp[i], bootp[i + 1]
        fields.setdefault(code, bootp[i + 2:i + 2 + size])
        i += 2 + size
    if fields.get(53) != b"\x02":
        return None
    server = fields.get(54) or ip[12:16]
    dns = fields.get(6, b"")
    return "server=%s mac=%s dns=%s" % (
        socket.inet_ntoa(server), frame[6:12].hex(":"),
        ",".join(socket.inet_ntoa(dns[n:n + 4]) for n in range(0, len(dns) - len(dns) % 4, 4)))


if __name__ == "__main__":
    XID = int.from_bytes(os.urandom(4), "big")
    sys.exit(ask(sys.argv, "a DISCOVER", ETH_P_IP, lambda mac: discover(mac, XID), lambda frame: offer(frame, XID)))
