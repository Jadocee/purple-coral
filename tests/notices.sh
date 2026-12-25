#!/usr/bin/env bash
# personal/scripts/notices.py, which sends the household job's notices for
# scripts/rent.sh and scripts/bills.sh, against a stand-in for ntfy on a
# loopback port: each notice's title, priority and tags as ntfy's headers,
# each sent once, the bodies without amounts to another host's URL and with
# them to one under DOMAIN unless HOUSEHOLD_BILLS_ALERT_AMOUNTS says
# otherwise, and nothing recorded as sent that the URL did not take. Refused:
# a file from another day, a link in its place, a notice the job never
# writes and an answer of 403. Each case states what it expects, and the run
# exits 1 if any does not hold. Run it when notices.py, tools/nofollow.py or
# a notice the job writes changes (the estate's AGENTS.md, section 6).
#
#   tests/notices.sh         needs python3 and curl, and nothing else
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 -I - "${ROOT}" <<'PY'
import datetime
import http.server
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import threading

REPO = pathlib.Path(sys.argv[1])
SENDER = REPO / "personal/scripts/notices.py"
TOOLS = REPO / "tools"

received = []
answer = {"code": 200}


class Standin(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        size = int(self.headers.get("Content-Length") or 0)
        received.append({"path": self.path, "title": self.headers.get("Title"), "priority": self.headers.get("Priority"),
                         "tags": self.headers.get("Tags"), "body": self.rfile.read(size).decode()})
        self.send_response(answer["code"])
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Standin)
threading.Thread(target=server.serve_forever, daemon=True).start()
URL = "http://127.0.0.1:%d/household" % server.server_address[1]
today = datetime.date.today().isoformat()
failures = []


def check(what, ok):
    print(("ok    " if ok else "FAIL  ") + what)
    if not ok:
        failures.append(what)


def notice(key, title, body, full, priority=3, tags="date"):
    return {"key": key, "title": title, "body": body, "full": full, "priority": priority, "tags": tags}


BILLS = [notice("due:abc-20260312", "Power due tomorrow", "Power is due tomorrow, Thursday 12 March 2026.",
                "Power is due tomorrow, Thursday 12 March 2026. It is $80.00, from Everyday."),
         notice("short:acct1-20260312", "Funds low for Power",
                "The account Power is paid from may be short on Thursday 12 March 2026, counting what is due in and out of it by then.",
                "Everyday holds $20.00 and may be $60.00 short on Thursday 12 March 2026, when Power is due, counting what is due in and out of it by then.",
                4, "moneybag")]
RENT = [notice("due:rent-20260316", "Rent due Mon 16 Mar", "Rent is due on Monday 16 March 2026.",
               "Rent of $910.00 is due on Monday 16 March 2026.")]


def write(root, name, data, mode=0o600):
    folder = root / "household"
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / name
    if path.is_symlink() or path.exists():
        path.unlink()
    path.write_text(json.dumps(data))
    path.chmod(mode)


def run(root, kind, state, **env):
    full = dict(os.environ, NOTICE_URL=URL, DOMAIN="home.fixture.test",
                NO_PROXY="127.0.0.1," + os.environ.get("NO_PROXY", ""), no_proxy="127.0.0.1," + os.environ.get("no_proxy", ""))
    full.update(env)
    r = subprocess.run([sys.executable, "-I", "-B", str(SENDER), str(TOOLS), str(root), kind, str(state)],
                       env=full, capture_output=True, text=True, timeout=60)
    return r.returncode, r.stdout + r.stderr


with tempfile.TemporaryDirectory() as tmp:
    tmp = pathlib.Path(tmp)
    root, state = tmp / "config", tmp / "state"
    write(root, "bills.json", {"today": today, "notices": BILLS})
    write(root, "rent.json", {"today": today, "notices": RENT})

    rc, out = run(root, "bills", state)
    check("the bills' first run exits 0 and says it sent both: %r" % out.strip(), rc == 0 and "sent today's 2 bill notices" in out)
    check("the stand-in took 2 notices", len(received) == 2)
    check("to another host the bodies carry no amount", all("$" not in r["body"] for r in received))
    check("each title, priority and tag reached ntfy's headers",
          [(r["title"], r["priority"], r["tags"]) for r in received]
          == [("Power due tomorrow", "3", "date"), ("Funds low for Power", "4", "moneybag")])
    sent = json.loads((state / "sent.json").read_text())
    check("sent.json holds both keys, mode 0600", sorted(sent) == ["due:abc-20260312", "short:acct1-20260312"]
          and (state / "sent.json").stat().st_mode & 0o777 == 0o600)

    received.clear()
    rc, out = run(root, "bills", state)
    check("a second run sends nothing again: %r" % out.strip(), rc == 0 and not received and "were all sent before" in out)

    rc, out = run(root, "bills", tmp / "state-full", HOUSEHOLD_BILLS_ALERT_AMOUNTS="true")
    check("with HOUSEHOLD_BILLS_ALERT_AMOUNTS=true the bodies carry the amounts",
          rc == 0 and len(received) == 2 and all("$" in r["body"] for r in received))
    received.clear()
    rc, out = run(root, "bills", tmp / "state-inside", DOMAIN="127.0.0.1")
    check("to a URL under DOMAIN, the house's own ntfy, the full bodies are chosen by default",
          rc == 0 and len(received) == 2 and all("$" in r["body"] for r in received))
    received.clear()
    rc, out = run(root, "bills", tmp / "state-inside-false", DOMAIN="127.0.0.1", HOUSEHOLD_BILLS_ALERT_AMOUNTS="false")
    check("HOUSEHOLD_BILLS_ALERT_AMOUNTS=false keeps them out even there",
          rc == 0 and len(received) == 2 and all("$" not in r["body"] for r in received))
    received.clear()
    rc, out = run(root, "bills", tmp / "state-down", NOTICE_URL="http://127.0.0.1:1/household")
    check("an unreachable URL fails with exit 1: %r" % out.strip(), rc == 1 and "the URL did not take a bill notice" in out)
    check("a notice not taken is not recorded as sent", json.loads((tmp / "state-down" / "sent.json").read_text()) == {})

    rc, out = run(root, "bills", tmp / "state-rent-var", HOUSEHOLD_RENT_ALERT_AMOUNTS="true")
    check("HOUSEHOLD_RENT_ALERT_AMOUNTS chooses nothing for the bills",
          rc == 0 and len(received) == 2 and all("$" not in r["body"] for r in received))
    received.clear()

    rc, out = run(root, "rent", tmp / "state-rent")
    check("rent's run sends its own notice with its own noun: %r" % out.strip(),
          rc == 0 and "sent today's rent notice" in out and [r["title"] for r in received] == ["Rent due Mon 16 Mar"])
    received.clear()

    answer["code"] = 403
    rc, out = run(root, "bills", tmp / "state-403")
    check("a 403 from ntfy fails with exit 1 and names it: %r" % out.strip(), rc == 1 and "with the answer 403" in out)
    answer["code"] = 200
    received.clear()

    write(root, "bills.json", {"today": "2000-01-01", "notices": BILLS})
    rc, out = run(root, "bills", tmp / "state-old")
    check("a bills.json from another day sends nothing: %r" % out.strip(),
          rc == 0 and not received and "is not today's" in out and "personal-bills.service" in out)

    bad = [dict(BILLS[0], key="due:../../etc")]
    write(root, "bills.json", {"today": today, "notices": bad})
    rc, out = run(root, "bills", tmp / "state-bad")
    check("a notice with a key the job never writes is refused: %r" % out.strip(),
          rc == 1 and not received and "does not send" in out)

    write(root, "bills.json", {"today": today, "notices": [dict(BILLS[0], title="Électricité due tomorrow")]})
    rc, out = run(root, "bills", tmp / "state-title")
    check("a title that is not printable ASCII, which no header may carry, is refused: %r" % out.strip(),
          rc == 1 and not received and "no title or body" in out)

    write(root, "bills.json", {"today": today, "notices": [BILLS[0]] * 101})
    rc, out = run(root, "bills", tmp / "state-many")
    check("more than 100 notices are refused", rc == 1 and not received)

    target = tmp / "elsewhere.json"
    target.write_text(json.dumps({"today": today, "notices": BILLS}))
    (root / "household" / "bills.json").unlink()
    (root / "household" / "bills.json").symlink_to(target)
    rc, out = run(root, "bills", tmp / "state-link")
    check("a link in place of bills.json is not followed: %r" % out.strip(),
          rc == 1 and not received and "cannot be read" in out)

    (root / "household" / "bills.json").unlink()
    rc, out = run(root, "bills", tmp / "state-none")
    check("no bills.json yet is a note, exit 0: %r" % out.strip(), rc == 0 and "has written no bills.json" in out)

    r = subprocess.run([sys.executable, "-I", "-B", str(SENDER), str(TOOLS), str(root), "taxes", str(state)],
                       capture_output=True, text=True)
    check("an unknown kind is a usage error, exit 2", r.returncode == 2 and "usage" in r.stderr)

server.shutdown()
print("%d failed" % len(failures) if failures else "all passed")
sys.exit(1 if failures else 0)
PY
