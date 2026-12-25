#!/usr/bin/env bash
# Completes AdGuard's setup wizard on this Pi and holds the settings the
# estate depends on, so AdGuard needs no browser step at all. The setup
# step runs it right after the stack, and make reload runs it again.
# Idempotent: a second run changes nothing that is already right.
#
# The wizard is one unauthenticated POST, /control/install/configure, which
# answers only until the first account is made and 403 after
# (internal/home/control.go, preInstallHandler, at v1.0.3), so whoever posts
# first owns the resolver. This claims it from the host, at AdGuard's fixed
# address on gw_dns, which nothing on the LAN reaches, and Traefik refuses
# /control/install on dns.<domain> to everyone
# (config/templates/traefik/dynamic/adguard.yaml.tmpl). The account is .env's
# ADGUARD_USER and ADGUARD_PASSWORD, which setup.sh generates.
#
# What it holds, on every run, as the standby's own seeding holds them there
# (standby/scripts/adguard-setup.sh) and make smoke checks them:
#   Unbound by its fixed address as the only upstream, never by name: AdGuard
#     resolves an upstream name through its public bootstrap servers.
#   1000 queries a second for each device: ratelimit 1000 and
#     ratelimit_subnet_len_ipv4 32, not AdGuard's 20 for each /24, which one
#     browser's page load passes. AdGuard drops a query over it unanswered.
#   no minimum TTL and no optimistic cache, so keepalived's TTL-0 probe is
#     never answered for an Unbound that has died.
#   no reverse lookup of a private address: AdGuard would ask its container's
#     resolvers, 1.1.1.1 and 9.9.9.9, for each device it meets.
#   the *.DOMAIN rewrite to PI_LAN_IP, enabled, with rewrites and filtering on.
# Everything else in AdGuard is the household's own: the blocklists are
# adguard-filters.sh's, added and never forced, and the query log, the
# statistics, the clients and the custom rules are left as they are.
#
# And its look: config/static/adguard/theme/adguard-theme.css, written into
# THEME_DIR under the names of AdGuard's own two stylesheets, which its build
# names by their content, read from its sign-in page and its main page.
# gw-adguard-theme serves that directory, and Traefik sends AdGuard's
# stylesheet addresses there, falling back to AdGuard for any it lacks
# (config/templates/traefik/dynamic/adguard.yaml.tmpl). After an update of
# AdGuard, its page is plain until this runs again, as make update does.
# The theme finds AdGuard's menu by the ids menu and header, which --check
# holds AdGuard's script to.
#
#   ./scripts/adguard-setup.sh            claim the wizard if open, then converge
#   ./scripts/adguard-setup.sh --check    compare, changing nothing
# Run as root, or with THEME_DIR writable: the theme is written there.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

CHECK=0
case "${1:-}" in
  "") ;;
  --check) CHECK=1 ;;
  *) echo "Usage: $0 [--check]" >&2; exit 2 ;;
esac

for var in PI_LAN_IP DOMAIN; do
  [[ -n "${!var:-}" ]] || { echo "${var} is unset in .env." >&2; exit 1; }
done
if [[ -z "${ADGUARD_USER:-}" || -z "${ADGUARD_PASSWORD:-}" ]]; then
  cat >&2 <<'ERR'
ADGUARD_USER and ADGUARD_PASSWORD are not in .env. setup.sh's env step
generates them for a new install. On an install whose wizard was done by
hand, put that account there: AdGuard keeps it as a name and a bcrypt hash
(docs/01-install.md, Post-install).
ERR
  exit 1
fi

# The address the stack fixes for AdGuard on gw_dns, unless named.
if [[ -z "${ADGUARD_URL:-}" ]]; then
  agh_ip="$(stack_fixed_address adguardhome gw_dns 2>/dev/null || true)"
  [[ -n "${agh_ip}" ]] || { echo "could not find gw-adguardhome's address on gw_dns" >&2; exit 1; }
  ADGUARD_URL="http://${agh_ip}:3000"
fi

# The credentials reach Python through the environment load_env exported,
# never through argv.
THEME_DIR="${THEME_DIR:-/var/lib/gateway-adguard-theme}"
AGH_URL="${ADGUARD_URL}" CHECK="${CHECK}" THEME_DIR="${THEME_DIR}" \
  THEME_SRC="${ROOT}/config/static/adguard/theme/adguard-theme.css" python3 - <<'PY'
import base64, json, os, re, sys, tempfile, time, urllib.error, urllib.request

base = os.environ["AGH_URL"]
check = os.environ["CHECK"] == "1"
user, password = os.environ["ADGUARD_USER"], os.environ["ADGUARD_PASSWORD"]
domain = os.environ["DOMAIN"].rstrip(".").lower()
pi = os.environ["PI_LAN_IP"]
rewrite = "*." + domain
HELD = {"upstream_dns": ["172.28.1.53:53"], "ratelimit": 1000, "ratelimit_subnet_len_ipv4": 32,
        "cache_ttl_min": 0, "cache_optimistic": False, "use_private_ptr_resolvers": False}
failures = []


def say(level, msg):
    print("%-5s %s" % (level, msg), flush=True)
    if level == "FAIL":
        failures.append(msg)


def die(msg):
    say("FAIL", msg)
    sys.exit(1)


problems = []
if len(password) < 8:
    problems.append("ADGUARD_PASSWORD has %d characters. AdGuard refuses fewer than 8" % len(password))
for name, value in (("ADGUARD_USER", user), ("ADGUARD_PASSWORD", password)):
    if "$" in value:
        problems.append("%s contains '$', which the standby sync's Compose environment would interpolate" % name)
if ":" in user:
    problems.append("ADGUARD_USER contains ':', which HTTP Basic authentication cannot carry")
for p in problems:
    say("FAIL", p)
if problems:
    sys.exit(1)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    # AdGuard sends every other path to install.html during first run, and
    # to the login page after it: a redirect is an answer in itself.
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)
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
        die("AdGuard refused ADGUARD_USER and ADGUARD_PASSWORD (HTTP %d): .env holds another account than "
            "AdGuard's, or, on a new install, something else completed its wizard before this did. After five "
            "failed logins it blocks this host for 15 minutes, so put .env right before running this again "
            "(docs/01-install.md, Post-install)" % status)
    if status != 200:
        die("%s %s: HTTP %d %s" % (method, path, status, text(raw)))
    if method != "GET":
        return raw
    try:
        return json.loads(raw) if raw.strip() else {}
    except ValueError:
        die("GET %s did not answer JSON: %s" % (path, text(raw)))


def wizard_open():
    """True while AdGuard is in first run: only then is this path served, with a 200."""
    status, raw = request("GET", "/control/install/get_addresses", authed=False, timeout=10)
    if status != 200:
        return False
    try:
        return "interfaces" in json.loads(raw)
    except (ValueError, TypeError):
        die("%s answered 200 to the wizard probe, but not as AdGuard: %s" % (base, text(raw)))


# --- the wizard ------------------------------------------------------------
# The stack's units count as started before AdGuard listens.
deadline = time.monotonic() + 120
while True:
    try:
        first_run = wizard_open()
        break
    except (urllib.error.URLError, OSError) as exc:
        if time.monotonic() > deadline:
            die("AdGuard does not answer at %s (%s): is the stack up? make ps" % (base, getattr(exc, "reason", exc)))
        time.sleep(3)

if first_run and check:
    die("AdGuard's setup wizard is open, so it serves no DNS and whoever posts it first owns it: make adguard")
if first_run:
    # 0.0.0.0 inside the container: which host addresses reach it is the
    # stack's ports, not this. 3000 is the port the wizard already serves, so
    # AdGuard does not move its web server to one nothing reaches.
    body = {"web": {"ip": "0.0.0.0", "port": 3000}, "dns": {"ip": "0.0.0.0", "port": 53},
            "username": user, "password": password, "language": "en"}
    status, raw = request("POST", "/control/install/configure", body, authed=False, timeout=60)
    if status == 200:
        say("SET", "AdGuard's setup wizard completed, its account %s from .env" % user)
    elif status == 403:
        die("the wizard closed before this could complete it: something else claimed this AdGuard. "
            "sudo podman logs gw-adguardhome says what. To start again: make stop, then sudo podman volume rm "
            "gw_adguard_conf gw_adguard_work, sudo ./scripts/host-prep.sh, and make start")
    elif status == 422:
        die("AdGuard refused ADGUARD_PASSWORD as too weak: %s" % text(raw))
    else:
        die("POST /control/install/configure: HTTP %d %s" % (status, text(raw)))
    # It restarts its web server on the same port as it finishes.
    for _ in range(30):
        try:
            if request("GET", "/control/status")[0] == 200:
                break
        except (urllib.error.URLError, OSError):
            pass
        time.sleep(1)

# --- its lists -------------------------------------------------------------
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
        die("AdGuard has not loaded its lists in five minutes, so it serves no DNS: sudo podman logs gw-adguardhome")
    if waited > 5 and not told:
        told = True
        say("wait", "AdGuard is loading its lists, for up to five minutes. It serves no DNS until then")
    time.sleep(2)

version = call("GET", "/control/status").get("version")
say("OK", "AdGuard %s takes the account .env names, %s" % (version, user))

# --- what the estate depends on ---------------------------------------------
dns = call("GET", "/control/dns_info")
change = {k: v for k, v in HELD.items() if dns.get(k) != v}
if change and not check:
    # AdGuard answers once the download of its own default list lets go of the
    # server. With no way out, that is half a minute after the wizard.
    call("POST", "/control/dns_config", change, timeout=120)
    dns = call("GET", "/control/dns_info")
for key, want in HELD.items():
    if dns.get(key) == want:
        say("SET" if key in change else "OK", "%s is %s" % (key, json.dumps(want)))
    else:
        say("FAIL", "%s is %s, not %s%s" % (key, json.dumps(dns.get(key)), json.dumps(want),
                                            ": make adguard" if check else " after setting it"))

switches = (("/control/rewrite/settings", "/control/rewrite/settings/update", "DNS rewrites"),
            ("/control/filtering/status", "/control/filtering/config", "filtering"))
for get, put, label in switches:
    current = call("GET", get)
    if current.get("enabled") is True:
        say("OK", "%s are on" % label if label.endswith("s") else "%s is on" % label)
        continue
    if check:
        say("FAIL", "%s off: make adguard" % label)
        continue
    body = {"enabled": True} if "rewrite" in put else {"enabled": True, "interval": current.get("interval") or 24}
    call("PUT" if "rewrite" in put else "POST", put, body)
    say("SET", "%s switched on" % label)

rewrites = call("GET", "/control/rewrite/list") or []
ours = [r for r in rewrites if str(r.get("domain", "")).lower().rstrip(".") == rewrite]
wrong = [r for r in ours if r.get("answer") != pi or r.get("enabled") is False]
if ours and not wrong:
    say("OK", "%s rewrites to %s" % (rewrite, pi))
elif check:
    say("FAIL", "%s does not rewrite to %s alone and enabled: make adguard" % (rewrite, pi))
else:
    for r in wrong:
        call("POST", "/control/rewrite/delete", {"domain": r.get("domain"), "answer": r.get("answer")})
    if not [r for r in ours if r not in wrong]:
        call("POST", "/control/rewrite/add", {"domain": rewrite, "answer": pi, "enabled": True})
    after = [r for r in call("GET", "/control/rewrite/list") or []
             if str(r.get("domain", "")).lower().rstrip(".") == rewrite]
    if after and all(r.get("answer") == pi and r.get("enabled") is not False for r in after):
        say("SET", "%s rewrites to %s" % (rewrite, pi))
    else:
        say("FAIL", "%s still does not rewrite to %s alone after setting it" % (rewrite, pi))

# --- its look -----------------------------------------------------------------
def page(path, authed):
    try:
        status, raw = request("GET", path, authed=authed)
    except (urllib.error.URLError, OSError) as exc:
        die("GET %s: %s" % (path, getattr(exc, "reason", exc)))
    return raw.decode(errors="replace") if status == 200 else ""


main_page = page("/", True)
names = sorted(set(re.findall(r"\blogin\.[0-9a-f]+\.css\b", page("/login.html", False)))
               | set(re.findall(r"\bmain\.[0-9a-f]+\.css\b", main_page)))
theme_dir, theme = os.environ["THEME_DIR"], open(os.environ["THEME_SRC"], "rb").read()
if len(names) != 2:
    say("FAIL", "AdGuard's pages name %s, not one main and one login stylesheet, so its theme is not written: "
                "AdGuard changed how it loads them" % (", ".join(names) or "no stylesheet"))
else:
    want = dict.fromkeys(names + ["adguard-theme.css"], theme)
    try:
        held = {n: open(os.path.join(theme_dir, n), "rb").read() for n in os.listdir(theme_dir) if n.endswith(".css")}
    except OSError:
        held = {}
    stale = sorted(n for n in want if held.get(n) != want[n]) + sorted(n for n in held if n not in want)
    what = "AdGuard's theme is written for %s" % " and ".join(names)
    if not stale:
        say("OK", what)
    elif check:
        say("FAIL", "AdGuard's theme in %s differs in %s: make adguard" % (theme_dir, ", ".join(stale)))
    else:
        try:
            for n, body in want.items():
                fd, part = tempfile.mkstemp(dir=theme_dir, prefix=".%s." % n)
                with os.fdopen(fd, "wb") as fh:
                    fh.write(body)
                os.chmod(part, 0o644)
                os.replace(part, os.path.join(theme_dir, n))
            for n in held:
                if n not in want:
                    os.remove(os.path.join(theme_dir, n))
        except OSError as exc:
            die("could not write AdGuard's theme into %s (%s): run this as root" % (theme_dir, exc.strerror))
        say("SET", what)

# The ids AdGuard's templates give the menu's column and the header that
# holds its drawer, which its script carries as plain HTML. Without them the
# menu is flat and the drawer shows the page through it, which only a change
# to the theme mends, so a run that converges notes it and the check fails it.
scripts = re.findall(r"\bmain\.[0-9a-f]+\.js\b", main_page)
bundle = page("/" + scripts[0], True) if len(set(scripts)) == 1 else ""
missing = [i for i in ("menu", "header") if not re.search(r"\bid=\\?[\"']?%s\b" % i, bundle)]
if not missing:
    say("OK", "AdGuard's theme finds its menu by the ids menu and header")
else:
    say("FAIL" if check else "note",
        "AdGuard's script gives no element the id %s, so the theme's menu is flat and its drawer shows the "
        "page through it: fit adguard-theme.css to AdGuard's markup" % " or ".join(missing))

sys.exit(1 if failures else 0)
PY
