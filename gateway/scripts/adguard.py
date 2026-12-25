"""AdGuard Home's API for this directory's scripts: signed in to once, asked
over one connection and signed out of. A request that carries the password
instead costs AdGuard a bcrypt check, some 66 ms of a desktop's processor, and
a session left open is good for 30 days. Standard library only.
"""
import http.client
import json
import ssl
import time
import urllib.parse

# AdGuard closes a connection that has been idle for a minute.
IDLE = 30


class Unread(Exception):
    """Why an answer that was to be read cannot be."""


class AdGuard:
    def __init__(self, url, cafile=None):
        """AdGuard at URL. With CAFILE its certificate must verify against that
        file and nothing else, and URL must be https."""
        at = urllib.parse.urlsplit(url)
        if cafile and at.scheme != "https":
            raise Unread("%s is not https. Its password never travels in plain HTTP" % url)
        self.base = at.path.rstrip("/") + "/control"
        if at.scheme == "https":
            self.line = http.client.HTTPSConnection(at.hostname, at.port,
                                                    context=ssl.create_default_context(cafile=cafile))
        else:
            self.line = http.client.HTTPConnection(at.hostname, at.port)
        self.cookie = None
        self.used = 0.0

    def ask(self, method, path, body=None, seconds=30):
        """One request's status and body, or 0 and the reason with no answer."""
        head, data = {}, None
        if body is not None:
            head["Content-Type"], data = "application/json", json.dumps(body).encode()
        if self.cookie:
            head["Cookie"] = self.cookie
        if time.monotonic() - self.used > IDLE:
            self.line.close()
        self.line.timeout = seconds
        if self.line.sock:
            self.line.sock.settimeout(seconds)
        try:
            self.line.request(method, self.base + path, data, head)
            answer = self.line.getresponse()
            raw = answer.read()
        except (OSError, http.client.HTTPException) as why:
            self.line.close()
            return 0, (str(why) or type(why).__name__).encode()
        self.used = time.monotonic()
        if path == "/login" and answer.status == 200:
            self.cookie = (answer.getheader("Set-Cookie") or "").split(";")[0]
        return answer.status, raw

    def read(self, path, seconds=30):
        """The JSON a GET answers, or Unread."""
        code, raw = self.ask("GET", path, seconds=seconds)
        if code != 200:
            raise Unread("HTTP %03d %s" % (code, raw[:200].decode(errors="replace").strip()))
        try:
            return json.loads(raw)
        except ValueError:
            raise Unread("an answer that is not JSON") from None

    def sign_in(self, user, password):
        """The login's answer, its status 200 once the session is open."""
        return self.ask("POST", "/login", {"name": user, "password": password})

    def sign_out(self):
        if self.cookie:
            self.ask("GET", "/logout")
        self.line.close()
