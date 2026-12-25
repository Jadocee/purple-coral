#!/usr/bin/env bash
# This VM's WireGuard key on Mullvad, with VPN_SERVICE_PROVIDER=mullvad,
# through the API Mullvad's own app uses (mullvad-api in mullvadvpn-app):
#
#   where .env holds no WIREGUARD_PRIVATE_KEY, a key made here by openssl,
#     its public half registered as one of the account's devices, and the
#     key with the device's IPv4 address written to .env as
#     WIREGUARD_PRIVATE_KEY and WIREGUARD_ADDRESSES. The account number is
#     MULLVAD_ACCOUNT from the environment or asked on a terminal, and is
#     kept nowhere: the key is the device, and the number is needed again
#     only to register another.
#   SERVER_COUNTRIES and SERVER_CITIES held to Mullvad's WireGuard relays,
#     only those it owns while OWNED_ONLY is on, by the list gluetun's own
#     updater reads, and WIREGUARD_ENDPOINT_PORT to the ports those relays
#     answer on.
#
# A key already in .env is left alone, and Mullvad is not asked whether it
# is still a device, which would need the account. With --replace, once the
# account has changed, a new key is registered on the account given, written
# over the old with its address, and then the old key's device is removed
# from that account where it lists it. One on another account stays there,
# for that account to remove. A relay list Mullvad does not serve is noted,
# and nothing fails on it.
#
#   ./scripts/mullvad.sh             what setup.sh's vpn step runs
#   ./scripts/mullvad.sh --replace   a new key, as make proxmox-vm runs it
#                                    once the operator says the account has
#                                    changed. Then make reload
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
replace=0
case "${1:-}" in
  "") ;;
  --replace) replace=1 ;;
  *) echo "usage: ./scripts/mullvad.sh [--replace]" >&2; exit 2 ;;
esac
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

provider="${VPN_SERVICE_PROVIDER:-}"
if [[ "${provider,,}" != mullvad ]]; then
  echo "VPN_SERVICE_PROVIDER is ${provider:-empty}, so the key and address come from its own configuration generator (docs/02-install.md, section 3)."
  exit 0
fi

account=""
key="${WIREGUARD_PRIVATE_KEY:-}"
[[ "${key}" != from-your-vpn-provider ]] || key=""
if (( replace )) || [[ -z "${key}" ]]; then
  account="${MULLVAD_ACCOUNT:-}"
  if [[ -z "${account}" && -t 0 ]]; then
    if (( replace )); then
      echo "Give the Mullvad account's number, and this VM gets a new key, registered as one of its devices,"
      echo "in place of the key .env holds. The number is used for that alone and kept nowhere."
      echo "Or press Enter, and the key stays as it is."
    else
      echo "WIREGUARD_PRIVATE_KEY is empty. Give the Mullvad account's number, and this VM gets a key of its own,"
      echo "registered as one of the account's devices. The number is used for that alone and kept nowhere."
      echo "Or press Enter, and set the key and address from Mullvad's WireGuard configuration instead."
    fi
    while :; do
      read -r -s -p "Mullvad account number: " account || { echo; exit 1; }
      echo
      account="${account// /}"
      [[ -z "${account}" || "${account}" =~ ^[0-9]{16}$ ]] && break
      echo "  Not that: it is 16 digits, as Mullvad shows it. Again."
    done
  fi
fi

MULLVAD_ACCOUNT="${account}" MULLVAD_REPLACE="${replace}" ENV_FILE="${ROOT}/.env" python3 - <<'PY'
import base64, ipaddress, json, os, re, socket, subprocess, sys, urllib.error, urllib.parse, urllib.request

API = "https://api.mullvad.net"
env = os.environ
failed = False
# X25519 in DER as openssl writes it, PKCS #8 and SubjectPublicKeyInfo around
# the 32 raw bytes WireGuard takes in base64 (RFC 8410).
PRIVATE_DER = bytes.fromhex("302e020100300506032b656e04220420")
PUBLIC_DER = bytes.fromhex("302a300506032b656e032100")


def fail(msg):
    global failed
    failed = True
    print(msg, file=sys.stderr)


def listing(items):
    items = list(items)
    return ", ".join(items[:-1]) + " and " + items[-1] if len(items) > 1 else "".join(items)


def call(method, path, body=None, token=None, timeout=30):
    """Mullvad's status and JSON for one request."""
    headers = {"Accept": "application/json"}
    if body is not None:
        headers["Content-Type"] = "application/json"
    if token:
        headers["Authorization"] = "Bearer " + token
    request = urllib.request.Request(API + path, method=method, headers=headers,
                                     data=None if body is None else json.dumps(body).encode())
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            status, raw = response.status, response.read()
    except urllib.error.HTTPError as e:
        status, raw = e.code, e.read()
    try:
        return status, json.loads(raw) if raw else None
    except ValueError:
        return status, None


def unanswered(e):
    """Why Mullvad's API did not answer. AdGuard answers a name its lists refuse
    with 0.0.0.0 and ::, which this VM then fails to reach, so that answer names
    the Pi's lists as the cause (VM_MEDIA_HOST and media.txt on the gateway)."""
    try:
        found = {a[4][0] for a in socket.getaddrinfo(urllib.parse.urlsplit(API).hostname, 443,
                                                     type=socket.SOCK_STREAM)}
    except OSError:
        found = set()
    if found and found <= {"0.0.0.0", "::"}:
        return ("AdGuard on the Pi answers api.mullvad.net with 0.0.0.0, as it answers a name its lists "
                "refuse: set VM_MEDIA_HOST to this VM's address in the gateway's .env and run make reload "
                "there, which lets this VM alone through")
    return str(getattr(e, "reason", e))


def code(data):
    """An error's code, in code or, in Mullvad's newer form, type (mullvad-api's rest.rs)."""
    return str(data.get("code") or data.get("type") or "") if isinstance(data, dict) else ""


def keypair():
    """A new key and its public half, each base64 as WireGuard writes them."""
    try:
        der = subprocess.run(["openssl", "genpkey", "-algorithm", "X25519", "-outform", "DER"],
                             capture_output=True, check=True).stdout
        pub = subprocess.run(["openssl", "pkey", "-inform", "DER", "-pubout", "-outform", "DER"],
                             input=der, capture_output=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError) as e:
        sys.exit(f"openssl made no X25519 key ({e}). Nothing was registered.")
    if len(der) != 48 or not der.startswith(PRIVATE_DER) or len(pub) != 44 or not pub.startswith(PUBLIC_DER):
        sys.exit("openssl wrote an X25519 key in a form this does not read. Nothing was registered.")
    return base64.b64encode(der[16:]).decode(), base64.b64encode(pub[12:]).decode()


def put(values):
    path = env["ENV_FILE"]
    lines = open(path, encoding="utf-8").read().splitlines()
    for key, value in values.items():
        for i, line in enumerate(lines):
            if line.startswith(key + "="):
                lines[i] = f"{key}={value}"
                break
        else:
            lines.append(f"{key}={value}")
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def public_of(private):
    """The public half of a key .env holds, base64 as WireGuard writes it."""
    raw = base64.b64decode(private, validate=True)
    if len(raw) != 32:
        raise ValueError("WIREGUARD_PRIVATE_KEY is not 32 bytes")
    pub = subprocess.run(["openssl", "pkey", "-inform", "DER", "-pubout", "-outform", "DER"],
                         input=PRIVATE_DER + raw, capture_output=True, check=True).stdout
    return base64.b64encode(pub[12:]).decode()


def retire(old, token):
    """The old key's device removed from the account, where the account lists it."""
    by_hand = "remove it on Mullvad's account page"
    try:
        pub = public_of(old)
        status, devices = call("GET", "/accounts/v1/devices", token=token)
        if status != 200 or not isinstance(devices, list):
            print(f"Mullvad did not list the account's devices (HTTP {status}), so the old key's device may remain: {by_hand}.")
            return
        held = [d for d in devices if isinstance(d, dict) and d.get("pubkey") == pub]
        if not held:
            print("The account lists no device with the old key, so it stays on the account it was registered on,"
                  " for that account's page to remove.")
            return
        name = held[0].get("name")
        status, _ = call("DELETE", "/accounts/v1/devices/" + urllib.parse.quote(str(held[0].get("id", "")), safe=""), token=token)
        if status in (200, 204):
            print(f"removed the old key's device {name!r} from the account")
        else:
            print(f"Mullvad did not remove the old key's device {name!r} (HTTP {status}): {by_hand}.")
    except (urllib.error.URLError, OSError) as e:
        print(f"Mullvad's API did not answer ({unanswered(e)}), so the old key's device may remain: {by_hand}.")
    except (ValueError, subprocess.CalledProcessError) as e:
        print(f"The old key's public half could not be worked out ({e}), so its device may remain: {by_hand}.")


def register(account, old=""):
    private, public = keypair()
    try:
        status, data = call("POST", "/auth/v1/token", {"account_number": account})
        if status != 200 or not isinstance(data, dict) or not data.get("access_token"):
            if code(data) == "INVALID_ACCOUNT":
                sys.exit("Mullvad has no account by that number. Nothing was registered.")
            sys.exit(f"Mullvad gave no session for the account: HTTP {status} {code(data)}. Nothing was registered.")
        token = data["access_token"]
        status, device = call("POST", "/accounts/v1/devices", {"pubkey": public, "hijack_dns": False}, token)
        if code(device) == "MAX_DEVICES_REACHED":
            _, devices = call("GET", "/accounts/v1/devices", token=token)
            held = [f"{d.get('name')} (since {str(d.get('created', ''))[:10]})"
                    for d in devices if isinstance(d, dict)] if isinstance(devices, list) else []
            sys.exit("The account already has as many devices as Mullvad allows" +
                     (f": {listing(held)}" if held else "") +
                     ". Remove one on Mullvad's account page, then run this again.")
        if status != 201 or not isinstance(device, dict):
            sys.exit(f"Mullvad did not register the key: HTTP {status} {code(device)}. Nothing was written to .env.")
    except (urllib.error.URLError, OSError) as e:
        sys.exit(f"Mullvad's API did not answer ({unanswered(e)}). Nothing was written to .env.")
    # The key is of use only with the address Mullvad gave it, so a device
    # that cannot be written down is removed again rather than left behind.
    try:
        address = ipaddress.IPv4Interface(str(device.get("ipv4_address", "")))
        put({"WIREGUARD_PRIVATE_KEY": private, "WIREGUARD_ADDRESSES": str(address)})
    except (OSError, ValueError) as e:
        try:
            call("DELETE", "/accounts/v1/devices/" + urllib.parse.quote(str(device.get("id", "")), safe=""), token=token)
        except (urllib.error.URLError, OSError):
            pass
        sys.exit(f"The device Mullvad registered could not be written to .env ({e}), so it was removed again.")
    print(f"registered this VM as Mullvad's device {device.get('name')!r}, at {address}, and wrote its key and address to .env")
    if old:
        retire(old, token)
        print("gluetun takes the new key at its next start, which make reload gives it.")


def relays():
    countries = [x.strip() for x in env.get("SERVER_COUNTRIES", "").split(",") if x.strip()]
    cities = [x.strip() for x in env.get("SERVER_CITIES", "").split(",") if x.strip()]
    try:
        status, data = call("GET", "/www/relays/all/", timeout=60)
    except (urllib.error.URLError, OSError) as e:
        print(f"Mullvad's relay list did not load ({unanswered(e)}), so SERVER_COUNTRIES and SERVER_CITIES went unchecked.")
        return
    if status != 200 or not isinstance(data, list):
        print(f"Mullvad's relay list answered HTTP {status}, so SERVER_COUNTRIES and SERVER_CITIES went unchecked.")
        return
    # gluetun keeps a server whose country and city each equal one named, in
    # any case, an empty list keeping every server, and with OWNED_ONLY on
    # only a server whose owned field is true (storage/filter.go).
    owned = env.get("OWNED_ONLY", "") == "on"
    wg = [r for r in data if isinstance(r, dict) and r.get("type") == "wireguard"]
    for name, values, field in (("SERVER_COUNTRIES", countries, "country_name"), ("SERVER_CITIES", cities, "city_name")):
        known = {str(r.get(field, "")).casefold() for r in wg}
        for v in values:
            if v.casefold() not in known:
                fail(f"{name} names {v}, where Mullvad has no WireGuard relay, so gluetun never picks it")
    want_country = {c.casefold() for c in countries}
    want_city = {c.casefold() for c in cities}
    in_countries = [r for r in wg if r.get("active") and (not owned or r.get("owned") is True)
                    and (not countries or str(r.get("country_name", "")).casefold() in want_country)]
    chosen = [r for r in in_countries if not cities or str(r.get("city_name", "")).casefold() in want_city]
    if chosen:
        print(f"Mullvad has {len(chosen)} active WireGuard relays{' of its own' if owned else ''} where SERVER_COUNTRIES"
              " and SERVER_CITIES point.")
    else:
        offered = sorted({str(r.get("city_name", "")) for r in in_countries})
        hint = f". Those countries' cities: {listing(offered)}" if offered else ""
        if owned and not offered:
            hint = ". Mullvad owns none there, and OWNED_ONLY=off takes the relays it rents too"
        fail("SERVER_COUNTRIES and SERVER_CITIES together match no active WireGuard relay"
             + (" Mullvad owns" if owned else " of Mullvad's") + ", so gluetun finds no server to connect to" + hint)


def port():
    wep = env.get("WIREGUARD_ENDPOINT_PORT", "")
    if not wep.isdigit():
        return
    try:
        status, data = call("GET", "/app/v1/relays", timeout=60)
        ranges = [(int(lo), int(hi)) for lo, hi in data["wireguard"]["port_ranges"]]
    except (urllib.error.URLError, OSError, KeyError, TypeError, ValueError) as e:
        why = unanswered(e) if isinstance(e, OSError) else str(e)
        print(f"Mullvad's ports did not load ({why}), so WIREGUARD_ENDPOINT_PORT went unchecked.")
        return
    if not any(lo <= int(wep) <= hi for lo, hi in ranges):
        fail(f"WIREGUARD_ENDPOINT_PORT {wep} is not a port Mullvad's relays answer on: " +
             listing(str(lo) if lo == hi else f"{lo} to {hi}" for lo, hi in ranges))


account = env.get("MULLVAD_ACCOUNT", "").replace(" ", "")
key = env.get("WIREGUARD_PRIVATE_KEY", "")
if key == "from-your-vpn-provider":
    key = ""
replace = env.get("MULLVAD_REPLACE") == "1"
if account:
    if not re.fullmatch(r"[0-9]{16}", account):
        sys.exit("MULLVAD_ACCOUNT is not 16 digits, the form of Mullvad's account numbers. Nothing was registered.")
    register(account, key if replace else "")
elif replace:
    print("No account number was given, so the key .env holds stays as it is.")
elif not key:
    print("WIREGUARD_PRIVATE_KEY is empty, and no account number was given: run ./scripts/setup.sh --only vpn on a"
          " terminal, or set the key and address from Mullvad's WireGuard configuration (docs/02-install.md, section 3).")
relays()
port()
sys.exit(1 if failed else 0)
PY
