#!/usr/bin/env bash
# Completes the standby AdGuard's setup wizard and sets what the standby owns.
# Runs as the checkout's owner, after the firewall and the stack (setup.sh), and
# is idempotent: a second run changes nothing that is already right.
#
# AdGuard's wizard is one unauthenticated POST, /control/install/configure,
# which exists only until the first account is made, and the Pi's own
# adguard-setup.sh makes it too (the gateway's docs/decisions.md, AdGuard is
# configured through its API). Here it has to be automated: this host
# publishes AdGuard's port 3000 on the LAN, and whoever posts first owns the
# resolver. The firewall comes first (standby.nft forwards
# nothing to :3000 from the LAN, and :3443 from PI_LAN_IP alone), and this
# script claims the wizard from the host itself, at STANDBY_LAN_IP:3000, since
# host-originated traffic takes netavark's OUTPUT DNAT and never meets the
# forward chain, then proves it is closed.
#
# Two owners, one AdGuard. The gateway owns the DNS server settings, rewrites,
# rules, allowlists, clients and the filtering switches. Its sync brings each
# change here within 15 minutes. This script seeds the ones this host needs with
# the gateway's values, only until the *.${DOMAIN} rewrite exists (from this
# script or from the sync), so the standby answers correctly before the first
# push and a later run of this script never undoes one. The standby owns its
# blocklists, query log and statistics, and every run sets those.
#
# It also owns the certificate the sync pins. The sync reaches this AdGuard over
# HTTPS on STANDBY_LAN_IP:3443, with a self-signed certificate made here for that
# address alone. Only its public half, tls/adguard.crt, goes to the gateway, and
# its key exists only inside AdGuard. A purge leaves it beside the certificate,
# for the next install's AdGuard to have the same pair (../tools/reinstall.sh). A
# run makes a new one when there is none, when it names another address, within
# 30 days of its expiry, or with RENEW=1.
#
#   ./scripts/adguard-setup.sh           idempotent
#   RENEW=1 ./scripts/adguard-setup.sh   also replace the certificate
#
# It exits 3 where all is as it should be but a blocklist AdGuard could not
# fetch, and 1 for anything else.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

for var in STANDBY_LAN_IP PI_LAN_IP DOMAIN; do
  [[ -n "${!var:-}" ]] || { echo "${var} is unset in .env." >&2; exit 1; }
done
LISTS="${ROOT}/config/static/adguard/filters.tsv"
[[ -f "${LISTS}" ]] || { echo "Missing ${LISTS}" >&2; exit 1; }
command -v openssl >/dev/null ||
  { echo "openssl is not installed. It makes the certificate the gateway's sync pins." >&2; exit 1; }

# No prompt: the account made here is the one the gateway's .env must name, so
# it has to be written down before it exists.
if [[ -z "${ADGUARD_USER:-}" || -z "${ADGUARD_PASSWORD:-}" ]]; then
  cat >&2 <<'ERR'
ADGUARD_USER and ADGUARD_PASSWORD must both be set in .env. They become this
standby's AdGuard account, and the gateway's .env needs the same pair as
STANDBY_ADGUARD_USER and STANDBY_ADGUARD_PASSWORD for its sync.
ERR
  exit 1
fi

# Everything below talks to AdGuard from Python. The credentials reach it
# through the environment load_env exported, never through argv.
AGH_URL="http://${STANDBY_LAN_IP}:3000" LISTS="${LISTS}" CERT="${ROOT}/tls/adguard.crt" \
  python3 - <<'SETUPPY'
import base64, hashlib, json, os, re, shutil, ssl, subprocess, sys, tempfile, time
import urllib.error, urllib.request

base = os.environ["AGH_URL"]
user, password = os.environ["ADGUARD_USER"], os.environ["ADGUARD_PASSWORD"]
domain = os.environ["DOMAIN"].rstrip(".")
pi = os.environ["PI_LAN_IP"]
rewrite = "*." + domain
probes = ["vrrp-probe." + domain, "alive.gw-health"]
# The gateway's values for what its sync mirrors: Unbound by address, because
# AdGuard resolves an upstream hostname through its bootstrap servers, and
# sb_dns has no name service of its own. 1000 queries a second for each client,
# where AdGuard's default gives the whole LAN, one /24, 20 between them. No
# minimum TTL and no optimistic cache, so nothing answers for an Unbound that
# has died. alive.gw-health's TTL of 0 stays 0.
MIRRORED = {"upstream_dns": ["172.28.1.53:53"], "ratelimit": 1000, "ratelimit_subnet_len_ipv4": 32,
            "cache_ttl_min": 0, "cache_optimistic": False}
# The default list the wizard enables: about 183,000 rules the budget has no
# room for beside filters.tsv.
FILTER_1 = "https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt"
# Six hours of query log keeps a takeover's queries inspectable without a
# 90-day file on the SD card. Statistics keep AdGuard's own 24 hours.
OWNED = {"querylog": {"enabled": True, "anonymize_client_ip": False, "interval": 6 * 3600 * 1000},
         "stats": {"enabled": True, "interval": 24 * 3600 * 1000}}
# HTTPS for the gateway's sync, on a port of its own: AdGuard v1.0.3 refuses
# port_https equal to its web port (internal/home/web.go validatePorts). No
# DNS-over-TLS, -QUIC or DNSCrypt, no server_name, and no forced redirect, which
# would answer only after the credentials had crossed in plain HTTP. Port 3000
# stays plain, for this host alone. serve_plain_dns is sent, never left to
# AdGuard's carry-over, because port 53 is what this host is for. From v1.0.3
# AdGuard keeps port_dnscrypt and dnscrypt_config_file from its own file
# whatever this sends (internal/home/tls.go, confFromTLSSettings), so a
# DNSCrypt port set there by hand is the smoke test's to report.
standby = os.environ["STANDBY_LAN_IP"]
CERT = os.environ["CERT"]
KEPT_KEY = os.path.join(os.path.dirname(CERT), "adguard.key")
TLS = {"enabled": True, "server_name": "", "force_https": False, "port_https": 3443,
       "port_dns_over_tls": 0, "port_dns_over_quic": 0, "port_dnscrypt": 0,
       "dnscrypt_config_file": "", "certificate_path": "", "private_key_path": "",
       "serve_plain_dns": True}
# Two years, replaced in its last 30 days. Both smoke tests fail from then on,
# because the gateway's sync stops at expiry until it holds the new one.
DAYS, RENEW_WITHIN = 730, 30 * 86400

failures, unfetched = [], []


def ok(msg):
    print("OK    " + msg)


def note(msg):
    print("note  " + msg, flush=True)


def fail(msg):
    print("FAIL  " + msg)
    failures.append(msg)


def die(msg):
    print("FAIL  " + msg)
    sys.exit(1)


problems = []
if len(password) < 8:
    problems.append("ADGUARD_PASSWORD has %d characters. AdGuard refuses fewer than 8" % len(password))
for name, value in (("ADGUARD_USER", user), ("ADGUARD_PASSWORD", password)):
    if "$" in value:
        problems.append("%s contains '$': the gateway passes it through Compose, which would "
                        "interpolate it, so its sync would log in with something else" % name)
if ":" in user:
    problems.append("ADGUARD_USER contains ':', which HTTP Basic authentication cannot carry")
if problems:
    for p in problems:
        print("FAIL  " + p)
    sys.exit(1)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    # A redirect is an answer in itself here: AdGuard sends every other path to
    # install.html during first run, and to the login page after it.
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


plain = opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)
auth = "Basic " + base64.b64encode(("%s:%s" % (user, password)).encode()).decode()


def request(method, path, body=None, authed=True, timeout=30):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data=data, method=method)
    if authed:
        req.add_header("Authorization", auth)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with opener.open(req, timeout=timeout) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read()


def text(raw):
    return raw.decode(errors="replace").strip()[:300]


def call(method, path, body=None, timeout=30):
    try:
        status, raw = request(method, path, body, timeout=timeout)
    except (urllib.error.URLError, OSError) as exc:
        die("%s %s: %s" % (method, path, getattr(exc, "reason", exc)))
    if status in (401, 403, 429):
        die("%s %s: HTTP %d. AdGuard refused ADGUARD_USER/ADGUARD_PASSWORD. After five failed "
            "logins it blocks the source for 15 minutes, so fix .env before retrying" % (method, path, status))
    if status != 200:
        die("%s %s: HTTP %d %s" % (method, path, status, text(raw)))
    if method != "GET":
        return raw
    try:
        return json.loads(raw)
    except ValueError:
        die("GET %s did not return JSON: %s" % (path, text(raw)))


def wizard_open():
    """True while AdGuard is in first run: only then is this path served, with a 200."""
    status, raw = request("GET", "/control/install/get_addresses", authed=False, timeout=10)
    if status != 200:
        return False
    try:
        return "interfaces" in json.loads(raw)
    except (ValueError, TypeError):
        die("%s:3000 answered 200 to the wizard probe, but not as AdGuard: %s" % (base, text(raw)))


# --- the wizard ----------------------------------------------------------------
# The stack's units count as started before AdGuard listens.
deadline = time.monotonic() + 90
while True:
    try:
        first_run = wizard_open()
        break
    except (urllib.error.URLError, OSError) as exc:
        if time.monotonic() > deadline:
            die("AdGuard does not answer at %s (%s): is the stack up? make ps"
                % (base, getattr(exc, "reason", exc)))
        time.sleep(3)

if first_run:
    # 0.0.0.0 inside the container: the host addresses exist only in the host's
    # namespace, and which of them AdGuard is reachable on is compose.yaml's
    # ports, not this. 3000 is the port the wizard already serves, so AdGuard
    # does not restart its web server on one that is not published.
    body = {"web": {"ip": "0.0.0.0", "port": 3000}, "dns": {"ip": "0.0.0.0", "port": 53},
            "username": user, "password": password, "language": "en"}
    status, raw = request("POST", "/control/install/configure", body, authed=False, timeout=60)
    if status == 200 and text(raw) == "OK":
        ok("setup wizard completed: account %s created" % user)
    elif status == 403:
        # Most likely the stack started before the firewall, so the fresh start
        # has to come after it, or the same window opens again.
        die("the wizard closed before this script completed it: something else claimed this "
            "AdGuard. sudo podman logs sb-adguardhome says what. To start again: make down, "
            "remove and recreate the sb_adguard_conf and sb_adguard_work volumes (sudo podman "
            "volume rm, then sudo ./scripts/host-prep.sh), load the firewall first (make firewall), "
            "then ./scripts/setup.sh --from stack")
    elif status == 422:
        die("AdGuard refused ADGUARD_PASSWORD as too weak: %s" % text(raw))
    elif status == 400:
        die("AdGuard rejected the wizard request, or could not bind 53 or 3000 inside its "
            "container: %s" % text(raw))
    elif status == 500:
        die("AdGuard could not start its DNS server or write its configuration: %s" % text(raw))
    else:
        die("POST /control/install/configure: HTTP %d %s" % (status, text(raw)))
else:
    note("setup wizard already completed. Logging in")

# force_https, which nothing here sets, makes AdGuard redirect every plain
# request, this script's included. The certificate it pinned still opens HTTPS,
# and the TLS step below turns the redirect off again.
try:
    status, raw = request("GET", "/control/status")
except (urllib.error.URLError, OSError):
    status = 0
if status == 307:
    try:
        with open(CERT) as fh:
            pinned = fh.read()
    except OSError:
        pinned = ""
    if "BEGIN CERTIFICATE" not in pinned:
        die("AdGuard redirects plain HTTP to HTTPS (force_https) and %s is missing, so this script "
            "cannot reach it: turn force_https off in its UI (ssh -L to ports 3000 and 3443)" % CERT)
    base = "https://%s:%d" % (standby, TLS["port_https"])
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}), NoRedirect,
        urllib.request.HTTPSHandler(context=ssl.create_default_context(cadata=pinned)))
    note("AdGuard redirects plain HTTP (force_https): working over HTTPS with tls/adguard.crt")

# --- its lists -----------------------------------------------------------------
# After a restart AdGuard's pages answer at once and its lists load behind them,
# for a minute with a million rules. Until then it serves no DNS, answers 404
# for rewrites and filtering, and holds a change of its DNS settings back.
began, told = time.monotonic(), False
while True:
    try:
        if request("GET", "/control/filtering/status")[0] != 404:
            break
    except (urllib.error.URLError, OSError):
        pass
    waited = time.monotonic() - began
    if waited > 300:
        die("AdGuard has not loaded its lists in five minutes, so it serves no DNS: sudo podman logs sb-adguardhome")
    if waited > 5 and not told:
        told = True
        note("AdGuard is loading its lists, for up to five minutes. It serves no DNS until then")
    time.sleep(2)

version = call("GET", "/control/status").get("version")
ok("AdGuard %s accepts ADGUARD_USER" % version)

# --- what the gateway owns: seeded once, then left to its sync -------------------
rewrites = call("GET", "/control/rewrite/list") or []
ours = [r for r in rewrites if str(r.get("domain", "")).lower().rstrip(".") == rewrite.lower()]
dns = call("GET", "/control/dns_info")
if first_run or not ours:
    change = {k: v for k, v in MIRRORED.items() if dns.get(k) != v}
    if change:
        # AdGuard answers once the download of its own default list lets go of
        # the server. With no way out, that is half a minute after the wizard.
        call("POST", "/control/dns_config", change, timeout=120)
        dns = call("GET", "/control/dns_info")
    for key, want in MIRRORED.items():
        if dns.get(key) == want:
            ok("%s is %s, as on the gateway" % (key, json.dumps(want)))
        else:
            fail("%s is %s after setting it to %s" % (key, json.dumps(dns.get(key)), json.dumps(want)))
    if (call("GET", "/control/rewrite/settings") or {}).get("enabled") is not True:
        call("PUT", "/control/rewrite/settings/update", {"enabled": True})
    if not ours:
        call("POST", "/control/rewrite/add", {"domain": rewrite, "answer": pi, "enabled": True})
        ours = [r for r in call("GET", "/control/rewrite/list") or []
                if str(r.get("domain", "")).lower().rstrip(".") == rewrite.lower()]
else:
    # The gateway's now. A difference here is its sync's to correct, or the
    # gateway's to fix. Changing it here would only be pushed over.
    for key, want in MIRRORED.items():
        if dns.get(key) != want:
            note("%s is %s, not %s: mirrored from the gateway. Change it there"
                 % (key, json.dumps(dns.get(key)), json.dumps(want)))

# Without these three the standby answers every internal name with a public
# address, whoever owns them.
wrong = [r for r in ours if r.get("answer") != pi or r.get("enabled") is False]
if ours and not wrong:
    ok("%s rewrites to %s" % (rewrite, pi))
elif not ours:
    fail("there is no %s rewrite after adding it" % rewrite)
else:
    fail("%s is rewritten to %s, not %s alone and enabled: the gateway owns rewrites: fix it "
         "there and its sync corrects this one" % (rewrite, ", ".join(
             "%s%s" % (r.get("answer"), "" if r.get("enabled") is not False else " (disabled)")
             for r in ours), pi))
if (call("GET", "/control/rewrite/settings") or {}).get("enabled") is True:
    ok("rewrites are enabled")
else:
    fail("rewrites are disabled. The gateway's sync mirrors this switch, so enable it there")
filtering = call("GET", "/control/filtering/status")
if filtering.get("enabled") is True:
    ok("filtering is enabled")
else:
    fail("filtering is disabled, which also switches rewrites off. The gateway's sync mirrors "
         "this switch, so enable it there")

# --- what the standby owns: set on every run ------------------------------------
# Read, merge, write back whole: the PUT replaces the configuration, so names
# the operator added to the ignore lists survive and only the probes are added.
for kind, want in OWNED.items():
    label = "query log" if kind == "querylog" else "statistics"
    current = call("GET", "/control/%s/config" % kind)
    ignored = list(current.get("ignored") or [])
    have = {n.lower() for n in ignored}
    ignored += [n for n in probes if n.lower() not in have]
    body = dict(current)
    body.update(want)
    body.update(ignored=ignored, ignored_enabled=True)
    if body != current:
        call("PUT", "/control/%s/config/update" % kind, body)
    after = call("GET", "/control/%s/config" % kind)
    kept = {n.lower() for n in after.get("ignored") or []}
    off = [k for k, v in want.items() if after.get(k) != v]
    lost = [n for n in probes if n.lower() not in kept]
    if off or lost or after.get("ignored_enabled") is not True:
        fail("%s: AdGuard accepted the update but holds %s" % (label, json.dumps(after, sort_keys=True)))
    else:
        ok("%s: %d h retention, ignoring %s" % (label, want["interval"] // 3600000, ", ".join(probes)))

for f in filtering.get("filters") or []:
    if f.get("url") == FILTER_1 and f.get("enabled"):
        # Each filter write rebuilds every engine. This one shrinks them.
        call("POST", "/control/filtering/set_url",
             {"url": FILTER_1, "whitelist": False,
              "data": {"name": f.get("name") or "AdGuard DNS filter", "url": FILTER_1, "enabled": False}},
             timeout=180)


def urls(filtering):
    return {f.get("url", "") for key in ("filters", "whitelist_filters")
            for f in filtering.get(key) or []}


present = urls(filtering)
added = kept_lists = 0
with open(os.environ["LISTS"], encoding="utf-8") as fh:
    for line in fh:
        line = line.rstrip("\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        name, sep, url = line.partition("\t")
        name, url = name.strip(), url.strip()
        if not sep or not url:
            fail("filters.tsv: malformed line: %s" % line)
            continue
        if url in present:
            print("  present  %s" % name)
            kept_lists += 1
            continue
        # AdGuard downloads the list before it answers, and gives up after five
        # minutes, with a 400 (the gateway's adguard-filters.sh). A request cut
        # off before its answer is judged by what AdGuard then holds.
        try:
            status, raw = request("POST", "/control/filtering/add_url",
                                  {"name": name, "url": url, "whitelist": False}, timeout=320)
        except (urllib.error.URLError, OSError) as exc:
            status, raw = 0, str(getattr(exc, "reason", exc)).encode()
        if status == 200 or (not 400 <= status < 500
                             and url in urls(call("GET", "/control/filtering/status"))):
            print("  added    %s" % name)
            added += 1
        else:
            print("FAIL  could not add %s: HTTP %d %s" % (name, status, text(raw)))
            unfetched.append(name)

filtering = call("GET", "/control/filtering/status")
if any(f.get("url") == FILTER_1 and f.get("enabled") for f in filtering.get("filters") or []):
    fail("the default AdGuard DNS filter is still enabled")
else:
    ok("the default AdGuard DNS filter is off")
rules = sum(int(f.get("rules_count") or 0) for f in filtering.get("filters") or [] if f.get("enabled"))
ok("blocklists: %d added, %d already present, %d rules enabled now "
   "(make smoke fails above 380000)" % (added, kept_lists, rules))

# --- the certificate the gateway's sync pins -----------------------------------------
# Made here, handed to AdGuard through this host's own API, and kept nowhere
# else but in tls/ from a purge to the next install: the key never leaves this
# host, and only the certificate does, as tls/adguard.crt. Never the gateway's
# wildcard key: this host is not trusted with it.
def openssl(*args, data=None):
    try:
        return subprocess.run(("openssl",) + args, input=data, capture_output=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired) as exc:
        die("openssl %s: %s" % (args[0], exc))


def unfit(pem):
    """Why the certificate in pem cannot stay, or empty if it can."""
    if "BEGIN CERTIFICATE" not in pem:
        return ["there is none"]
    san = openssl("x509", "-noout", "-ext", "subjectAltName", data=pem.encode())
    if san.returncode != 0:
        return ["openssl cannot read it"]
    names = re.findall(r"(?:IP Address|DNS):([^,\s]+)", san.stdout.decode(errors="replace"))
    why = []
    if names != [standby]:
        why.append("it names %s, not %s alone" % (", ".join(names) or "no address", standby))
    if openssl("x509", "-noout", "-checkend", str(RENEW_WITHIN), data=pem.encode()).returncode != 0:
        why.append("it expires within %d days" % (RENEW_WITHIN // 86400))
    return why


def new_pair():
    work = tempfile.mkdtemp()
    try:
        key, crt = os.path.join(work, "key.pem"), os.path.join(work, "cert.pem")
        made = openssl("req", "-x509", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                       "-nodes", "-sha256", "-days", str(DAYS), "-subj", "/CN=standby AdGuard %s" % standby,
                       "-keyout", key, "-out", crt,
                       "-addext", "subjectAltName=IP:%s" % standby,
                       "-addext", "basicConstraints=critical,CA:FALSE",
                       "-addext", "keyUsage=critical,digitalSignature",
                       "-addext", "extendedKeyUsage=serverAuth")
        if made.returncode != 0:
            die("openssl could not make the certificate: %s" % made.stderr.decode(errors="replace").strip()[:300])
        with open(crt) as fh:
            cert_pem = fh.read()
        with open(key) as fh:
            key_pem = fh.read()
        return cert_pem, key_pem
    finally:
        shutil.rmtree(work, ignore_errors=True)


def kept_pair():
    """The pair a purge left in tls/, or None unless both are there and still fit."""
    try:
        with open(CERT) as crt, open(KEPT_KEY) as key:
            cert_pem, key_pem = crt.read(), key.read()
    except OSError:
        return None
    of_cert = openssl("x509", "-noout", "-pubkey", data=cert_pem.encode()).stdout
    of_key = openssl("pkey", "-pubout", data=key_pem.encode()).stdout
    return (cert_pem, key_pem) if of_key and of_key == of_cert and not unfit(cert_pem) else None


def b64(text):
    return base64.b64encode(text.encode()).decode()


tls = call("GET", "/control/tls/status")
served = base64.b64decode(tls.get("certificate_chain") or "").decode(errors="replace")
replace = unfit(served)
if tls.get("enabled") and not (tls.get("valid_cert") and tls.get("valid_key") and tls.get("valid_pair")):
    replace.append("AdGuard holds it with an invalid key or pair")
if os.environ.get("RENEW") == "1":
    replace.append("RENEW=1")
drift = sorted(k for k, v in TLS.items() if (tls.get(k) or type(v)()) != v)
if replace:
    pair = kept_pair() if not served and os.environ.get("RENEW") != "1" else None
    if pair:
        note("this AdGuard has no certificate yet, and takes the pair a purge left in tls/")
    else:
        note("making a new certificate for %s: %s" % (standby, "; ".join(dict.fromkeys(replace))))
    cert_pem, key_pem = pair or new_pair()
    body = dict(TLS, certificate_chain=b64(cert_pem), private_key=b64(key_pem), private_key_saved=False)
elif drift:
    note("AdGuard's TLS settings differ in %s. Putting them back with the same certificate" % ", ".join(drift))
    body = dict(TLS, certificate_chain=tls["certificate_chain"], private_key="", private_key_saved=True)
else:
    body = None
if body:
    # AdGuard v1.0.3 starts HTTPS on config.TLS.PortHTTPS (web.go L486-L499),
    # which the configure handler writes only in a deferred call, after it has
    # set the restart going (web.go L838-L842, L896-L904, config.go L616-L618).
    # Turning HTTPS on, or moving it, can so bind the port it had before, 443 on
    # a fresh install, while reporting the new one: observed on 2 of 26 fresh
    # installs. The same settings sent disabled first put the port in place
    # before anything starts: 26 of 26.
    steps = [body]
    if not tls.get("enabled") or tls.get("port_https") != TLS["port_https"]:
        steps.insert(0, dict(body, enabled=False))
    for step in steps:
        # A 200 is not acceptance: AdGuard answers 200 with the status, and keeps
        # the old configuration, when it cannot load the pair.
        raw = call("POST", "/control/tls/configure", step, timeout=60)
        try:
            got = json.loads(raw)
        except ValueError:
            die("POST /control/tls/configure did not return JSON: %s" % text(raw))
        if bool(got.get("enabled")) != step["enabled"] or not (
                got.get("valid_cert") and got.get("valid_key") and got.get("valid_pair")):
            die("AdGuard did not take the TLS configuration: %s" % (got.get("warning_validation") or text(raw)))
    # Plain HTTP again, with force_https off: the HTTPS server is restarting.
    base, opener = os.environ["AGH_URL"], plain
    tls = call("GET", "/control/tls/status")
    served = base64.b64decode(tls.get("certificate_chain") or "").decode(errors="replace")
    drift = sorted(k for k, v in TLS.items() if (tls.get(k) or type(v)()) != v)
    if drift or unfit(served):
        fail("AdGuard's TLS settings still differ after configuring them: %s" % ", ".join(
            drift + unfit(served)))

# AdGuard restarts its HTTPS server after it answers, so the first handshakes
# may find nothing listening. An empty cadata would load the system's roots.
if "BEGIN CERTIFICATE" not in served:
    die("AdGuard holds no certificate after configuring one")
if os.path.exists(KEPT_KEY):
    os.unlink(KEPT_KEY)
https_url = "https://%s:%d/control/status" % (standby, TLS["port_https"])
tls_opener = urllib.request.build_opener(
    urllib.request.ProxyHandler({}), NoRedirect,
    urllib.request.HTTPSHandler(context=ssl.create_default_context(cadata=served)))
deadline, answered = time.monotonic() + 20, None
while answered is None:
    req = urllib.request.Request(https_url)
    req.add_header("Authorization", auth)
    try:
        with tls_opener.open(req, timeout=10) as resp:
            answered = json.loads(resp.read()).get("version")
    except (urllib.error.URLError, OSError, ValueError) as exc:
        if time.monotonic() > deadline:
            fail("%s does not answer with the certificate AdGuard holds: %s\n      If nothing "
                 "listens there, AdGuard bound HTTPS elsewhere: make restart, while the "
                 "gateway holds DNS_VIP, then make adguard" % (https_url, getattr(exc, "reason", exc)))
            break
        time.sleep(2)

try:
    with open(CERT) as fh:
        kept = fh.read()
except OSError:
    kept = ""
if kept != served:
    os.makedirs(os.path.dirname(CERT), exist_ok=True)
    with open(CERT + ".tmp", "w") as fh:
        fh.write(served)
    os.chmod(CERT + ".tmp", 0o644)
    os.replace(CERT + ".tmp", CERT)
fingerprint = ":".join("%02X" % b for b in hashlib.sha256(ssl.PEM_cert_to_DER_cert(served)).digest())
if answered:
    ok("AdGuard %s answers HTTPS on %s:%d with tls/adguard.crt, valid until %s"
       % (answered, standby, TLS["port_https"], tls.get("not_after")))
print("      SHA-256 %s" % fingerprint)
changed = kept != served

# --- the wizard must be closed, whatever happened above ----------------------------
try:
    still_open = wizard_open()
except (urllib.error.URLError, OSError) as exc:
    die("could not re-check the setup wizard: %s" % getattr(exc, "reason", exc))
if still_open:
    fail("GET /control/install/get_addresses still answers 200: the unauthenticated wizard is open")
else:
    ok("the setup wizard is closed")

if failures:
    print("\n%d problem(s) above. AdGuard is not ready to stand in for the gateway." % len(failures))
    sys.exit(1)
print("\nThe standby's AdGuard is ready. On the gateway, set STANDBY_ADGUARD_USER and\n"
      "STANDBY_ADGUARD_PASSWORD to this .env's ADGUARD_USER and ADGUARD_PASSWORD, copy\n"
      "tls/adguard.crt there and name it in STANDBY_ADGUARD_CERT, then run make schedule\n"
      "there to install the sync, and make standby-sync for the first push.")
if changed:
    print("\ntls/adguard.crt is new (SHA-256 above). Until the gateway holds it, every sync\n"
          "fails. From a machine that reaches both over SSH:\n"
          "  ssh <standby> cat %s |\n"
          "    ssh <pi> 'cat > <STANDBY_ADGUARD_CERT> && chmod 644 <STANDBY_ADGUARD_CERT>'\n"
          "then, on the Pi, make validate (it prints the same fingerprint) and make standby-sync."
          % CERT)
if unfetched:
    print("\nReady but for %d blocklist(s) AdGuard could not fetch, named above. make adguard\n"
          "tries them again, and make smoke fails until it holds them." % len(unfetched))
    sys.exit(3)
SETUPPY
