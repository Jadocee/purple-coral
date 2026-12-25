#!/usr/bin/env python3
"""Why a stack's unit is not up, in lines an operator can paste to others.
stack_tell in tools/podman.sh runs it as root for each unit a wait names:

  tools/stack-why.py <unit> <since> <uid> <env directory> <.env>

It prints, each part only where there is something to show:
- the last lines of the container's log
- those of the unit's own journal, where Podman and crun say why a container
  never started
- what its last failed health check said
- one line for what AppArmor refused the container's processes

<since> is the time to read from, in seconds, and <uid> the account whose
manager runs the unit, 0 for the system's. Standard input gives, on its
first line, the container's .State.Health as JSON when a check of it failed,
then a line for each thread the wait saw: its unit, its process's pid and its
name.

A line that repeats is shown once, where it last came, with how often. A long
one loses its middle, as a wrapped error ends in its cause. Every value that
the units' environment files and .env give under a secret's name is hidden,
and so is whatever has the shape of one. A log that cannot be read is left
out, and the exit is 0 whatever is found. Standard library only.
"""
import glob
import json
import os
import re
import subprocess
import sys
import unicodedata
import urllib.parse

HIDDEN = "[hidden]"
LINES = 10
WIDTH = 200
# The newest entries read of each log, which hold several starts of a unit.
ENTRIES = 2000

# A variable holds a secret by a word of its name, as DB_PASSWORD, apiKey and
# PGPASSWORD do, where VALKEY_HOST does not. AUTH is one only at the end, as
# in REDISCLI_AUTH, since AUTH__METHOD is a setting.
SECRET_WORD = re.compile(r"(.*(password|passwd|passphrase|secret|token|apikey|credential)"
                         r"|pass|pwd|key|salt|seed|private|jwt)s?")
NAME_WORDS = re.compile(r"[A-Z]+(?![a-z])|[A-Z]?[a-z]+")
# What such a name may hold and is no secret: a switch, a small number, a
# file's path or an address with no password in it.
SETTING = re.compile(r"(?i:true|false|yes|no|on|off|none|never|null|enabled|disabled)|[0-9]{0,3}"
                     r"|(file://)?(/[a-z0-9._-]+)+/?|[a-z][a-z0-9+.-]*://[^@\s]*")
# An address that lets in whoever holds it, ntfy's, a heartbeat's or a remote
# log's. Where no password is in it, its last part does.
OPEN_ADDRESS = re.compile(r"(?i)(alert|heartbeat|remote)_url$")

# What reads as a secret in any line: an address's password, what a secret's
# name is given, what looks random after a word for one, as in "a temporary
# password for this session: aB3dE5fG7", and a long random run.
URL_PASSWORD = re.compile(r"(://[^/\s:@]*:)([^/\s@]+)(?=@)")
NAMED = re.compile(r"(?i)((?:pass(?:word|wd|phrase)|secret|token|api[_-]?key|private[_-]?key|credential)"
                   r"[\w.-]{0,40}[\"']?\s{0,3}(?:=>?|:)\s{0,3})([\"']?)([^\s\"',;&}\]]+)")
SPOKEN = re.compile(r"(?i)(\b(?:basic|bearer|pass(?:word|phrase)|secret|token|key)\b(?:[^:=]{0,60}:)?\s{1,3})"
                    r"([^\s\"',;]+)")
ALONE = re.compile(r"\W*\w[\w.-]*:\s+\S+$")
RUN = re.compile(r"(sha256:)?([A-Za-z0-9+/_=~-]{20,})")
HEX = re.compile(r"[0-9a-fA-F-]{32,}")

ESCAPES = re.compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)?|[@-Z\\-_])")
# What differs from one time a line is written to the next: a time, a
# process, an ID, how long it took.
VARIES = re.compile(r"\d{4}[-/]\d\d[-/]\d\d([T ]\d\d:\d\d(:\d\d)?([.,]\d+)?)?( ?Z| ?[+-]\d\d:?\d\d| UTC)?"
                    r"|\d\d:\d\d:\d\d([.,]\d+)?|(?<=\[)\d+(?=\])|(?i:\bpid|\bprocess)[ =:]+\d+|\b0x[0-9a-f]+\b"
                    r"|\b[0-9a-f]{12,}\b|\b\d{6,}(\.\d+)?\b|\b\d+(\.\d+)?\s?(ns|us|µs|ms|s|secs?|seconds?)\b")
# A frame of a stack trace, which stands between an error and the log's end,
# and a field that Node lists of an error though it holds nothing.
FRAME = re.compile(r"\s+at \S|\s+from \S+:\d+|\s+\d+: \S+$|\s+\S+\.(go|s):\d+"
                   r"|goroutine \d+|runtime stack:$|created by \S+|\S+\((0x[0-9a-f]+|[{}, _.?])*\)$"
                   r"|[a-z][a-z0-9]+\s+0x[0-9a-f]+$|\s+\w+: undefined,?$")
# What systemd says of every start and stop, and the ID podman run prints.
ROUTINE = re.compile(r"(Starting|Started|Stopping|Stopped) |\S+: (Scheduled restart job|Consumed |Killing process )"
                     r"|[0-9a-f]{64}$")
CONMON = re.compile(r"^conmon [0-9a-f]+ <n?[a-z]+>: ")


def secret_name(name):
    words = [w.lower() for w in NAME_WORDS.findall(name)]
    return words[-1:] == ["auth"] or any(SECRET_WORD.fullmatch(w) for w in words)


def spelled(value):
    """A pattern for a value as a program may print it: each character but a
    letter or a digit plain, escaped or percent-encoded, and a short value
    only as a word of its own."""
    pattern = ""
    for c in value:
        ways = [c]
        if not (c.isascii() and c.isalnum()):
            ways += ["\\" + c, "\\u%04x" % ord(c), urllib.parse.quote(c, safe="")] + ["+"] * (c == " ")
        pattern += "(?i:%s)" % "|".join(map(re.escape, ways)) if ways[1:] else c
    return pattern if len(value) >= 8 else r"(?<![A-Za-z0-9])%s(?![A-Za-z0-9])" % pattern


def secrets_in(paths):
    """A pattern for every value under a secret's name in the files."""
    values = set()
    for path in paths:
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                lines = f.read().splitlines()
        except OSError:
            continue
        for line in lines:
            name, sep, raw = line.strip().removeprefix("export ").partition("=")
            if not sep or name.startswith("#"):
                continue
            raw = raw.strip()
            quoted = len(raw) > 1 and raw[0] == raw[-1] and raw[0] in "'\""
            bare = raw[1:-1] if quoted else raw.split(" #", 1)[0].rstrip()
            found = {m.group(2) for m in URL_PASSWORD.finditer(bare)}
            found |= set(map(urllib.parse.unquote, found))
            if OPEN_ADDRESS.search(name):
                found |= {bare} if found else {bare, bare.rstrip("/").rpartition("/")[2]}
            elif secret_name(name) and not SETTING.fullmatch(bare):
                found |= {raw, bare, bare.replace("$$", "$"), *bare.split("\\n")}
            values |= found
    longest_first = sorted((v for v in values if len(v) > 3), key=len, reverse=True)
    return re.compile("|".join(map(spelled, longest_first)) or "(?!)")


def generated(text):
    """Whether text reads as made at random, and not as a word, a path, an
    address or a version."""
    text = text.strip(".:!?()[]{}")
    if len(text) < 6 or re.search(r"[.:]|^/", text):
        return False
    return bool(re.search(r"[a-z][A-Z]", text) or re.search(r"[0-9]", text) and re.search(r"[A-Za-z]", text))


def hide(line, secrets):
    line = URL_PASSWORD.sub(r"\1" + HIDDEN, secrets.sub(HIDDEN, line))
    alone = ALONE.match(line)

    def named(m):
        # After a colon a plain word may be prose, as in "bad token: expired".
        given = m.group(2) or "=" in m.group(1) or alone or generated(m.group(3))
        if not given or HIDDEN.startswith(m.group(3)) or SETTING.fullmatch(m.group(3)):
            return m.group(0)
        return m.group(1) + m.group(2) + HIDDEN

    def random(m):
        # A run is random when it changes between capitals, small letters and
        # digits as often as chance would, or is hexadecimal and no digest.
        run = m.group(2)
        kinds = ["0" if c.isdigit() else "a" if c.islower() else "A" for c in run if c.isalnum()]
        turns = sum(a != b for a, b in zip(kinds, kinds[1:]))
        found = len(kinds) >= 20 and turns >= 0.35 * len(kinds) or turns and HEX.fullmatch(run)
        return HIDDEN if found and not m.group(1) else m.group(0)

    line = NAMED.sub(named, line)
    line = SPOKEN.sub(lambda m: m.group(1) + HIDDEN if generated(m.group(2)) else m.group(0), line)
    return RUN.sub(random, line)


def journal(since, *matches):
    """The messages of the newest entries since then that match, the pieces
    of a long line in one. None that cannot be read."""
    try:
        run = subprocess.run(["journalctl", "-q", "--no-pager", "--all", "-o", "json", "-n", str(ENTRIES),
                              "--output-fields=MESSAGE,PRIORITY,CONTAINER_ID_FULL,CONTAINER_PARTIAL_MESSAGE",
                              "--since=@%d" % since, *matches],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60, check=True)
    except (OSError, subprocess.SubprocessError):
        return []
    messages, unfinished = [], {}
    for raw in run.stdout.splitlines():
        entry = json.loads(raw)
        text = entry.get("MESSAGE") or ""
        # One that is not all text comes as the numbers of its bytes.
        if isinstance(text, list):
            text = bytes(text).decode(errors="replace")
        stream = (entry.get("CONTAINER_ID_FULL"), entry.get("PRIORITY"))
        if stream in unfinished:
            messages[unfinished[stream]] += text
        else:
            unfinished[stream] = len(messages)
            messages.append(text)
        if entry.get("CONTAINER_PARTIAL_MESSAGE") != "true":
            del unfinished[stream]
    return messages


def printable(text):
    return "".join(c for c in text if unicodedata.category(c)[0] != "C")


def lines_of(message):
    """A message's lines, each as a terminal would leave it."""
    return [printable(line.rstrip("\r").rpartition("\r")[2].expandtabs(4)).rstrip()
            for line in ESCAPES.sub("", message).split("\n")]


def tail(messages, secrets, shown=()):
    """The messages' last lines, each once, without the blank ones, the rules
    drawn between them, a stack trace's frames and those shown already."""
    last = {}
    for message in messages:
        for line in lines_of(message):
            if re.search(r"[^\W_]{2}", line) and not FRAME.match(line) and line not in shown:
                key = VARIES.sub("#", line)
                last[key] = (line, last.pop(key, ("", 0))[1] + 1)
    lines = []
    for line, times in list(last.values())[-LINES:]:
        line = hide(line.strip(), secrets)
        if len(line) > WIDTH:
            line = line[:WIDTH - 85] + " ... " + line[-80:]
        lines.append(line + (" (%d times)" % times if times > 1 else ""))
    return lines


def field(record, name):
    """One field of an audit record. The kernel writes a name that holds a
    space or a quote in hexadecimal, without quotes."""
    m = re.search(r'\b%s=(?:"([^"]*)"|(\S+))' % name, record)
    if not m:
        return ""
    if m.group(2) and name in ("comm", "name", "peer") and re.fullmatch(r"([0-9A-F]{2})+", m.group(2)):
        return bytes.fromhex(m.group(2)).decode(errors="replace")
    return m.group(2) or m.group(1)


def denials(unit, seen, since):
    """What AppArmor refused the unit's processes, in one line. A record names
    a process by its pid and its thread's name, and many end between two looks
    of the wait: one is the unit's when a look saw its pid there, or saw its
    pid nowhere and its name there."""
    names = {name for owner, _, name in seen if owner == unit}
    owners, kinds = {}, {}
    for owner, pid, _ in seen:
        owners.setdefault(pid, set()).add(owner)
    for record in journal(since, "_TRANSPORT=kernel", '--grep=apparmor="DENIED"'):
        pid, comm = field(record, "pid"), field(record, "comm")
        if unit in owners[pid] if pid in owners else comm in names:
            kind = (comm, field(record, "operation"), field(record, "denied_mask"), field(record, "peer"))
            what = field(record, "signal") or field(record, "capname") or field(record, "name")
            kinds.setdefault(kind, []).append(what)
    if not kinds:
        return ""
    refused = []
    for (comm, operation, mask, peer), whats in sorted(kinds.items(), key=lambda kind: -len(kind[1])):
        what = ", ".join(sorted(set(whats) - {""})[:4])
        refused.append("%s was refused %s%s%s%s" % (comm, operation, what and " " + what, mask and " (%s)" % mask,
                                                    peer and " with peer " + peer))
    if len(refused) > 3:
        refused[2:] = ["%d more kinds" % (len(refused) - 2)]
    total = sum(map(len, kinds.values()))
    return "The kernel's log holds %d AppArmor denial%s for it: %s." % (
        total, "s" * (total > 1), " and ".join(filter(None, (", ".join(refused[:-1]), refused[-1]))))


def main():
    if len(sys.argv) != 6:
        sys.exit("usage: tools/stack-why.py <unit> <since> <uid> <env directory> <.env>")
    unit, since, uid, env_dir, dotenv = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
    told = sys.stdin.buffer.read().decode(errors="replace").split("\n")
    seen = [line.split(" ", 2) for line in told[1:] if line.count(" ") >= 2]
    secrets = secrets_in(glob.glob(os.path.join(glob.escape(env_dir), "*.env")) + [dotenv])

    def show(title, lines):
        print("  " + title, *lines, sep="\n    ")

    logged = journal(since, "CONTAINER_NAME=" + unit, "_UID=" + uid)
    log = tail(logged, secrets)
    if log:
        show("Its log ends:", log)
    # The unit's commands print to standard output, a one-shot's its container's
    # log over again, conmon logs to syslog, and the manager that runs the unit
    # says how each start of it ended.
    shown = {line for message in logged for line in lines_of(message)}
    service, own = unit + ".service", ("_TRANSPORT=stdout", "_TRANSPORT=syslog", "+")
    if uid == "0":
        matches = ("_SYSTEMD_UNIT=" + service, *own, "UNIT=" + service, "_PID=1")
    else:
        matches = ("_SYSTEMD_USER_UNIT=" + service, "_UID=" + uid, *own, "USER_UNIT=" + service, "_UID=" + uid)
    said = tail([CONMON.sub("conmon: ", m) for m in journal(since, *matches) if not ROUTINE.match(m)],
                secrets, shown)
    if said:
        show("Its unit's journal ends:", said)
    checks = [c for c in (json.loads(told[0] or "{}").get("Log") or []) if c["ExitCode"]]
    if checks:
        answer = tail([checks[-1]["Output"]], secrets)
        show("Its last failed health check exited %d%s" % (checks[-1]["ExitCode"], ":" if answer else ", saying nothing."),
             answer)
    refused = denials(unit, seen, since)
    if refused:
        show(hide(printable(refused), secrets), [])


if __name__ == "__main__":
    main()
