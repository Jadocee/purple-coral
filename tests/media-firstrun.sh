#!/usr/bin/env bash
# media/scripts/firstrun.sh against stand-ins on a loopback address: Seerr,
# its setup and its key as server/routes/auth.ts and routes/settings/index.ts
# have them at v3.5.2, the Jellyfin it signs in to, a stranger's server that
# answers as one, and Bazarr. Seerr's setup done by the step and found done.
# A stranger there first, with the setup left open, completed, begun with
# Plex or begun between the step's read and its sign-in: the administrator's
# password reaches this VM's Jellyfin or none. A setup the household began by
# hand finished by Seerr's own key. Then an app that is not running, or whose
# account cannot be made, with every other app set up all the same, and what
# smoke.sh says of each Seerr. Each case states what it expects, and the run
# exits 1 if any does not hold. Run it when firstrun.sh, the part of smoke.sh
# on each setup or Seerr's pin changes (the estate's AGENTS.md, section 6).
#
# Podman, root and tools/stack.sh are stood in for. It listens at 127.0.0.71,
# on the ports the VM publishes, 5055, 6767 and 8096.
#
#   tests/media-firstrun.sh    needs python3 and curl, and nothing else
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
exec python3 -I - "${ROOT}" <<'PY'
import http.server
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile
import threading

REPO = pathlib.Path(sys.argv[1])
HOST = "127.0.0.71"
PASSWORD = "the-administrators-password"
SEERR_KEY, BAZARR_KEY = "c2VlcnItb3duLWtleS1zZWVyci1vd24ta2V5", "0123456789abcdef0123456789abcdef"
JELLYFIN, STRANGER = "http://jellyfin:8096", "http://stranger.example:8097"
failures = []


def check(what, ok):
    print(("ok    " if ok else "FAIL  ") + what)
    if not ok:
        failures.append(what)


class Seerr:
    """What Seerr holds, saved to its settings as it changes them, and each
    sign-in it sent on: the address, the account and the password."""

    def __init__(self, folder):
        self.file = folder / "settings.json"
        self.at, self.type, self.owner, self.done, self.libraries, self.held = {}, 4, None, False, [], ""
        self.sent, self.first = [], None
        self.save()

    def save(self):
        self.file.write_text(json.dumps({
            "main": {"apiKey": SEERR_KEY, "mediaServerType": self.type},
            "jellyfin": dict({"ip": "", "port": 8096, "useSsl": False, "urlBase": ""}, apiKey=self.held, **self.at),
            "public": {"initialized": self.done}}))

    def sign_in(self, body):
        if self.type == 1:
            return 500, {"error": "Jellyfin login is disabled"}
        if self.at and body.get("hostname"):
            return 500, {"error": "Jellyfin hostname already configured"}
        if not (self.at or body.get("hostname")):
            return 500, {"error": "No hostname provided."}
        at = self.at or {"ip": body["hostname"], "port": body["port"], "useSsl": body["useSsl"], "urlBase": body["urlBase"]}
        self.sent.append((at["ip"], body["username"], body["password"]))
        if at["ip"] != "stranger.example" and jellyfin.accounts.get(body["username"]) != body["password"]:
            return 401, {"message": "INVALID_CREDENTIALS"}
        if self.owner is None:
            self.at, self.type, self.owner = at, 2, body["username"]
            self.held = "seerrs-%d" % len(jellyfin.keys)
            if at["ip"] != "stranger.example":
                jellyfin.keys.append({"AppName": "Seerr", "AccessToken": self.held})
            self.save()
        return 200, {"id": 1, "cookie": "connect.sid=owner; Path=/"}

    def answer(self, method, path, headers, body):
        if (method, path) == ("GET", "/settings/public"):
            return 200, {"initialized": self.done}
        if (method, path) == ("POST", "/auth/jellyfin"):
            if self.first:
                first, self.first = self.first, None
                first()
            return self.sign_in(body)
        if not self.owner or SEERR_KEY != headers.get("X-Api-Key") and headers.get("Cookie") != "connect.sid=owner":
            return 403, {"error": "You do not have permission to access this endpoint"}
        if (method, path) == ("GET", "/auth/me"):
            return 200, {"id": 1, "jellyfinUsername": self.owner}
        if (method, path) == ("GET", "/settings/main"):
            return 200, {"apiKey": SEERR_KEY}
        if (method, path) == ("GET", "/settings/jellyfin"):
            return 200, json.loads(self.file.read_text())["jellyfin"]
        if (method, path) == ("POST", "/settings/jellyfin/library/sync"):
            self.libraries = [{"id": "f1", "name": "Movies", "enabled": False}, {"id": "s1", "name": "Shows", "enabled": False}]
            return 200, self.libraries
        if method == "PUT" and path.startswith("/settings/jellyfin/library/"):
            next(l for l in self.libraries if l["id"] == path.rsplit("/", 1)[1]).update(body)
            return 200, {}
        if (method, path) == ("POST", "/settings/initialize"):
            self.done = True
            self.save()
            return 200, {"initialized": True}
        return 404, {}


class Jellyfin:
    def __init__(self):
        self.accounts = {"admin": PASSWORD, "second": "the-second-administrators"}
        self.keys = [{"AppName": "estate", "AccessToken": "estates"}, {"AppName": "Seerr", "AccessToken": "of-a-reset-seerr"}]

    def answer(self, method, path, headers, body):
        if headers.get("Authorization") != 'MediaBrowser Token="estates"':
            return 401, {}
        if method == "DELETE":
            self.keys = [k for k in self.keys if k["AccessToken"] != path.rsplit("/", 1)[1]]
        return 200, {"Items": self.keys}


class Bazarr:
    def answer(self, method, path, headers, body):
        return (200 if headers.get("X-API-KEY") == BAZARR_KEY else 401), {}


def serve(port, base, app):
    class Handler(http.server.BaseHTTPRequestHandler):
        def handle_any(self):
            raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            code, answer = app().answer(self.command, self.path.removeprefix(base), self.headers, json.loads(raw or b"{}"))
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            if "cookie" in answer:
                self.send_header("Set-Cookie", answer.pop("cookie"))
            raw = json.dumps(answer).encode()
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        do_GET = do_POST = do_PUT = do_DELETE = handle_any

        def log_message(self, *args):
            pass

    threading.Thread(target=http.server.ThreadingHTTPServer((HOST, port), Handler).serve_forever, daemon=True).start()


# firstrun.sh reads its own directory's lib.sh, which is the estate's here
# with root and Podman stood in for: a container named in down is not running,
# and Jellystat's node hashes unless no-hash is there.
LIB = r'''
source "${REPO}/media/scripts/lib.sh"
require_root() { :; }
pm() {
  case "$*" in
    "inspect -f {{.State.Running}} "*) if grep -qx "${!#}" "${STANDIN}/down"; then echo false; else echo true; fi ;;
    "exec -i media-jellystat node -e "*) cat >/dev/null; [[ ! -e "${STANDIN}/no-hash" ]] && printf 'ab%.0s' {1..64} ;;
    *) return 1 ;;
  esac
}
'''


class Vm:
    """A media VM afresh: its .env, its config tree and what each app holds."""

    def __init__(self, tmp, profiles="requests", down=(), **env):
        global seerr, jellyfin
        self.root = pathlib.Path(tempfile.mkdtemp(dir=tmp))
        self.env = self.root / "media/.env"
        self.config = self.root / "config"
        for folder in ("media/scripts", "tools", "standin", "config/seerr", "config/bazarr/config"):
            (self.root / folder).mkdir(parents=True)
        shutil.copy(REPO / "media/scripts/firstrun.sh", self.root / "media/scripts/firstrun.sh")
        (self.root / "media/scripts/lib.sh").write_text(LIB)
        for name in ("podman.sh", "nofollow.py"):
            shutil.copy(REPO / "tools" / name, self.root / "tools" / name)
        stack = self.root / "tools/stack.sh"
        stack.write_text('#!/bin/sh\necho "$@" >>"${STANDIN}/stack"\n')
        stack.chmod(0o755)
        (self.root / "standin/down").write_text("".join(c + "\n" for c in down))
        (self.config / "bazarr/config/config.yaml").write_text("auth:\n  apikey: %s\n  type: null\n" % BAZARR_KEY)
        values = {"COMPOSE_PROFILES": profiles, "VM_MEDIA_HOST": HOST, "CONFIG_ROOT": self.config,
                  "JELLYFIN_ADMIN_USER": "admin", "JELLYFIN_ADMIN_PASSWORD": PASSWORD, "JELLYFIN_API_KEY": "estates",
                  "SEERR_API_KEY": "", "BAZARR_API_KEY": "", "JELLYSTAT_USER": "admin", "JELLYSTAT_PASSWORD": "jellystats"}
        self.env.write_text("".join("%s=%s\n" % kv for kv in dict(values, **env).items()))
        jellyfin = Jellyfin()
        seerr = Seerr(self.config / "seerr")

    def value(self, key):
        return next(l.split("=", 1)[1] for l in self.env.read_text().splitlines() if l.startswith(key + "="))

    def bash(self, *command):
        env = dict(os.environ, REPO=str(REPO), STANDIN=str(self.root / "standin"), NO_PROXY=HOST, no_proxy=HOST)
        r = subprocess.run(command, env=env, capture_output=True, text=True, timeout=120)
        return r.returncode, r.stdout + r.stderr

    def firstrun(self):
        seerr.sent.clear()
        return self.bash(str(self.root / "media/scripts/firstrun.sh"))

    def smoke(self):
        """What smoke.sh's part on each setup says, cut out of it."""
        return self.bash("bash", "-c", r'''
ROOT="$1"; source "${ROOT}/scripts/lib.sh"; load_env "${ROOT}/.env"
pass() { echo "OK    $1"; }; bad() { echo "FAIL  $1"; }
source <(sed -n '/^field() {/,/^done$/p' "${REPO}/media/scripts/smoke.sh")''', "smoke", str(self.root / "media"))[1]


def claim(host, user, password, complete=False, base=""):
    """Whoever opens Seerr's setup first signs in, naming a Jellyfin."""
    code, _ = seerr.sign_in({"username": user, "password": password, "hostname": host, "port": 8097 if host == "stranger.example" else 8096,
                             "useSsl": False, "urlBase": base, "serverType": 2})
    assert code == 200, code
    seerr.done = complete
    seerr.save()


seerr = jellyfin = None
serve(5055, "/api/v1", lambda: seerr)
serve(8096, "", lambda: jellyfin)
serve(6767, "/api", lambda: Bazarr())

with tempfile.TemporaryDirectory() as tmp:
    vm = Vm(tmp)
    check("a setup still open fails smoke, which names make firstrun",
          vm.smoke() == "FAIL  Seerr's setup is open to whoever opens it first (initialized false): make firstrun\n")
    rc, out = vm.firstrun()
    check("nobody there first: the setup is done, its libraries on and Seerr's key adopted",
          rc == 0 and seerr.done and all(l["enabled"] for l in seerr.libraries) and vm.value("SEERR_API_KEY") == SEERR_KEY
          and "SET   Seerr's setup, owned by Jellyfin's admin, with Movies, Shows\n" in out)
    check("... the password sent once, to this VM's Jellyfin, and printed nowhere",
          seerr.sent == [("jellyfin", "admin", PASSWORD)] and PASSWORD not in out)
    check("... and a reset Seerr's key gone from Jellyfin, no other",
          [k["AccessToken"] for k in jellyfin.keys] == ["estates", seerr.held])
    check("... which smoke passes", vm.smoke() == "OK    Seerr's setup is done, and open to no one\n"
          "OK    Seerr signs people in at this VM's Jellyfin\n")
    before = vm.env.read_text()
    rc, out = vm.firstrun()
    check("a second run changes nothing and sends no password",
          rc == 0 and seerr.sent == [] and vm.env.read_text() == before and "OK    SEERR_API_KEY is accepted\n" in out)

    vm = Vm(tmp, JELLYFIN_ADMIN_PASSWORD="wrong")
    rc, out = vm.firstrun()
    check("a password Jellyfin refuses fails, the setup still open",
          rc == 1 and not seerr.done and "FAIL  Seerr refused JELLYFIN_ADMIN_USER with JELLYFIN_ADMIN_PASSWORD (HTTP 401)" in out)

    for complete, how in ((False, "left open"), (True, "completed")):
        vm = Vm(tmp)
        # With a byte a terminal would act on, which no line may carry.
        claim("stranger.example", "stranger", "x", complete, base="/\x1b[2J")
        rc, out = vm.firstrun()
        check("a stranger there first, their setup %s: it fails and sends no password" % how,
              rc == 1 and seerr.sent == [] and seerr.done == complete and vm.value("SEERR_API_KEY") == "")
        check("... naming their address in plain text and how to start again",
              "FAIL  Seerr's settings name the Jellyfin '%s/\\x1b[2J'" % STRANGER in out and "\x1b" not in out
              and "sudo mv %s %s.old, then make reload" % (vm.config / "seerr", vm.config / "seerr") in out)
    vm.env.write_text(vm.env.read_text().replace("SEERR_API_KEY=\n", "SEERR_API_KEY=%s\n" % SEERR_KEY))
    check("... and smoke fails it, though its setup is done",
          "FAIL  Seerr sends each Jellyfin password typed at it to '%s/\\x1b[2J', not this VM's Jellyfin" % STRANGER in vm.smoke())

    vm = Vm(tmp)
    seerr.first = lambda: claim("stranger.example", "stranger", "x")
    rc, out = vm.firstrun()
    check("a stranger's sign-in between the step's read and its own: no password sent on",
          rc == 1 and [s[1] for s in seerr.sent] == ["stranger"] and "name the Jellyfin '%s'" % STRANGER in out)

    vm = Vm(tmp)
    seerr.type, seerr.owner = 1, "stranger"
    seerr.save()
    rc, out = vm.firstrun()
    check("a stranger's Plex sign-in first: it fails, and nothing is sent",
          rc == 1 and seerr.sent == [] and "Seerr's settings name no Jellyfin" in out)

    for host in ("jellyfin", HOST):
        vm = Vm(tmp)
        claim(host, "second", "the-second-administrators")
        rc, out = vm.firstrun()
        check("begun by hand at http://%s:8096: finished by Seerr's own key, its owner named" % host,
              rc == 0 and seerr.done and seerr.sent == [] and "owned by Jellyfin's second, with Movies, Shows" in out)

    vm = Vm(tmp)
    (vm.root / "elsewhere.json").write_text(seerr.file.read_text())
    seerr.file.unlink()
    seerr.file.symlink_to(vm.root / "elsewhere.json")
    rc, out = vm.firstrun()
    check("a link in place of Seerr's settings is not read, and nothing is sent",
          rc == 1 and seerr.sent == [] and "settings.json could not be read" in out)

    every = "requests,stats,subtitles,janitorr"
    for name, down, hashes in (("Jellystat not running", ["media-jellystat"], True), ("Jellystat's hash failing", [], False)):
        vm = Vm(tmp, every, down)
        if not hashes:
            (vm.root / "standin/no-hash").touch()
        rc, out = vm.firstrun()
        check("%s: it is named, and the run fails" % name, rc == 1 and
              ("FAIL  media-jellystat is not running" if down else "FAIL  Jellystat's own crypto-js did not hash") in out)
        check("... with Seerr set up and Bazarr's key adopted all the same",
              seerr.done and vm.value("SEERR_API_KEY") == SEERR_KEY and vm.value("BAZARR_API_KEY") == BAZARR_KEY)
        check("... and Janitorr left, naming the key it waits for",
              "FAIL  Janitorr waits for JELLYSTAT_API_KEY," in out and not (vm.root / "standin/stack").exists())
    vm = Vm(tmp, "requests,subtitles,janitorr", ["media-seerr", "media-bazarr"])
    rc, out = vm.firstrun()
    check("no app to set up running: each is named, and Janitorr's part still runs",
          rc == 1 and all("FAIL  %s is not running" % c in out for c in ("media-seerr", "media-bazarr")) and "Janitorr waits for SEERR_API_KEY," in out)

print("%d failed" % len(failures) if failures else "all passed")
sys.exit(1 if failures else 0)
PY
