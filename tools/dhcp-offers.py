"""Every DHCP server's offer on one network, to a DISCOVER sent there.

  dhcp-offers.py IFACE [SECONDS]

Sends one DHCPDISCOVER on IFACE from IFACE's own hardware address, asking
for the reply by broadcast, and prints a line for each server that offers
within SECONDS, 4 by default:

  server=192.0.2.1 mac=02:00:00:00:00:01 dns=192.0.2.2,198.51.100.1

dns lists the DNS servers the offer hands a device, in its order, and is
empty when it hands none. No REQUEST follows, so no server makes a lease.

Both directions go through a packet socket, so it needs root, or
CAP_NET_RAW. It takes no UDP port, which a DHCP client on IFACE may hold,
and it sees an offer before the host's firewall does, which on the Pi drops
one at the input chain's policy. Exits 0 once the DISCOVER is sent, whatever
answers, and 2 when it cannot be or the arguments are wrong.
"""

import os
import select
import socket
import struct
import sys
import time

ETH_P_IP = 0x0800
PACKET_OUTGOING = 4
COOKIE = b"\x63\x82\x53\x63"


def checksum(header):
    total = sum(struct.unpack("!%dH" % (len(header) // 2), header))
    while total > 0xFFFF:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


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
    """The server's address and the DNS servers an offer to xid hands out,
    or None when the frame is no such offer."""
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
    return (socket.inet_ntoa(server),
            [socket.inet_ntoa(dns[n:n + 4]) for n in range(0, len(dns) - len(dns) % 4, 4)])


def main(argv):
    if len(argv) not in (2, 3):
        print("usage: dhcp-offers.py IFACE [SECONDS]", file=sys.stderr)
        return 2
    iface = argv[1]
    try:
        wait = float(argv[2]) if len(argv) == 3 else 4.0
    except ValueError:
        print("SECONDS is a number of seconds, not %s" % argv[2], file=sys.stderr)
        return 2
    try:
        sock = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(ETH_P_IP))
        sock.bind((iface, ETH_P_IP))
        mac = sock.getsockname()[4]
        if len(mac) != 6:
            print("%s has no Ethernet address to send from" % iface, file=sys.stderr)
            return 2
        xid = int.from_bytes(os.urandom(4), "big")
        sock.send(discover(mac, xid))
    except OSError as exc:
        print("could not send a DISCOVER on %s: %s" % (iface, exc.strerror or exc), file=sys.stderr)
        return 2
    seen = set()
    deadline = time.monotonic() + wait
    while True:
        left = deadline - time.monotonic()
        if left <= 0 or not select.select([sock], [], [], left)[0]:
            break
        frame, addr = sock.recvfrom(65535)
        if addr[2] == PACKET_OUTGOING:
            continue
        got = offer(frame, xid)
        if got is None or got[0] in seen:
            continue
        seen.add(got[0])
        print("server=%s mac=%s dns=%s" % (got[0], frame[6:12].hex(":"), ",".join(got[1])), flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
