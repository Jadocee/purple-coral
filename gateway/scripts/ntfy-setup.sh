#!/usr/bin/env bash
# The Pi's own ntfy (stacks/observability.yaml), as .env describes it:
#
#   ntfy-setup.sh    make NTFY_PASSWORD and NTFY_READER_PASSWORD where .env
#                    holds none, then point ALERT_URL at its alerts topic and
#                    HOUSEHOLD_ALERT_URL at its household topic, each where it
#                    is empty, or is the Pi's own with another password
#
# Each URL signs in as estate, the account that may only publish, by the
# password in its user part, which every client sends as an Authorization
# header. Never in its query, which Traefik's access log keeps whole
# (docs/decisions.md, Alerts go to the Pi's own ntfy). A URL that is another
# service's, such as ntfy.sh, is left as it is and named: empty it, and the
# next run points it here. Run by setup.sh's ntfy step, so by make reload,
# and by make ntfy, as the user who owns the checkout. It names each key it
# wrote, never a value.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}"

[[ -f .env ]] || { echo "No .env here: ./scripts/setup.sh --only env makes it." >&2; exit 1; }

python3 -I - "${ROOT}/../tools" .env <<'PY'
import secrets
import string
import sys
import urllib.parse

sys.path.insert(0, sys.argv[1])
from envfile import load, save

path = sys.argv[2]
text, env = load(path)
changes = []
ALPHABET = string.ascii_letters + string.digits


def made(key):
    """A password of 24 letters and digits, about 143 bits, which a URL
    carries as it is and a phone's keyboard can type."""
    value = env.get(key, "")
    if not value:
        value = "".join(secrets.choice(ALPHABET) for _ in range(24))
        changes.append((key, value))
        env[key] = value
        print("made %s" % key)
    return value


password = made("NTFY_PASSWORD")
made("NTFY_READER_PASSWORD")

domain = env.get("DOMAIN", "")
host = "ntfy." + domain
if not domain or domain == "example.com":
    print("left ALERT_URL and HOUSEHOLD_ALERT_URL: DOMAIN is not set yet, and the next run points them here")
else:
    for key, topic in (("ALERT_URL", "alerts"), ("HOUSEHOLD_ALERT_URL", "household")):
        value = env.get(key, "")
        want = "https://estate:%s@%s/%s" % (password, host, topic)
        if value == want:
            continue
        if value:
            url = urllib.parse.urlsplit(value)
            if url.hostname != host:
                print("left %s: it is another service's, so what it is sent leaves the house" % key)
                continue
        changes.append((key, want))
        print("pointed %s at the Pi's ntfy, topic %s" % (key, topic))

if changes:
    save(path, text, changes)
PY
