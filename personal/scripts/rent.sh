#!/usr/bin/env bash
# The rent book's daily run (docs/06-household.md, section 13), which
# personal-rent.timer starts each morning while HOUSEHOLD_RENT is true
# (scripts/schedule.sh). Root:
#
#   ./scripts/rent.sh    the job's rent command, through household.sh, then
#                        each of today's notices sent once, to
#                        HOUSEHOLD_ALERT_URL, or ALERT_URL while it is empty
#
# The job keeps the schedule Rent due and the dashboard page Rent in the
# budget rent is paid from, and leaves today's notices in
# CONFIG_ROOT/household/rent.json. A notice is sent from a file the job wrote
# today alone, and once: its key goes into /var/lib/personal-rent/sent.json
# once the URL has taken it, and a key is dropped after 400 days.
#
# The job writes each notice's body twice, without amounts and with them, and
# this chooses by HOUSEHOLD_RENT_ALERT_AMOUNTS: true sends amounts and an
# account's name, false never does, and empty, the default, sends them only
# to a URL under DOMAIN, the Pi's own ntfy, inside the house. A third party's
# service is never told them unless the operator says so. What this prints is
# counts alone, as the timer's journal keeps every line. The exit status is
# the job's, or 1 when a notice was not delivered.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"

(( $# == 0 )) || { echo "usage: $0" >&2; exit 2; }
require_root
load_env "${ROOT}/.env"

ran=0
"${ROOT}/scripts/household.sh" rent || ran=$?

NOTICE_URL="${HOUSEHOLD_ALERT_URL:-${ALERT_URL:-}}"
if [[ -z "${NOTICE_URL}" ]]; then
  printf '%-5s %s\n' note "HOUSEHOLD_ALERT_URL and ALERT_URL are empty, so no rent notice is sent: the schedule and the page in Actual say where rent stands"
  exit "${ran}"
fi
export NOTICE_URL

# rent.json is the stack's account's, which could put a link or a FIFO where
# root reads, so it is read as ../tools/nofollow.py reads a container's file.
# Each notice and the URL reach curl on its standard input, never as an
# argument, which every local account could read while curl ran: an ntfy
# topic is the credential, as alert.sh says.
sent=0
python3 -I -B - "${ROOT}/../tools" "${CONFIG_ROOT}" /var/lib/personal-rent <<'PY' || sent=$?
import datetime, json, os, re, subprocess, sys, time, urllib.parse
sys.path.insert(0, sys.argv[1])
import nofollow

config_root, state = sys.argv[2:4]
KEEP = 400 * 86400


def say(level, msg):
    print("%-5s %s" % (level, msg), flush=True)


try:
    book = json.loads(nofollow.read(config_root, "household", "rent.json", limit=1 << 20))
except FileNotFoundError:
    say("note", "the job has written no rent.json yet, so there is no rent notice to send")
    sys.exit(0)
except (OSError, ValueError) as exc:
    say("FAIL", "rent.json cannot be read: %s" % (exc.strerror if isinstance(exc, OSError) else "it is not JSON"))
    sys.exit(1)

# TZ is .env's, as the job's, so both mean the same day.
today = datetime.date.today().isoformat()
if not isinstance(book, dict) or book.get("today") != today:
    say("note", "rent.json is not today's, so no rent notice is sent: journalctl -u personal-rent.service says why")
    sys.exit(0)


def line(text, limit):
    """Printable characters alone, so nothing breaks out of a header or the body."""
    return "".join(ch if ch.isprintable() else " " for ch in str(text))[:limit].strip()


url = os.environ["NOTICE_URL"]
choice = os.environ.get("HOUSEHOLD_RENT_ALERT_AMOUNTS", "")
host = (urllib.parse.urlsplit(url).hostname or "").lower()
domain = os.environ.get("DOMAIN", "").lower()
inside = bool(domain) and (host == domain or host.endswith("." + domain))
full = choice == "true" or (choice == "" and inside)


listed = book.get("notices", [])
# The job writes a handful a day, so a longer list is not the job's.
if not isinstance(listed, list) or len(listed) > 20 or not all(isinstance(n, dict) for n in listed):
    say("FAIL", "rent.json holds a list of notices the job does not write")
    sys.exit(1)
notices = []
for n in listed:
    key, tags = str(n.get("key", "")), str(n.get("tags", ""))
    priority = n.get("priority")
    if not re.fullmatch(r"[a-z]+:[A-Za-z0-9-]{1,64}", key) or not re.fullmatch(r"[a-z0-9_]{1,40}(,[a-z0-9_]{1,40}){0,4}", tags) \
            or type(priority) is not int or not 1 <= priority <= 5:
        say("FAIL", "rent.json holds a notice this script does not send: the job and this script are from different commits")
        sys.exit(1)
    title, body = line(n.get("title", ""), 120), line(n.get("full" if full else "body", ""), 1000)
    if not re.fullmatch(r"[ -~]+", title) or not body:
        say("FAIL", "rent.json holds a notice with no title or body to send: the job and this script are from different commits")
        sys.exit(1)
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


def quoted(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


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
        say("FAIL", "the URL did not take a rent notice: curl ended %d, with the answer %s" % (r.returncode, r.stdout.strip() or "none"))

# Whole, then renamed into place, so a run cut short leaves the last list.
part = "%s.%d.tmp" % (path, os.getpid())
with open(os.open(part, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as fh:
    json.dump(sent, fh, sort_keys=True)
    fh.flush()
    os.fsync(fh.fileno())
os.replace(part, path)

done = len(new) - failed
if not notices:
    say("OK", "no rent notice today")
elif not new:
    say("OK", "today's %d rent notices were all sent before" % len(notices) if len(notices) > 1 else "today's rent notice was sent before")
elif not failed:
    say("OK", "sent %d of today's %d rent notices, the rest before" % (done, len(notices)) if done < len(notices)
        else "sent today's rent notice" if done == 1 else "sent today's %d rent notices" % done)
sys.exit(1 if failed else 0)
PY
(( ran )) && exit "${ran}"
exit "${sent}"
