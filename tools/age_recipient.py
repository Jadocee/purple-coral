#!/usr/bin/env python3
"""Whether BACKUP_AGE_RECIPIENT is a post-quantum age recipient, as
age-keygen prints it after 'public key:', by default from age 1.4 and with
-pq in 1.3: age1pq1 and 1952 letters and digits of bech32, ML-KEM-768 with
X25519, whose last six check the rest. Each host's validate.sh asks it,
and docs/decisions.md says why the estate takes no other kind.

    printf '%s\n' "${value}" | tools/age_recipient.py
                      exit 0, or 1 with the reason on standard output

It reads standard input, never an argument, where a private key put in the
recipient's place would show in the process list.
"""
import sys

CHARSET = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
PQ_HRP = "age1pq"
PQ_LENGTH = 1959


def bech32_hrp(s):
    """The human-readable part of a bech32 string whose checksum holds, or
    None. Without BIP 173's 90-character limit, as age's own encoding has
    none."""
    hrp, _, data = s.rpartition("1")
    if not hrp or len(data) < 6 or any(c not in CHARSET for c in data):
        return None
    chk = 1
    for v in [ord(c) >> 5 for c in hrp] + [0] + [ord(c) & 31 for c in hrp] + [CHARSET.index(c) for c in data]:
        top, chk = chk >> 25, (chk & 0x1FFFFFF) << 5 ^ v
        for i, g in enumerate((0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)):
            chk ^= g if (top >> i) & 1 else 0
    return hrp if chk == 1 else None


def reason(recipient):
    if recipient.startswith("AGE-SECRET-KEY-"):
        return "is a private key, which must stay off this host: put the line age-keygen printed after 'public key:'"
    hrp = bech32_hrp(recipient)
    if hrp == PQ_HRP and len(recipient) == PQ_LENGTH:
        return None
    if hrp == "age" and len(recipient) == 62:
        return ("is an X25519 recipient, which a quantum computer could open later from any copy taken today. "
                "age-keygen makes a post-quantum key by default from age 1.4, and with -pq in 1.3: age1pq1 "
                "and 1952 more")
    if hrp and hrp.startswith("age1"):
        return "is a plugin's recipient (%s), and the estate encrypts to age's own post-quantum one alone" % hrp
    return ("is not an age recipient as age-keygen prints it after 'public key:', age1pq1 and 1952 more "
            "letters and digits, whose last six check the rest: a character is wrong or missing")


if __name__ == "__main__":
    if len(sys.argv) != 1:
        sys.exit("usage: tools/age_recipient.py, the recipient on standard input")
    # Its bytes, since a line of text would end at a carriage return too, which
    # .env keeps in the value and age refuses.
    why = reason(sys.stdin.buffer.read().decode("utf-8", "replace").removesuffix("\n"))
    if why:
        print(why)
        sys.exit(1)
