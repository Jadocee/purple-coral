"""Today's notices from the household job, each sent once, for rent.sh and
bills.sh (docs/06-household.md, sections 13 and 14). Root runs it:

  python3 -I -B scripts/notices.py TOOLS CONFIG_ROOT KIND STATE

KIND is rent or bills: the job leaves today's notices in
CONFIG_ROOT/household/KIND.json. A notice is sent from a file the job wrote
today alone, and once: its key goes into STATE/sent.json once the URL has
taken it, and a key is dropped after 400 days. The file is the stack's
account's, which could put a link or a FIFO where root reads, so it is read as
TOOLS/nofollow.py reads a container's file.

The job writes each notice's body twice, without amounts and with them, and
this chooses by HOUSEHOLD_RENT_ALERT_AMOUNTS or HOUSEHOLD_BILLS_ALERT_AMOUNTS:
true sends amounts and an account's name, false never does, and empty, the
default, sends them only to a URL under DOMAIN, the Pi's own ntfy, inside the
house. A third party's service is never told them unless the operator says
so. Each notice and NOTICE_URL reach curl on its standard input, never as an
argument, which every local account could read while curl ran: an ntfy topic
is the credential, as alert.sh says. What this prints is counts alone, as the
timer's journal keeps every line. It exits 1 when a notice was not delivered.
Standard library only.
"""
import datetime
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse

KEEP = 400 * 86400
# The file, what one of its notices is called, and the variable that chooses
# its bodies.
KINDS = {
    "rent": ("rent.json", "rent notice", "HOUSEHOLD_RENT_ALERT_AMOUNTS"),
    "bills": ("bills.json", "bill notice", "HOUSEHOLD_BILLS_ALERT_AMOUNTS"),
}


def say(level, msg):
    print("%-5s %s" % (level, msg), flush=True)


def line(text, limit):
    """Printable characters alone, so nothing breaks out of a header or the body."""
    return "".join(ch if ch.isprintable() else " " for ch in str(text))[:limit].strip()


def quoted(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main(tools, config_root, kind, state):
    sys.path.insert(0, tools)
    import nofollow

    name, noun, choice_var = KINDS[kind]
    try:
        written = json.loads(nofollow.read(config_root, "household", name, limit=1 << 20))
    except FileNotFoundError:
        say("note", "the job has written no %s yet, so there is no %s to send" % (name, noun))
        return 0
    except (OSError, ValueError) as exc:
        say("FAIL", "%s cannot be read: %s" % (name, exc.strerror if isinstance(exc, OSError) else "it is not JSON"))
        return 1

    # TZ is .env's, as the job's, so both mean the same day.
    today = datetime.date.today().isoformat()
    if not isinstance(written, dict) or written.get("today") != today:
        say("note", "%s is not today's, so no %s is sent: journalctl -u personal-%s.service says why" % (name, noun, kind))
        return 0

    url = os.environ["NOTICE_URL"]
    choice = os.environ.get(choice_var, "")
    host = (urllib.parse.urlsplit(url).hostname or "").lower()
    domain = os.environ.get("DOMAIN", "").lower()
    inside = bool(domain) and (host == domain or host.endswith("." + domain))
    full = choice == "true" or (choice == "" and inside)

    listed = written.get("notices", [])
    # The job writes a handful a day, and the bills one for each at most, so
    # a list of more than 100 is not the job's.
    if not isinstance(listed, list) or len(listed) > 100 or not all(isinstance(n, dict) for n in listed):
        say("FAIL", "%s holds a list of notices the job does not write" % name)
        return 1
    notices = []
    for n in listed:
        key, tags = str(n.get("key", "")), str(n.get("tags", ""))
        priority = n.get("priority")
        if not re.fullmatch(r"[a-z]+:[A-Za-z0-9-]{1,64}", key) or not re.fullmatch(r"[a-z0-9_]{1,40}(,[a-z0-9_]{1,40}){0,4}", tags) \
                or type(priority) is not int or not 1 <= priority <= 5:
            say("FAIL", "%s holds a notice this script does not send: the job and this script are from different commits" % name)
            return 1
        title, body = line(n.get("title", ""), 120), line(n.get("full" if full else "body", ""), 1000)
        if not re.fullmatch(r"[ -~]+", title) or not body:
            say("FAIL", "%s holds a notice with no title or body to send: the job and this script are from different commits" % name)
            return 1
        notices.append((key, title, body, priority, tags))

    os.makedirs(state, mode=0o700, exist_ok=True)
    path = os.path.join(state, "sent.json")
    try:
        with open(path, encoding="utf-8") as fh:
            sent = {k: v for k, v in json.load(fh).items() if isinstance(v, (int, float))}
    except (OSError, ValueError, AttributeError):
        sent = {}
    now = time.time()
    sent = {k: v for k, v in sent.items() if now - v < KEEP}

    new = [x for x in notices if x[0] not in sent]
    failed = 0
    for key, title, body, priority, tags in new:
        config = "".join("%s = %s\n" % pair for pair in (
            ("url", quoted(url)),
            ("header", quoted("Title: " + title)),
            ("header", quoted("Priority: %d" % priority)),
            ("header", quoted("Tags: " + tags)),
            ("data-raw", quoted(body)),
        ))
        r = subprocess.run(["curl", "-K", "-", "-fsS", "-m", "20", "-o", "/dev/null", "-w", "%{http_code}"],
                           input=config, capture_output=True, text=True)
        # -f fails only 400 and above. A redirect, which curl does not follow
        # here, delivered nothing.
        if r.returncode == 0 and re.fullmatch(r"2\d\d", r.stdout.strip()):
            sent[key] = now
        else:
            failed += 1
            say("FAIL", "the URL did not take a %s: curl ended %d, with the answer %s" % (noun, r.returncode, r.stdout.strip() or "none"))

    # Whole, then renamed into place, so a run cut short leaves the last list.
    part = "%s.%d.tmp" % (path, os.getpid())
    with open(os.open(part, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as fh:
        json.dump(sent, fh, sort_keys=True)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(part, path)

    done = len(new) - failed
    if not notices:
        say("OK", "no %s today" % noun)
    elif not new:
        say("OK", "today's %d %ss were all sent before" % (len(notices), noun) if len(notices) > 1 else "today's %s was sent before" % noun)
    elif not failed:
        say("OK", "sent %d of today's %d %ss, the rest before" % (done, len(notices), noun) if done < len(notices)
            else "sent today's %s" % noun if done == 1 else "sent today's %d %ss" % (done, noun))
    return 1 if failed else 0


if __name__ == "__main__":
    if len(sys.argv) != 5 or sys.argv[3] not in KINDS:
        print("usage: notices.py TOOLS CONFIG_ROOT rent|bills STATE", file=sys.stderr)
        sys.exit(2)
    sys.exit(main(*sys.argv[1:]))
