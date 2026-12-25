"""A browser that signs in to the personal VM's apps through the stand-in of
the gateway, each by the app's own way in, as its first visitor would:

  sign-in.py DOMAIN PI VM PERSON APP...

Run where the Pi is, whose address alone the VM's firewall admits. A page of an
app's is asked of the port the gateway's route names, with the headers Traefik
sends, and one of auth. of the stand-in over TLS. Prints OK or FAIL with a line for each app, and fails with any.
Standard library only.
"""
import html
import http.client
import json
import re
import ssl
import sys
from urllib.parse import unquote, urlencode, urljoin, urlsplit

DOMAIN, PI, VM, PERSON, APPS = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:]
PORTS = {"budget": 5006, "wealth": 3333, "subs": 8282, "links": 9090, "gym": 8383, "inbox": 8484, "circle": 8585, "nutrition": 8686, "places": 8888}


def at(url, name):
    return urlsplit(url).hostname == "%s.%s" % (name, DOMAIN)


class Browser:
    def __init__(self):
        self.jar = {"auth." + DOMAIN: {"person": PERSON}}
        self.trail = []

    def ask(self, method, url, body=None, headers=None):
        at = urlsplit(url)
        page = (at.path or "/") + ("?" + at.query if at.query else "")
        send = {"Host": at.hostname, "User-Agent": "rehearsal", "Accept": "text/html,application/json,*/*", **(headers or {})}
        kept = self.jar.setdefault(at.hostname, {})
        if kept:
            send["Cookie"] = "; ".join("%s=%s" % pair for pair in kept.items())
        if at.hostname == "auth." + DOMAIN:
            link = http.client.HTTPSConnection(at.hostname, 443, timeout=60, context=ssl.create_default_context())
        else:
            link = http.client.HTTPConnection(VM, PORTS[at.hostname.split(".")[0]], timeout=60, source_address=(PI, 0))
            send.update({"X-Forwarded-Proto": "https", "X-Forwarded-Host": at.hostname, "X-Forwarded-Port": "443", "X-Forwarded-For": "192.0.2.10", "X-Real-Ip": "192.0.2.10"})
        link.request(method, page, body=body, headers=send)
        answer = link.getresponse()
        text = answer.read().decode(errors="replace")
        for cookie in answer.msg.get_all("Set-Cookie") or []:
            name, _, value = cookie.split(";", 1)[0].partition("=")
            if value and "max-age=0" not in cookie.lower():
                kept[name.strip()] = value
            else:
                kept.pop(name.strip(), None)
        self.trail.append("%s https://%s%s %d" % (method, at.hostname, at.path, answer.status))
        return answer.status, answer.headers.get("Location"), text

    def follow(self, url, until=None):
        """From url to the page that sends the browser no further."""
        for _ in range(12):
            status, onward, text = self.ask("GET", url)
            if status not in (301, 302, 303, 307, 308) or not onward:
                return status, url, text
            url = urljoin(url, onward)
            if until and until(url):
                return status, url, text
        return status, url, text


def actual(b):
    status, _, text = b.ask("POST", "https://budget.%s/account/login" % DOMAIN,
                            json.dumps({"loginMethod": "openid", "returnUrl": "https://budget.%s" % DOMAIN}), {"Content-Type": "application/json"})
    way = (json.loads(text).get("data") or {}).get("returnUrl") if status == 200 else None
    if not way:
        return False, "its /account/login answered %d %s" % (status, text[:200])
    _, url, _ = b.follow(way, lambda u: "token=" in u)
    token = re.search(r"token=([\w-]+)", url)
    if not token:
        return False, "it ended at %s" % url.split("?")[0]
    _, _, text = b.ask("GET", "https://budget.%s/account/validate" % DOMAIN, headers={"X-ACTUAL-TOKEN": token[1]})
    said = json.loads(text).get("data") or {}
    return said.get("validated") is True, "%s is %s there" % (said.get("userName"), said.get("permission"))


def ghostfolio(b):
    _, url, _ = b.follow("https://wealth.%s/api/auth/oidc" % DOMAIN, lambda u: at(u, "wealth") and "/api/" not in u)
    token = re.search(r"[\w-]+\.[\w-]+\.[\w-]+$", unquote(url))
    if not token:
        return False, "it ended at %s" % re.sub(r"[\w-]{20,}", "...", url)
    # The page trades that code for a session (AuthController at 3.108.0).
    status, _, text = b.ask("POST", "https://wealth.%s/api/v1/auth/oauth/exchange-code" % DOMAIN, body=json.dumps({"code": token[0]}), headers={"Content-Type": "application/json"})
    session = json.loads(text).get("authToken", "") if status in (200, 201) else ""
    status, _, text = b.ask("GET", "https://wealth.%s/api/v1/user" % DOMAIN, headers={"Authorization": "Bearer " + session})
    said = json.loads(text) if status == 200 else {}
    return status == 200, "a session, %s" % ("an administrator's" if "accessAdminControl" in (said.get("permissions") or []) else "an ordinary user's")


def wallos(b):
    _, _, page = b.follow("https://subs.%s/login.php" % DOMAIN)
    way = re.search(r"https://auth\.[^\"' ]+/application/o/authorize/[^\"' ]+", page)
    if not way:
        return False, "its sign-in page holds no way to Authentik"
    status, url, page = b.follow(way[0].replace("&amp;", "&"))
    return status == 200 and "login" not in urlsplit(url).path and "logout" in page, "it ended at %s" % url.split("?")[0]


def linkding(b):
    status, url, page = b.follow("https://links.%s/oidc/authenticate/" % DOMAIN)
    return status == 200 and "/bookmarks" in url and "logout" in page, "it ended at %s" % url.split("?")[0]


def opengym(b):
    status, url, page = b.follow("https://gym.%s/api/oidc/start" % DOMAIN, lambda u: at(u, "gym") and "/api/" not in u)
    code, _, said = b.ask("GET", "https://gym.%s/api/me" % DOMAIN)
    return code == 200, "it ended at %s, and /api/me answers %d" % (url.split("?")[0], code)


def nametag(b):
    base = "https://circle.%s" % DOMAIN
    _, _, text = b.ask("GET", base + "/api/auth/csrf")
    body = urlencode({"csrfToken": json.loads(text)["csrfToken"], "callbackUrl": base + "/dashboard"})
    status, onward, text = b.ask("POST", base + "/api/auth/signin/oidc", body, {"Content-Type": "application/x-www-form-urlencoded", "Origin": base})
    if not onward:
        return False, "its sign-in answered %d %s" % (status, text[:200])
    _, url, _ = b.follow(urljoin(base, onward), lambda u: at(u, "circle") and "/api/auth/" not in u)
    _, _, text = b.ask("GET", base + "/api/auth/session")
    said = json.loads(text) if text.strip().startswith("{") else {}
    return bool((said or {}).get("user")), "it ended at %s" % url.split("?")[0]


def dawarich(b):
    base = "https://places.%s" % DOMAIN
    _, _, page = b.ask("GET", base + "/users/sign_in")
    token = re.search(r'name="csrf-token" content="([^"]+)"', page)
    if not token:
        return False, "its sign-in page holds no token"
    body = urlencode({"authenticity_token": html.unescape(token[1])})
    status, onward, _ = b.ask("POST", base + "/users/auth/openid_connect", body, {"Content-Type": "application/x-www-form-urlencoded", "Origin": base})
    if not onward:
        return False, "its sign-in answered %d" % status
    status, url, _ = b.follow(urljoin(base, onward))
    return status == 200 and at(url, "places") and "/map" in url, "it ended at %s" % url.split("?")[0]


failed = 0
for app in APPS:
    browser = Browser()
    try:
        ok, why = {"actual": actual, "ghostfolio": ghostfolio, "wallos": wallos, "linkding": linkding, "opengym": opengym, "nametag": nametag, "dawarich": dawarich}[app](browser)
    except (OSError, ValueError, KeyError, http.client.HTTPException) as exc:
        ok, why = False, "%s: %s" % (type(exc).__name__, exc)
    print("%-5s %s signed in to %s: %s" % ("OK" if ok else "FAIL", PERSON, app, why), flush=True)
    if not ok:
        failed = 1
        print("      " + "\n      ".join(browser.trail))
sys.exit(failed)
