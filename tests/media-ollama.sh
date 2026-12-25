#!/usr/bin/env bash
# The pull of media/scripts/ollama.sh, config/static/ollama/pull.sh, against a
# stand-in for Ollama's server that downloads as server/download.go does at
# v0.40.26: it drops what a part brought once that part stalls, keeps it when
# the request is closed, and cannot read a part file a kill cut short. A pull
# that ends, one that stalls and one that fails after some of the model came,
# each going on from there. Then a disk that fills, nothing coming, a refusal,
# no answer at all, the limit on the whole, a server that dies, a part file cut
# short, and Ctrl-C, a stop and a lost session, each ending it with what came
# kept. Each case states what it expects, and the run exits 1 if any does not
# hold. Run it when pull.sh, ollama.sh's pull or Ollama's pin changes (the
# estate's AGENTS.md, section 6).
#
# Podman is stood in for, and pull.sh's limits are cut to seconds. Each case
# has a port of its own at 127.0.0.72.
#
#   tests/media-ollama.sh    needs python3, and nothing else
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 -I - "${ROOT}" <<'PY'
import concurrent.futures
import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import tempfile
import time

MEDIA = pathlib.Path(sys.argv[1]) / "media"
HOST, MB, TOTAL = "127.0.0.72", 1000000, 52000000

# The server. A line of its plan is a request: "bring N" sends N bytes at once
# and then none, "rate N" N bytes a second, "error TEXT" fails, "bring N error
# TEXT" both, "die" ends the server and "hush" never answers. The last repeats.
OLLAMA = r'''#!/usr/bin/env python3
import http.server, json, os, pathlib, select, socket, sys, time
case = pathlib.Path(os.environ["CASE"])
host, port = os.environ["OLLAMA_HOST"].split(":")
if sys.argv[1] == "list":
    with socket.create_connection((host, int(port)), 5):
        sys.exit(0)
part = case / "models/blobs/sha256-aaaa-partial-0"
TOTAL, DROPPED = 52000000, 8

def keep(done):
    with open(part, "w") as f:
        time.sleep(0.05)
        json.dump({"N": 0, "Offset": 0, "Size": TOTAL, "Completed": done}, f)

class Server(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def line(self, **fields):
        self.wfile.write(json.dumps(fields, separators=(",", ":")).encode() + b"\n")
        self.wfile.flush()
    def closed(self):
        ready, _, _ = select.select([self.connection], [], [], 0.06)
        return bool(ready) and not self.connection.recv(1, socket.MSG_PEEK)
    def do_POST(self):
        asked = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        plan = (case / "plan").read_text().splitlines()
        with open(case / "requests", "a+") as f:
            f.seek(0)
            step = plan[min(len(f.readlines()), len(plan) - 1)].split(" ", 3)
            held = part.read_text() if part.exists() else "{}"
            done = json.loads(held).get("Completed", 0) if held else None
            f.write("%s %s\n" % (asked["model"], done))
        self.send_response(200); self.end_headers()
        if done is None:
            return self.line(error="EOF")
        if step[0] == "die": os._exit(3)
        if step[0] == "hush":
            while not self.closed(): pass
            return
        self.line(status="pulling manifest")
        self.line(status="pulling bbbb", digest="sha256:bbbb", total=11000, completed=11000)
        if step[0] == "error": return self.line(error=" ".join(step[1:]))
        start = at = time.monotonic()
        first = done
        while done < TOTAL:
            fields = {"completed": done} if done else {}
            try:
                self.line(status="pulling aaaa", digest="sha256:aaaa", total=TOTAL, **fields)
            except OSError:
                return keep(done)
            if self.closed():
                return keep(done)
            now = time.monotonic()
            if step[0] == "bring" and done == first:
                done += int(step[1])
            elif step[0] == "rate":
                done = min(TOTAL, done + int(int(step[1]) * (now - at)))
            elif len(step) > 2 and now - start > 0.3:
                keep(done)
                return self.line(error=step[3])
            elif now - start > DROPPED:
                done, start = first, now
            at = now
        part.unlink(missing_ok=True)
        self.line(status="verifying sha256 digest"); self.line(status="success")

class Threads(http.server.ThreadingHTTPServer):
    daemon_threads = True
print('time=t level=WARN source=x.go:1 msg="the server started"', flush=True)
Threads((host, int(port)), Server).serve_forever()
'''

# Podman, as far as the pull asks it: the container's first process is pull.sh.
STEP = r'''set -euo pipefail
say() { printf '%-5s %s\n' "$1" "$2"; }
die() { say FAIL "$1" >&2; exit 1; }
pm() {
  [[ "$1" == run ]] || return 0
  local set=() script=""
  while (($#)); do
    case "$1" in
      -e) set+=("$2"); shift ;;
      -v) [[ "$2" != *:/pull.sh:ro ]] || script="${2%%:*}"; shift ;;
    esac
    shift
  done
  printf '%s\n' "${set[@]}" >"${CASE}/environment"
  env -i PATH="${CASE}/bin:${PATH}" TMPDIR="${CASE}" CASE="${CASE}" "${set[@]}" OLLAMA_HOST="${ADDRESS}" \
    OLLAMA_MODELS="${CASE}/models" bash -c 'echo $$ >"${CASE}/pid"; exec /bin/bash "$1"' - "${script}"
}
PUID=1000 PGID=1000 CONFIG_ROOT=/nowhere ROOT="${CASE}" OLLAMA_MODEL=qwen3:4b
'''


def swap(text, *pairs):
    for a, b in pairs:
        if a not in text:
            sys.exit("pull.sh no longer holds %r, a limit this test cuts to seconds" % a)
        text = text.replace(a, b)
    return text


SCRIPT = swap((MEDIA / "config/static/ollama/pull.sh").read_text(),
              ("-t 300 ", "-t 10 "), ("quiet=300", "quiet=10"), ("last < 300 ", "last < 10 "), ("quiet=20", "quiet=3"),
              ("SECONDS < 7200", "SECONDS < 25"), ("said >= 30 ", "said >= 1 "), ("do sleep 2;", "do sleep .2;"))
PULL = re.search(r"^pull\(\) \{\n.*?^\}\n", (MEDIA / "scripts/ollama.sh").read_text(), re.M | re.S).group(0)


class Case:
    def __init__(self, base, number, *plan):
        self.dir = base / str(number)
        self.address = "%s:%d" % (HOST, 11500 + number)
        for folder in ("bin", "models/blobs", "config/static/ollama"):
            (self.dir / folder).mkdir(parents=True)
        (self.dir / "bin/ollama").write_text(OLLAMA)
        (self.dir / "bin/ollama").chmod(0o755)
        (self.dir / "config/static/ollama/pull.sh").write_text(SCRIPT)
        (self.dir / "plan").write_text("\n".join(plan) + "\n")
        self.blobs = self.dir / "models/blobs"

    def run(self, number=None):
        """The pull, with a signal to its first process once some of the model
        came: its status, what it said and how long it took from the signal."""
        env = dict(os.environ, CASE=str(self.dir), ADDRESS=self.address)
        out = open(self.dir / "out", "w+b")
        pull = subprocess.Popen(["bash", "-c", STEP + PULL + "pull\n"], env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=out)
        at = time.monotonic()
        if number:
            while b" of 52 MB" not in (self.dir / "out").read_bytes() and time.monotonic() - at < 30:
                time.sleep(0.1)
            time.sleep(0.5)
            at = time.monotonic()
            os.kill(int((self.dir / "pid").read_text()), number)
        try:
            pull.wait(60)
        except subprocess.TimeoutExpired:
            os.kill(int((self.dir / "pid").read_text()), signal.SIGKILL)
            pull.wait()
        self.took = time.monotonic() - at
        # Its server goes with the container.
        for proc in pathlib.Path("/proc").glob("[0-9]*"):
            try:
                if b"CASE=%s\0" % str(self.dir).encode() in (proc / "environ").read_bytes():
                    os.kill(int(proc.name), signal.SIGKILL)
            except OSError:
                pass
        self.requests = (self.dir / "requests").read_text().splitlines() if (self.dir / "requests").exists() else []
        self.started = [r.split(" ")[1] for r in self.requests]
        return pull.returncode, (self.dir / "out").read_text()

    def kept(self):
        """What the part file says came, or None where Ollama could not read it."""
        try:
            return json.loads((self.blobs / "sha256-aaaa-partial-0").read_text())["Completed"]
        except (OSError, ValueError):
            return None


def whole(base):
    case = Case(base, 0, "rate %d" % (25 * MB))
    rc, out = case.run()
    lines = re.findall(r"^pull  (\d+) of 52 MB$", out, re.M)
    given = (case.dir / "environment").read_text().splitlines()
    return [("a pull that ends: 0, by one request for the model", rc == 0 and case.requests == ["qwen3:4b 0"]),
            ("... saying how much has come, each on a line of its own", len(lines) > 1 and lines == sorted(lines, key=int) and not re.search(r"[\r\x1b]", out)),
            ("... on a server of its own that keeps a part and has no cloud",
             {"OLLAMA_HOST=127.0.0.1:11434", "OLLAMA_NOPRUNE=1", "OLLAMA_NO_CLOUD=1"} <= set(given))]


def stalls(base):
    case = Case(base, 1, "bring %d" % (20 * MB), "bring %d" % (20 * MB), "rate %d" % (25 * MB))
    rc, out = case.run()
    return [("a registry that stalls: asked again, each time from what came", rc == 0 and case.started[:3] == ["0", "20000000", "40000000"])]


def fails_midway(base):
    case = Case(base, 2, "bring %d error lookup failed" % (20 * MB), "error lookup failed", "rate %d" % (25 * MB))
    rc, out = case.run()
    return [("a failure once some came: asked again, from what came", rc == 0 and case.started == ["0", "20000000", "20000000"])]


def fails_for_good(base):
    case = Case(base, 3, "bring %d error lookup failed" % (20 * MB), 'error Get "https://registry.test": EOF')
    rc, out = case.run()
    return [("... and for good: 1 with the last reason and what came",
             rc == 1 and len(case.requests) > 2 and '\nGet "https://registry.test": EOF' in out and "MB here\nFAIL  the pull of qwen3:4b failed" in out),
            ("... which stays for the next pull", case.kept() == 20 * MB and out.rstrip().endswith("make ollama tries again"))]


def disk_full(base):
    said = "write /ollama/models/blobs/sha256-aaaa-partial: no space left on device"
    case = Case(base, 10, "bring %d error %s" % (20 * MB, said))
    (case.blobs / "sha256-cccc-partial").write_text("x")
    rc, out = case.run()
    return [("a disk that fills: 1 at once with the reason, by one request",
             rc == 1 and len(case.requests) == 1 and "\n%s, so what came was removed again\n" % said in out),
            ("... and no part of a model left on it", not [p for p in case.blobs.iterdir() if "-partial" in p.name])]


def nothing(base):
    case = Case(base, 4, "bring 0")
    rc, out = case.run()
    return [("nothing coming: 1 with the reason, by one request",
             rc == 1 and len(case.requests) == 1 and "\nnothing more of it came for five minutes, with 0 of 52 MB here\n" in out)]


def refused(base):
    case = Case(base, 5, "error pull model manifest: file does not exist")
    rc, out = case.run()
    return [("a refusal: 1 at once with its reason", rc == 1 and len(case.requests) == 1 and "\npull model manifest: file does not exist\n" in out),
            ("... after the last warning of the server's log", '\ntime=t level=WARN source=x.go:1 msg="the server started"\n' in out)]


def hush(base):
    rc, out = Case(base, 6, "hush").run()
    return [("no answer at all: 1 with the reason", rc == 1 and "\nnothing more of it came for five minutes\n" in out)]


def too_long(base):
    rc, out = Case(base, 7, "rate %d" % (3 * MB // 2)).run()
    return [("a line too slow for the model: 1 at the limit on the whole", rc == 1 and "\nit was not done in two hours, with " in out)]


def dies(base):
    rc, out = Case(base, 8, "die").run()
    return [("a server that dies: 1, named", rc == 1 and "\nits server ended\n" in out)]


def cut_short(base):
    case = Case(base, 9, "rate %d" % (25 * MB))
    for name, text in (("aaaa-partial", "x"), ("aaaa-partial-0", ""), ("aaaa-partial-1", "{}"), ("cccc-partial", "x"), ("cccc-partial-0", '{"N":0}\n')):
        (case.blobs / ("sha256-" + name)).write_text(text)
    rc, out = case.run()
    return [("a part file cut short: cleared with the rest of its model, and pulled afresh", rc == 0 and case.started == ["0"]),
            ("... another model's parts left alone", sorted(p.name for p in case.blobs.iterdir()) == ["sha256-cccc-partial", "sha256-cccc-partial-0"])]


def signalled(number, name):
    def run(base):
        case = Case(base, 10 + number, "rate %d" % (3 * MB // 2))
        rc, out = case.run(number)
        # Podman kills a container ten seconds after it asks it to stop.
        return [("%s: 130 within 10 s, with what came kept (%.1f s)" % (name, case.took),
                 rc == 130 and case.took < 10 and (case.kept() or 0) > 0 and "FAIL" not in out)]
    return run


cases = (whole, stalls, fails_midway, fails_for_good, disk_full, nothing, refused, hush, too_long, dies, cut_short,
         signalled(signal.SIGINT, "Ctrl-C"), signalled(signal.SIGTERM, "a stop"), signalled(signal.SIGHUP, "a lost session"))
failed = 0
with tempfile.TemporaryDirectory(prefix="media-ollama-") as tmp, concurrent.futures.ThreadPoolExecutor(len(cases)) as pool:
    for results in pool.map(lambda case: case(pathlib.Path(tmp)), cases):
        for what, ok in results:
            print(("ok    " if ok else "FAIL  ") + what)
            failed += not ok
print("%d failed" % failed if failed else "all passed")
sys.exit(1 if failed else 0)
PY
