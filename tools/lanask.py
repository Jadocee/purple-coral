"""One question sent on a network through a packet socket, and the answers:
what tools/dhcp-offers.py and tools/router-adverts.py share.

  sys.exit(ask(sys.argv, "a DISCOVER", ETH_P_IP, question, answer))

The arguments are IFACE and SECONDS, 4 by default. question takes IFACE's own
hardware address and returns the whole frame to send. answer takes each frame
IFACE gets within SECONDS, and returns the line to print, or None for a frame
that answers nothing. A line is printed once. With group, IFACE takes the
frames sent to that multicast address as well.

A packet socket takes no port that a program on this host may hold, and sees a
frame before the host's firewall does, which on the Pi drops every answer asked
for here. It needs root, or CAP_NET_RAW. ask returns 0 once the question is
sent, whatever answers, and 2 when it cannot be or the arguments are wrong.
Standard library only.
"""

import os
import select
import socket
import struct
import sys
import time

# linux/if_packet.h, which Python's socket leaves out.
SOL_PACKET = 263
PACKET_ADD_MEMBERSHIP = 1
PACKET_MR_MULTICAST = 0


def checksum(data):
    total = sum(struct.unpack("!%dH" % (len(data) // 2), data))
    while total > 0xFFFF:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def ask(argv, what, ethertype, question, answer, group=None):
    if len(argv) not in (2, 3):
        print("usage: %s IFACE [SECONDS]" % os.path.basename(argv[0]), file=sys.stderr)
        return 2
    iface = argv[1]
    try:
        wait = float(argv[2]) if len(argv) == 3 else 4.0
    except ValueError:
        print("SECONDS is a number of seconds, not %s" % argv[2], file=sys.stderr)
        return 2
    try:
        sock = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(ethertype))
        sock.bind((iface, ethertype))
        iface, mac = sock.getsockname()[0], sock.getsockname()[4]
        if len(mac) != 6:
            print("%s has no Ethernet address to send from" % iface, file=sys.stderr)
            return 2
        if group:
            sock.setsockopt(SOL_PACKET, PACKET_ADD_MEMBERSHIP, struct.pack(
                "iHH8s", socket.if_nametoindex(iface), PACKET_MR_MULTICAST, len(group), group))
        sock.send(question(mac))
    except OSError as exc:
        print("could not send %s on %s: %s" % (what, iface, exc.strerror or exc), file=sys.stderr)
        return 2
    seen = set()
    deadline = time.monotonic() + wait
    while (left := deadline - time.monotonic()) > 0 and select.select([sock], [], [], left)[0]:
        frame, addr = sock.recvfrom(65535)
        # A VLAN's frames come to the interface under it too, under the VLAN's
        # name or as another host's. What this host sent comes back as well.
        if addr[0] != iface or addr[2] in (socket.PACKET_OTHERHOST, socket.PACKET_OUTGOING):
            continue
        line = answer(frame)
        if line and line not in seen:
            seen.add(line)
            print(line, flush=True)
    return 0
