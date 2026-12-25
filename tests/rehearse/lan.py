"""The rest of the world, to a box with no network: run in the box's own
namespace lan, the far end of its one cable (tests/sandbox/boot.sh). Every
address there but a neighbour's is answered here:

  53   any name's address, over UDP and TCP: the domain's and its subdomains'
       the Pi's, .invalid and .test no name at all, and every other name one of
       the documentation's addresses (RFC 5737), always the same one
  443  TLS joined to the host its first message names, through the relay's
       socket and with nothing opened on the way. A name of the domain's, and
       a connection naming none, is answered here instead, with a certificate
       of the rehearsal's own authority: the gateway's stand-in, below, or
       Cloudflare's trace for 1.1.1.1
  80   plain HTTP carried on to the same host over TLS, for apt

The gateway's stand-in answers what a VM asks of the Pi while it installs:
418 for the recovery tools, and Authentik's discovery document, keys and
sign-in, as whoever the browser's cookie person names, for the clients in
clients.json beside CERT: each one's secret, and the addresses it may send a
browser back to, held as strictly as Authentik holds them. The file MODE says how much of it is there, read at each
connection: "up", "no-authentik", whose auth. answers 404 as Traefik does for
a router that is not there, or "absent", where lan.sh refuses the port.

  lan.py DOMAIN PI_ADDRESS SOCKET CERT KEY CA_BUNDLE MODE_FILE LOG

Standard library only.
"""
import asyncio
import base64
import hashlib
import ipaddress
import json
import os
import secrets
import ssl
import struct
import subprocess
import sys
import time
from urllib.parse import parse_qs, unquote, urlencode

DOMAIN, PI, SOCKET, CERT, KEY, CAS, MODE, LOG = sys.argv[1:9]
log = open(LOG, "a", buffering=1)
POOL = [str(a) for net in ("198.51.100.0/24", "203.0.113.0/24") for a in ipaddress.ip_network(net).hosts()]


def note(text):
    print("%s %s" % (time.strftime("%H:%M:%S"), text), file=log)


# --- names

def address(name):
    if name == DOMAIN or name.endswith("." + DOMAIN):
        return PI
    if name.split(".")[-1] in ("invalid", "test", "local", "internal", "lan", "home", "arpa", "localhost", "onion") or "." not in name:
        return None
    if name == "one.one.one.one":
        return "1.1.1.1"
    return POOL[int.from_bytes(hashlib.sha256(name.encode()).digest()[:4], "big") % len(POOL)]


def dns_answer(query):
    if len(query) < 17:
        return None
    ident, flags, qd = struct.unpack(">HHH", query[:6])
    labels, at = [], 12
    while query[at]:
        labels.append(query[at + 1:at + 1 + query[at]].decode("latin-1").lower())
        at += 1 + query[at]
    qtype, _ = struct.unpack(">HH", query[at + 1:at + 5])
    name, question = ".".join(labels), query[12:at + 5]
    found = address(name)
    rcode, answers = (0, b"") if found else (3, b"")
    if found and qtype in (1, 255):
        answers = b"\xc0\x0c" + struct.pack(">HHIH", 1, 1, 60, 4) + ipaddress.ip_address(found).packed
    note("dns %s type %d %s" % (name, qtype, found if answers else ("no such name" if rcode else "no such record")))
    return struct.pack(">HHHHHH", ident, 0x8180 | (flags & 0x0100) | rcode, 1, 1 if answers else 0, 0, 0) + question + answers


class Dns(asyncio.DatagramProtocol):
    def connection_made(self, transport):
        self.transport = transport

    def datagram_received(self, data, addr):
        try:
            answer = dns_answer(data)
        except (IndexError, struct.error):
            return
        if answer:
            self.transport.sendto(answer, addr)


async def dns_tcp(reader, writer):
    try:
        while True:
            size = struct.unpack(">H", await asyncio.wait_for(reader.readexactly(2), 30))[0]
            answer = dns_answer(await asyncio.wait_for(reader.readexactly(size), 30))
            if not answer:
                break
            writer.write(struct.pack(">H", len(answer)) + answer)
            await writer.drain()
    except (asyncio.IncompleteReadError, asyncio.TimeoutError, OSError, IndexError, struct.error):
        pass
    finally:
        writer.close()


# --- the way out

async def pipe(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except (OSError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.write_eof()
        except (OSError, RuntimeError, NotImplementedError):
            pass


async def way_out(host):
    reader, writer = await asyncio.open_unix_connection(SOCKET)
    writer.write(b"CONNECT %s:443\n" % host.encode())
    said = await reader.readline()
    if said != b"OK\n":
        writer.close()
        raise OSError("the relay said %r" % said.decode(errors="replace").strip())
    return reader, writer


def server_name(hello):
    """The name a TLS client asks for in its first message, or None."""
    try:
        at = 5 + 4 + 2 + 32
        at += 1 + hello[at]
        at += 2 + struct.unpack(">H", hello[at:at + 2])[0]
        at += 1 + hello[at]
        end = at + 2 + struct.unpack(">H", hello[at:at + 2])[0]
        at += 2
        while at + 4 <= end:
            kind, size = struct.unpack(">HH", hello[at:at + 4])
            if kind == 0:
                return hello[at + 9:at + 9 + struct.unpack(">H", hello[at + 7:at + 9])[0]].decode("ascii").lower().rstrip(".")
            at += 4 + size
    except (IndexError, struct.error, UnicodeDecodeError):
        pass
    return None


async def first_message(reader):
    data = await asyncio.wait_for(reader.readexactly(5), 30)
    if data[0] != 22:
        return data
    return data + await asyncio.wait_for(reader.readexactly(struct.unpack(">H", data[3:5])[0]), 30)


OWN = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
OWN.load_cert_chain(CERT, KEY)
OWN.set_alpn_protocols(["http/1.1"])


async def https(reader, writer):
    asked = writer.get_extra_info("sockname")[0]
    peer = writer.get_extra_info("peername")[0]
    try:
        hello = await first_message(reader)
    except (asyncio.IncompleteReadError, asyncio.TimeoutError, OSError):
        writer.close()
        return
    name = server_name(hello)
    if name is None or name.replace(".", "").isdigit() or name == DOMAIN or name.endswith("." + DOMAIN) or asked == PI:
        # Answered here: the handshake runs in a server of its own on the
        # loopback, which gets what was read already.
        try:
            r, w = await asyncio.open_connection("127.0.0.1", 8443)
            w.write(hello)
            await asyncio.gather(pipe(reader, w), pipe(r, writer))
        except OSError:
            pass
        writer.close()
        return
    note("443 %s from %s for %s" % (name, peer, asked))
    try:
        r, w = await way_out(name)
    except OSError as exc:
        note("443 %s %s" % (name, exc))
        writer.close()
        return
    w.write(hello)
    await asyncio.gather(pipe(reader, w), pipe(r, writer))
    w.close()
    writer.close()


# --- what is answered here

HERE = os.path.dirname(os.path.abspath(CERT))
SIGNER = os.path.join(HERE, "sign-in.key")
CODES, TOKENS = {}, {}


def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def jwks():
    said = subprocess.run(["openssl", "rsa", "-in", SIGNER, "-noout", "-modulus"], capture_output=True, text=True, check=True).stdout
    return {"keys": [{"kty": "RSA", "alg": "RS256", "use": "sig", "kid": "rehearsal", "e": "AQAB",
                      "n": b64(bytes.fromhex(said.strip().split("=")[1]))}]}


def signed(claims):
    text = "%s.%s" % tuple(b64(json.dumps(part).encode()) for part in ({"alg": "RS256", "typ": "JWT", "kid": "rehearsal"}, claims))
    mark = subprocess.run(["openssl", "dgst", "-sha256", "-sign", SIGNER], input=text.encode(), capture_output=True, check=True).stdout
    return "%s.%s" % (text, b64(mark))


def person(name):
    return {"sub": hashlib.sha256(name.encode()).hexdigest(), "preferred_username": name, "nickname": name, "name": name.capitalize(),
            "given_name": name.capitalize(), "email": "%s@%s" % (name, DOMAIN), "email_verified": True, "groups": ["personal"],
            "wallos_account": "household", "opengym_groups": ["personal"], "inbox_zero_email": "%s@%s" % (name, DOMAIN)}


def sign_in(method, path, fields, body):
    """Authentik's three endpoints of a sign-in: a status, its headers and what it says."""
    page, _, query = path.partition("?")
    asked = {k: v[0] for k, v in parse_qs(query if method == "GET" else body).items()}
    refused = lambda why: (400, {}, json.dumps({"error": why}))
    try:
        with open(os.path.join(HERE, "clients.json"), encoding="ascii") as f:
            clients = json.load(f)
    except OSError:
        return refused("no clients")
    if page.endswith("/authorize/"):
        client = clients.get(asked.get("client_id"))
        if not client:
            return refused("client_id")
        if asked.get("redirect_uri") not in client["redirects"]:
            return refused("redirect_uri %s" % asked.get("redirect_uri"))
        who = next((c.split("=", 1)[1] for c in fields.get("cookie", "").split("; ") if c.startswith("person=")), None)
        if not who:
            return 200, {}, "nobody is signed in"
        code = secrets.token_hex(16)
        CODES[code] = dict(asked, who=who)
        back = {"code": code, **({"state": asked["state"]} if "state" in asked else {})}
        return 302, {"Location": "%s%s%s" % (asked["redirect_uri"], "&" if "?" in asked["redirect_uri"] else "?", urlencode(back))}, ""
    if page.endswith("/token/"):
        if fields.get("authorization", "").startswith("Basic "):
            name, _, secret = base64.b64decode(fields["authorization"][6:]).decode().partition(":")
            asked.update(client_id=unquote(name), client_secret=unquote(secret))
        client, code = clients.get(asked.get("client_id")), CODES.pop(asked.get("code"), None)
        if not client or not secrets.compare_digest(client["secret"], asked.get("client_secret", "")):
            return refused("invalid_client")
        if not code or code["client_id"] != asked["client_id"] or code["redirect_uri"] != asked.get("redirect_uri"):
            return refused("invalid_grant")
        if "code_challenge" in code:
            proof = asked.get("code_verifier", "")
            if code.get("code_challenge_method") == "S256":
                proof = b64(hashlib.sha256(proof.encode()).digest())
            if proof != code["code_challenge"]:
                return refused("invalid_grant")
        now, token = int(time.time()), secrets.token_hex(24)
        claims = dict(person(code["who"]), iss="https://auth.%s/application/o/%s/" % (DOMAIN, client["slug"]), aud=asked["client_id"],
                      azp=asked["client_id"], iat=now, auth_time=now, exp=now + 600, acr="goauthentik.io/providers/oauth2/default")
        if "nonce" in code:
            claims["nonce"] = code["nonce"]
        TOKENS[token] = person(code["who"])
        return 200, {}, json.dumps({"access_token": token, "token_type": "Bearer", "scope": code.get("scope", "openid"), "expires_in": 600, "id_token": signed(claims)})
    claims = TOKENS.get(fields.get("authorization", "")[7:])
    return (200, {}, json.dumps(claims)) if claims else (401, {}, "")


def discovery(slug):
    base = "https://auth.%s/application/o" % DOMAIN
    return {
        "issuer": "%s/%s/" % (base, slug),
        "authorization_endpoint": "%s/authorize/" % base,
        "token_endpoint": "%s/token/" % base,
        "userinfo_endpoint": "%s/userinfo/" % base,
        "end_session_endpoint": "%s/%s/end-session/" % (base, slug),
        "introspection_endpoint": "%s/introspect/" % base,
        "revocation_endpoint": "%s/revoke/" % base,
        "device_authorization_endpoint": "%s/device/" % base,
        "response_types_supported": ["code"],
        "response_modes_supported": ["query", "fragment", "form_post"],
        "jwks_uri": "%s/%s/jwks/" % (base, slug),
        "grant_types_supported": ["authorization_code", "refresh_token"],
        "id_token_signing_alg_values_supported": ["RS256"],
        "subject_types_supported": ["public"],
        "token_endpoint_auth_methods_supported": ["client_secret_post", "client_secret_basic"],
        "scopes_supported": ["openid", "email", "profile", "offline_access"],
        "claims_supported": ["sub", "iss", "aud", "exp", "iat", "email", "email_verified", "name", "preferred_username", "groups"],
        "code_challenge_methods_supported": ["plain", "S256"],
    }


def respond(host, path, peer):
    mode = "up"
    try:
        with open(MODE, encoding="ascii") as f:
            mode = f.read().strip() or "up"
    except OSError:
        pass
    if path == "/cdn-cgi/trace":
        return 200, "text/plain", "fl=0\nh=%s\nip=203.0.113.9\nts=0\nvisit_scheme=https\n" % host
    sub = host.removesuffix("." + DOMAIN) if host.endswith("." + DOMAIN) else ""
    if sub in ("traefik", "dns", "vpn"):
        return 418, "text/plain", "I'm a teapot\n"
    if sub == "auth" and mode == "up":
        parts = path.strip("/").split("/")
        if len(parts) == 5 and parts[:2] == ["application", "o"] and parts[3:] == [".well-known", "openid-configuration"]:
            return 200, "application/json", json.dumps(discovery(parts[2]))
        if len(parts) == 4 and parts[:2] == ["application", "o"] and parts[3] == "jwks":
            return 200, "application/json", json.dumps(jwks())
        if path.startswith("/-/health/"):
            return 200, "text/plain", "ok"
    if sub == "ntfy":
        return 200, "application/json", json.dumps({"id": "rehearsal", "event": "message"})
    return 404, "text/plain", "404 page not found\n"


REASON = {200: "OK", 302: "Found", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 418: "I'm a teapot"}


def gateway_up():
    try:
        with open(MODE, encoding="ascii") as f:
            return (f.read().strip() or "up") == "up"
    except OSError:
        return True


async def here(reader, writer):
    try:
        while True:
            head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 60)
            lines = head.decode("latin-1").split("\r\n")
            method, path, _ = lines[0].split(" ", 2)
            fields = {k.strip().lower(): v.strip() for k, _, v in (h.partition(":") for h in lines[1:] if h)}
            size = int(fields.get("content-length") or 0)
            sent = (await reader.readexactly(min(size, 1 << 20))).decode(errors="replace") if size else ""
            host, page = fields.get("host", "").rsplit(":", 1)[0].lower(), path.split("?")[0]
            more = {}
            if host == "auth." + DOMAIN and page in ("/application/o/authorize/", "/application/o/token/", "/application/o/userinfo/") and gateway_up():
                code, more, body = await asyncio.get_running_loop().run_in_executor(None, sign_in, method, path, fields, sent)
                kind = "application/json"
                note("here %s https://%s%s %d %s" % (method, host, page, code, body if code == 400 else ""))
            else:
                code, kind, body = respond(host, page, "")
                note("here %s https://%s%s %d" % (method, host, path, code))
            data = body.encode()
            writer.write(("HTTP/1.1 %d %s\r\nContent-Type: %s\r\n%sContent-Length: %d\r\nConnection: %s\r\n\r\n" % (
                code, REASON.get(code, "Answer"), kind, "".join("%s: %s\r\n" % h for h in more.items()), len(data), "close" if fields.get("connection", "").lower() == "close" else "keep-alive")).encode()
                + (b"" if method == "HEAD" else data))
            await writer.drain()
            if fields.get("connection", "").lower() == "close":
                break
    except (asyncio.IncompleteReadError, asyncio.TimeoutError, asyncio.LimitOverrunError, OSError, ValueError):
        pass
    finally:
        writer.close()


# --- plain HTTP, for apt

OUT = ssl.create_default_context(cafile=CAS)


async def http(reader, writer):
    """One request at a time, each on a connection of its own past here."""
    try:
        while True:
            head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), 120)
            lines = head.decode("latin-1").split("\r\n")[:-2]
            method, path, _ = lines[0].split(" ", 2)
            host = next((h.split(":", 1)[1].strip() for h in lines[1:] if h.lower().startswith("host:")), "").split(":")[0].lower()
            if method not in ("GET", "HEAD") or not host or host == PI or host.endswith("." + DOMAIN) or host.replace(".", "").isdigit():
                note("80 %s %s refused here" % (method, host))
                break
            note("80 %s http://%s%s" % (method, host, path))
            raw_r, raw_w = await way_out(host)
            inner_r, inner_w, plain = await tls_over(raw_r, raw_w, host)
            kept = [h for h in lines[1:] if not h.lower().startswith(("connection:", "proxy-"))]
            inner_w("\r\n".join([lines[0]] + kept + ["Connection: close", "", ""]).encode())
            async for data in inner_r():
                writer.write(data)
                await writer.drain()
            plain.close()
            break
    except (asyncio.IncompleteReadError, asyncio.TimeoutError, asyncio.LimitOverrunError, OSError, ValueError) as exc:
        note("80 ended: %s" % (exc or type(exc).__name__))
    finally:
        writer.close()


async def tls_over(raw_r, raw_w, host):
    """TLS to host over a connection already open, verified against CAS."""
    into, outof = ssl.MemoryBIO(), ssl.MemoryBIO()
    tls = OUT.wrap_bio(into, outof, server_hostname=host)

    async def turn(call):
        while True:
            try:
                got = call()
                if outof.pending:
                    raw_w.write(outof.read())
                    await raw_w.drain()
                return got
            except ssl.SSLWantReadError:
                if outof.pending:
                    raw_w.write(outof.read())
                    await raw_w.drain()
                data = await raw_r.read(65536)
                if data:
                    into.write(data)
                else:
                    into.write_eof()

    await turn(tls.do_handshake)

    def send(data):
        tls.write(data)
        raw_w.write(outof.read())

    async def body():
        while True:
            try:
                data = await turn(lambda: tls.read(65536))
            except (ssl.SSLEOFError, ssl.SSLZeroReturnError):
                return
            if not data:
                return
            yield data

    return body, send, raw_w


async def main():
    loop = asyncio.get_running_loop()
    # One UDP socket for each address asked, so that an answer comes from it.
    for a in (PI, "1.1.1.1"):
        await loop.create_datagram_endpoint(Dns, local_addr=(a, 53))
    servers = [
        await asyncio.start_server(dns_tcp, "0.0.0.0", 53),
        await asyncio.start_server(https, "0.0.0.0", 443, backlog=512),
        await asyncio.start_server(http, "0.0.0.0", 80, backlog=512),
        await asyncio.start_server(here, "127.0.0.1", 8443, ssl=OWN),
    ]
    note("up: %s is %s" % (DOMAIN, PI))
    await asyncio.gather(*(s.serve_forever() for s in servers))


asyncio.run(main())
