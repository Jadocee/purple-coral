"""WG_HOST's A record DNS-only, as the gateway's one public record must be
(docs/decisions.md, The one public record, ${WG_HOST}, is never proxied). The
DDNS updater keeps the record's address but leaves its proxy status as it
finds it, so a record proxied by hand stays proxied until this puts it back.
setup's vpn step runs it, so make reload does too:

  wg-record.py ENV    each A record named WG_HOST in its zone set DNS-only,
                      with the updater's own token, CF_DDNS_API_TOKEN

Exits 0 when every such record is DNS-only or there is none yet, which the
updater makes DNS-only. Exits 0 too when CF_DDNS_API_TOKEN is empty, which
leaves the record to the operator. Exits 1 when .env, the token or Cloudflare's
answer will not do, or a CNAME holds the name, beside which no A record can be
made, and 2 when Cloudflare could not be reached or could not answer.
The token travels in a header alone, never in an argument or the output, and
no redirect is followed. Standard library only.
"""
import http.client
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "..", "tools"))
from envfile import load

API = "https://api.cloudflare.com/client/v4"
LOOPBACK = ("127.0.0.1", "localhost", "::1")
PAGE = 100
NEEDS = "Zone:DNS:Edit and Zone:Zone:Read on WG_HOST's zone (docs/secrets.md)"


class Unfollowed(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


OPENER = urllib.request.build_opener(Unfollowed)


def say(text):
    print("    " + text)


def stop(code, text):
    print("    " + text, file=sys.stderr)
    sys.exit(code)


def api_base():
    base = os.environ.get("CLOUDFLARE_API", API).rstrip("/")
    parts = urllib.parse.urlsplit(base)
    if parts.scheme == "https" or (parts.scheme == "http" and parts.hostname in LOOPBACK):
        return base
    stop(1, "CLOUDFLARE_API is %s, which is neither https nor this host, and the token would cross the "
            "network in clear. Nothing was sent." % base)


def ask(base, token, method, path, what, body=None, query=None):
    """Cloudflare's result for one call, or a stop that says why there is none."""
    url = base + path + ("?" + urllib.parse.urlencode(query) if query else "")
    head = {"Authorization": "Bearer " + token, "Accept": "application/json"}
    data = None
    if body is not None:
        head["Content-Type"] = "application/json"
        data = json.dumps(body).encode()
    request = urllib.request.Request(url, data=data, headers=head, method=method)
    try:
        with OPENER.open(request, timeout=20) as reply:
            code, raw = reply.status, reply.read()
    except urllib.error.HTTPError as err:
        code = err.code
        try:
            raw = err.read()
        except (OSError, http.client.HTTPException):
            raw = b""
    except (OSError, ValueError, http.client.HTTPException) as err:
        stop(2, "Cloudflare did not answer at %s: %s. Nothing more was changed."
             % (base, getattr(err, "reason", None) or err))
    try:
        reply = json.loads(raw)
    except ValueError:
        reply = None
    if not isinstance(reply, dict):
        reply = {}
    said = ", ".join("%s (%s)" % (str(e.get("message") or "no reason").strip(), e.get("code"))
                     for e in reply.get("errors") or [] if isinstance(e, dict)) or "no reason given"
    if code in (401, 403):
        stop(1, "Cloudflare refused CF_DDNS_API_TOKEN for %s, %d: %s. The token needs %s." % (what, code, said, NEEDS))
    if code == 429 or code >= 500:
        stop(2, "Cloudflare answered %d for %s, so nothing more was changed." % (code, what))
    if code != 200 or reply.get("success") is not True:
        stop(1, "Cloudflare refused %s, %d: %s." % (what, code, said))
    return reply.get("result"), reply.get("result_info") if isinstance(reply.get("result_info"), dict) else {}


def every(base, token, path, what):
    found, page = [], 1
    while True:
        result, info = ask(base, token, "GET", path, what, query={"page": page, "per_page": PAGE})
        if not isinstance(result, list):
            stop(1, "Cloudflare answered %s with no list, so nothing was changed." % what)
        found.extend(r for r in result if isinstance(r, dict))
        total = info.get("total_pages")
        if len(result) < PAGE or (isinstance(total, int) and page >= total) or page >= 40:
            return found
        page += 1


def main(argv):
    if len(argv) != 2:
        stop(1, "usage: wg-record.py ENV")
    try:
        _, env = load(argv[1])
    except OSError as err:
        stop(1, "%s could not be read: %s." % (argv[1], err.strerror or err))
    token = env.get("CF_DDNS_API_TOKEN", "").strip()
    host = env.get("WG_HOST", "").strip().rstrip(".").lower()
    if not token:
        say("CF_DDNS_API_TOKEN is empty, so WG_HOST's record is the operator's to keep: DNS only, the grey cloud "
            "(docs/01-install.md, Post-install).")
        return 0
    if not host:
        stop(1, "WG_HOST is empty in .env, so there is no record to keep DNS-only.")
    base = api_base()
    zones = [z for z in every(base, token, "/zones", "the zones the token reads")
             if isinstance(z.get("id"), str) and isinstance(z.get("name"), str)]
    held = [z for z in zones if host == z["name"].lower().rstrip(".") or host.endswith("." + z["name"].lower().rstrip("."))]
    if not held:
        stop(1, "CF_DDNS_API_TOKEN reads no zone that holds %s. The token needs %s." % (host, NEEDS))
    zone = max(held, key=lambda z: len(z["name"]))
    path = "/zones/%s/dns_records" % urllib.parse.quote(zone["id"], safe="")
    named = [r for r in every(base, token, path, "%s's records" % zone["name"])
             if str(r.get("name") or "").lower().rstrip(".") == host and isinstance(r.get("id"), str)]
    alias = next((r for r in named if r.get("type") == "CNAME"), None)
    if alias:
        stop(1, "%s is a CNAME to %s in Cloudflare, which makes no A record beside one, so the DDNS updater "
                "fails at every cycle. Delete the CNAME there, and the updater makes the A record, DNS-only, at "
                "its next cycle." % (host, alias.get("content")))
    records = [r for r in named if r.get("type") == "A"]
    if not records:
        say("%s has no A record yet. The DDNS updater makes it, DNS-only, at its next cycle." % host)
        return 0
    proxied = [r for r in records if r.get("proxied") is True]
    for record in proxied:
        ask(base, token, "PATCH", "%s/%s" % (path, urllib.parse.quote(record["id"], safe="")),
            "setting %s's A record DNS-only" % host, body={"proxied": False})
    if proxied:
        say("%s's A record was proxied, which WireGuard cannot pass, so no peer away from home could reach the "
            "Pi. It is DNS-only now." % host)
    elif len(records) == 1:
        say("%s's A record is DNS-only." % host)
    else:
        say("%s's %d A records are DNS-only." % (host, len(records)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
