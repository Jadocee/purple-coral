#!/usr/bin/env bash
# Converges wg-easy 15.5.0 on .env, through its own API.
#
# INIT_* in stacks/access.yaml seeds wg-easy's database on the first start and
# is ignored after that, so a value changed in .env later reached nothing. This
# applies, on every run, what can change in place: the host and port peers are
# told to dial, the port wg0 listens on and the DNS server peers are given. It
# also sets three values that have no INIT_* variable, whose database defaults
# would otherwise stand: the interface's device eth0, peer keepalive 0 and the
# routing table auto.
#
# It empties wg-easy's hooks first, and sets its routing table to off, both in
# its database with wg-easy stopped, so neither needs a login. The hooks are
# seeded to masquerade peers with legacy iptables, which the Pi's kernel does
# not have: wg-quick up then fails and wg-easy exits at every start. The
# firewall masquerades peers instead (config/templates/nftables/
# gateway.nft.tmpl, gateway_nat).
#
# With the table auto, wg-quick routes every peer's Server Allowed IPs through
# wg0 for all of this host's traffic, its containers' and its peers' included,
# and a peer given 0.0.0.0/0 there takes everything bound for the internet,
# which it does not forward: git and image pulls then time out while the LAN
# still answers (add_default, in the image's wg-quick). Off adds no route at
# all. wg0's own address routes the tunnel's range, which is all its peers
# need.
#
# The tunnel's CIDR is compared, and changed only with --renumber: wg-easy then
# gives every peer a new address, which breaks every configuration imported
# before it.
#
# Idempotent: the database is read first, and when it already agrees with .env
# nothing is written and no login is needed, which is what keeps this working
# once TOTP is on. Wg-easy refuses Basic authentication for a TOTP account.
# Otherwise each value is read through the API and written only if it differs,
# unless the database shows admin's TOTP on: then it names what to set in the
# UI instead of asking. Run it before the first peer is created: a peer copies
# the default keepalive when it is made, so a later change reaches new peers
# only. After its first run, make wg-easy-totp runs it once more, then turns
# TOTP on and changes the password, leaving WG_ADMIN_PASSWORD as it is
# (docs/01-install.md, Post-install, step 3).
#
#   --check     compare only, and change nothing. What make smoke runs. It
#               also fails while an admin account that has a password has no
#               TOTP (AGENTS.md §5), while wg0 takes from a peer a source
#               wg-easy does not give it and while a route sends this host's
#               own traffic outside the tunnel into wg0
#   --check-password
#               ask wg-easy's password login, changing nothing, whether a
#               password Dozzle and Vector can read still opens admin's
#               account. make smoke runs it too (AGENTS.md §5)
#   --first-start
#               have wg-easy make its database where it has none, then empty
#               the hooks it seeded there. Hooks changed since, and all else,
#               are left as they are. The stack step runs it before it waits
#               for each unit to stay up, which wg-easy's does not while those
#               hooks stand
#   --renumber  move the tunnel to WG_SUBNET as well
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "${ROOT}" || exit 1
# shellcheck source=scripts/lib.sh
source "${ROOT}/scripts/lib.sh"
load_env "${ROOT}/.env"

MODE=converge RENUMBER=0
case "${1:-}" in
  --renumber) RENUMBER=1 ;;
  --check) MODE=check ;;
  --check-password) MODE=password ;;
  --first-start) MODE=first ;;
  "") ;;
  *) echo "Usage: $0 [--check | --check-password | --first-start | --renumber]" >&2; exit 1 ;;
esac
# Root: wg-easy's container and its volume are root's Podman's.
require_root

KEEPALIVE=25
: "${WG_ADMIN_PASSWORD:?WG_ADMIN_PASSWORD must be set in .env}"
: "${LAN_IF:?LAN_IF must be set in .env}"
: "${WG_HOST:?WG_HOST must be set in .env}"
: "${WG_PORT:?WG_PORT must be set in .env}"
: "${WG_SUBNET:?WG_SUBNET must be set in .env}"
: "${PI_LAN_IP:?PI_LAN_IP must be set in .env}"
[[ "${WG_PORT}" =~ ^[0-9]+$ ]] || { echo "WG_PORT must be a port number, not '${WG_PORT}'." >&2; exit 1; }

# Compares wg-easy's database with .env, read-only: one line per value that
# disagrees, or CLEAN. Returns 0 when it agrees, 1 when it does not, 3 when it
# does not and admin has TOTP on, so a login would be refused, 4 when it cannot
# be read, and 2 when it cannot be looked at from here, without python3. The
# volume is root's Podman's, which require_root above answers. With TOTP on,
# this read is the only way a converge can succeed. Three of the lines are worse
# than drift. A setup_step other than 0 means the wizard that creates the
# administrator for any anonymous caller is open. eth0 as the device on a Pi
# whose LAN is not eth0 means peers reach nothing. A routing table other than
# off lets one peer's Server Allowed IPs take the Pi's own traffic. Under
# --check, an admin account with a password and no TOTP is a line too, and so
# is a route that sends this host's traffic outside the tunnel into wg0.
#
# TOTP is read here, never inferred from the API: 15.5.0 answers a TOTP
# account's Basic login with the same 401 "Session failed" as a wrong password
# (server/utils/session.ts L102-108), so a refusal cannot tell the two apart.
db_check() {
  local folder live="" allowed="" shakes="" routes=""
  # Under --check, the peers wg0 holds, as WireGuard reports them: each
  # public key, and whether a preshared key is set, never the key itself, the
  # sources wg0 takes from it and when it last completed a handshake. Then
  # every IPv4 route through wg0, in every table, as the host network
  # namespace wg-easy shares holds it. A read that fails is "unread". One that
  # succeeds with nothing to list is empty.
  if [[ "${MODE}" == check ]]; then
    live="$(podman exec gw-wg-easy wg show wg0 preshared-keys 2>/dev/null |
            awk 'NF == 2 {print $1, ($2 == "(none)" ? "none" : "set")}'; exit "${PIPESTATUS[0]}")" || live="unread"
    allowed="$(podman exec gw-wg-easy wg show wg0 allowed-ips 2>/dev/null)" || allowed="unread"
    shakes="$(podman exec gw-wg-easy wg show wg0 latest-handshakes 2>/dev/null)" || shakes="unread"
    routes="$(podman exec gw-wg-easy ip -4 route show table all dev wg0 2>/dev/null)" || routes="unread"
  fi
  if ! command -v python3 >/dev/null; then echo "python3 is not installed"; return 2; fi
  # wg-easy writes its volume, so its database is opened as
  # ../tools/nofollow.py opens a container's file, through no link it put there.
  folder="$(volume_path gw_wg_easy 2>/dev/null)"
  WG_LIVE="${live}" WG_ALLOWED="${allowed}" WG_SHAKES="${shakes}" WG_ROUTES="${routes}" python3 -I -B - "${ROOT}/../tools" "${folder}" "${MODE}" "${LAN_IF}" "${WG_SUBNET}" "${WG_PORT}" "${WG_HOST}" "${PI_LAN_IP}" "${KEEPALIVE}" \
      "${DOMAIN:-<DOMAIN>}" "${WG_ADMIN_SUBNET:-}" <<'WGPY'
import base64, binascii, datetime, ipaddress, json, os, sqlite3, sys, time
tools, folder, mode, lan_if, subnet, port, host, dns, keepalive, domain, admin_subnet = sys.argv[1:12]
sys.path.insert(0, tools)
import nofollow
db = os.path.join(folder, "wg-easy.db")
try:
    con = nofollow.sqlite(folder, "wg-easy.db")
    step = con.execute("select setup_step from general_table").fetchone()[0]
    users = con.execute("select count(*) from users_table").fetchone()[0]
    dev, cidr, iport, rtable = con.execute(
        "select device, ipv4_cidr, port, routing_table from interfaces_table where name = 'wg0'").fetchone()
    uhost, uport, udns, ka = con.execute(
        "select host, port, default_dns, default_persistent_keepalive from user_configs_table where id = 'wg0'").fetchone()
    hooks = con.execute("select pre_up, post_up, pre_down, post_down from hooks_table where id = 'wg0'").fetchone()
    # Role 1 is roles.ADMIN (shared/utils/permissions.ts). TOTP is on only once
    # a code has confirmed the key: setup stores the key with totp_verified 0.
    bare = con.execute("select username, totp_key is not null from users_table"
                       " where role = 1 and enabled and password is not null and not totp_verified").fetchall()
    totp = con.execute("select totp_verified from users_table where username = 'admin'").fetchone()
    clients = con.execute("select name, ipv4_address, server_allowed_ips, enabled from clients_table").fetchall()
    keys = con.execute("select name, public_key, pre_shared_key, enabled from clients_table").fetchall()
    peers = con.execute("select name, public_key, ipv4_address, server_allowed_ips, created_at from clients_table"
                        " where enabled").fetchall()
except (sqlite3.Error, TypeError) as exc:
    print(f"could not read {db}: {exc}")
    sys.exit(4)
except OSError as exc:
    print(f"could not read {db}: {exc.strerror}")
    sys.exit(4)
# With admin's TOTP on, make reload's login is refused, so each fix is in the UI.
totp = bool(totp and totp[0])
def fix(ui):
    return f"set {ui}" if totp else "make reload applies .env"
out = []
if step != 0 or users == 0:
    out.append(f"setup is not finished (setup_step {step}, {users} users): the wizard is open, and an anonymous request to it creates the administrator")
if dev != lan_if:
    out.append(f"the interface's device is {dev}, not {lan_if}: {fix('Device in Admin > Interface, then Restart Interface there')}")
# wg-quick reads Table from wg0.conf, which wg-easy writes from this column
# (generateServerInterface). Anything but off routes peers' Server Allowed
# IPs through wg0 (wg-quick's add_route), and auto with 0.0.0.0/0 among them
# puts all of this host's internet traffic there (add_default).
if rtable != "off":
    out.append(f"wg-easy's routing table is {rtable}, not off, so wg-quick routes peers' Server Allowed IPs through wg0."
               f" With auto, a peer given 0.0.0.0/0 there takes everything this host sends to the internet:"
               " sudo ./scripts/wg-easy-config.sh sets it to off and restarts wg-easy, needing neither a login nor"
               " the internet. make reload runs it too")
if cidr != subnet:
    move = (f"put WG_SUBNET back to {cidr} in .env, or Change CIDR in Admin > Interface and Restart Interface there,"
            " which breaks every configuration imported so far") if totp else "make reload RENUMBER=1 moves every peer"
    out.append(f"the tunnel is {cidr}, but WG_SUBNET is {subnet}: lan-only, CrowdSec and the firewall follow .env, so {move}")
if str(iport) != port or str(uport) != port:
    pages = [p for p, off in (("Admin > Interface", str(iport) != port), ("Admin > Config", str(uport) != port)) if off]
    out.append(f"wg-easy listens on {iport} and hands peers {uport}, but WG_PORT is {port}: {fix('Port in ' + ' and '.join(pages))}")
if uhost != host:
    out.append(f"peers are told to dial {uhost}, but WG_HOST is {host}: {fix('Host in Admin > Config')}")
if json.loads(udns or "[]") != [dns]:
    out.append(f"peers resolve through {udns}, not [{dns}], and the split-horizon rewrite goes with it: {fix('DNS in Admin > Config')}")
if str(ka) != keepalive:
    out.append(f"new peers get keepalive {ka}, not {keepalive}: {fix('Persistent Keepalive in Admin > Config')}")
if any((h or "").strip() for h in hooks):
    out.append("wg-easy's hooks are not empty. Its seeded ones run legacy iptables, which the Pi's kernel lacks, so wg-quick up"
               " fails and wg-easy exits at each start. The firewall masquerades peers instead: make reload empties them")
if mode == "check":
    for name, begun in bare:
        state = "began TOTP and never confirmed a code, so it is off" if begun else "has no TOTP"
        how = ("sudo make wg-easy-totp turns it on and gives admin a new password, shown once (docs/01-install.md,"
               " Post-install, step 3)") if name == "admin" else (
               f"sign in at https://vpn.{domain} as {name}, open Account in the menu under its name, "
               "and Enable Two Factor Authentication with a code from an authenticator app")
        out.append(f"{name} {state}, and its password alone opens the Hooks tab, which runs shell as root on this host: {how}")
# A peer's server-side AllowedIPs are the sources wg0 accepts from it: its own
# address, and Server Allowed IPs, a site-to-site range (server/utils/
# wgHelper.ts, generateServerPeer). The firewall drops anything on wg0 from
# outside WG_SUBNET, so a range outside it carries nothing, which is noted, and
# only a range inside it is a disguise: another peer's address, an
# administrator's in WG_ADMIN_SUBNET among them, which admin-only takes as the
# credential (AGENTS.md §5).
notes = []
if mode == "check":
    wg_net = ipaddress.ip_network(subnet, strict=False)
    admin_net = ipaddress.ip_network(admin_subnet, strict=False) if admin_subnet else None
    held = []
    for name, addr, extra, enabled in clients:
        try:
            ranges = [ipaddress.ip_network(r, strict=False) for r in json.loads(extra or "[]")]
        except (TypeError, ValueError):
            out.append(f"peer {name}'s Server Allowed IPs, {extra}, cannot be read, so whose addresses it may send as is unknown")
            continue
        claims = [str(r) for r in ranges if r.version == 4 and r.overlaps(wg_net)]
        dead = [str(r) for r in ranges if not (r.version == 4 and r.overlaps(wg_net))]
        if dead:
            unrouted = ", and with the routing table off nothing is routed to them" if rtable == "off" else ""
            notes.append(f"note  peer {name}'s Server Allowed IPs {', '.join(dead)} lie outside WG_SUBNET {wg_net}. The "
                         f"firewall takes nothing else from wg0, IPv6 included{unrouted}, so the site-to-site link they "
                         f"ask for carries nothing")
        if claims:
            admins = ", WG_ADMIN_SUBNET's among them" if admin_net and any(
                ipaddress.ip_network(c).overlaps(admin_net) for c in claims) else ""
            out.append(f"peer {name} is given Server Allowed IPs {', '.join(claims)} inside WG_SUBNET {wg_net}, so it can "
                       f"send as another peer{admins}: clear them on its page at https://vpn.{domain}")
        try:
            inside = admin_net is not None and enabled and ipaddress.ip_address(addr) in admin_net
        except ValueError:
            inside = False
        if inside:
            held.append(f"{name} ({addr})")
    if admin_net is not None:
        notes.append(f"note  {len(held)} enabled peer(s) in WG_ADMIN_SUBNET {admin_net} reach chain-admin, behind "
                     f"Authentik: {', '.join(held) or 'none'}")
    # Each peer's preshared key, which WireGuard mixes into every handshake
    # (Noise IKpsk2): while it stays secret, a recording of the tunnel stays
    # unreadable once Curve25519 falls to a quantum computer. wg-easy 15.5.0
    # makes one per peer with wg genpsk and writes it into both ends
    # (generateClientConfig, generateServerPeer). One missing, malformed or
    # shared with another peer, or a peer wg0 holds that wg-easy does not
    # list, added by hand through Hooks or wg set, is a tunnel without it.
    owner = {}
    for name, public, psk, enabled in keys:
        try:
            whole = len(base64.b64decode(psk or "", validate=True)) == 32
        except (binascii.Error, ValueError):
            whole = False
        if not whole:
            out.append(f"peer {name} has no preshared key of 32 bytes, so its tunnel rests on Curve25519 alone: delete it"
                       f" and create it again at https://vpn.{domain}, which makes one, then import its new configuration")
        elif psk in owner:
            out.append(f"peers {owner[psk]} and {name} share one preshared key, so whoever holds either's configuration"
                       f" holds the other's: delete {name} and create it again at https://vpn.{domain}")
        owner.setdefault(psk, name)
    live = os.environ.get("WG_LIVE", "")
    if live == "unread":
        notes.append("note  wg0's peers were NOT read from WireGuard (podman exec gw-wg-easy wg show wg0 failed), so the"
                     " preshared keys in force are unverified")
    else:
        listed = {public for _, public, _, enabled in keys if enabled}
        for line in live.splitlines():
            public, state = line.split(" ", 1)
            if state == "none":
                out.append(f"wg0 holds peer {public[:8]}... with no preshared key, so its tunnel rests on Curve25519 alone")
            if public not in listed:
                out.append(f"wg0 holds peer {public[:8]}..., which wg-easy lists as no enabled peer: one added by hand,"
                           " through Hooks or wg set, which nothing here manages")
    # The sources wg0 takes from each peer, as WireGuard holds them: its own
    # address and its Server Allowed IPs, which generateServerPeer writes for
    # an enabled peer with DISABLE_IPV6, and nothing else. The firewall takes
    # any address in WG_SUBNET from wg0, so these alone tell one peer from
    # another, and one added since, through Hooks or wg set, outlives every
    # read of the database above. wg-easy writes wg0.conf from its database as
    # it starts, then runs wg-quick, but Restart Interface runs wg-quick again
    # on the file as it stands, a hand edit included (WireGuard.Startup and
    # Restart at 15.5.0), so the remedy is a restart of the container.
    restart = "restart wg-easy, which writes wg0 from its database as it starts: sudo ../tools/stack.sh . restart wg-easy"
    given = {}
    for name, public, addr, extra, created in peers:
        try:
            want = {ipaddress.ip_network(f"{addr}/32")} | {
                ipaddress.ip_network(r, strict=False) for r in json.loads(extra or "[]")}
        except (TypeError, ValueError):
            want = None
        given[public] = (name, want, created)
    allowed = os.environ.get("WG_ALLOWED", "")
    if allowed == "unread":
        notes.append("note  the sources wg0 takes from each peer were NOT read from WireGuard (podman exec gw-wg-easy wg"
                     " show wg0 allowed-ips failed), so one added by hand is unverified")
    else:
        held = set()
        for line in allowed.splitlines():
            public, _, nets = line.partition("\t")
            held.add(public)
            if public not in given or given[public][1] is None:
                continue
            name, want, _ = given[public]
            try:
                have = {ipaddress.ip_network(n, strict=False) for n in nets.split() if n != "(none)"}
            except ValueError:
                out.append(f"wg0's sources for peer {name}, {nets}, cannot be read, so whose addresses it may send as"
                           " is unknown")
                continue
            for r in sorted(have - want, key=str):
                inside = r.version == 4 and r.overlaps(wg_net)
                admins = ", WG_ADMIN_SUBNET's among them" if inside and admin_net and r.overlaps(admin_net) else ""
                harm = (f": an address inside WG_SUBNET {wg_net}, so {name} can send as another peer{admins}"
                        if inside else "")
                out.append(f"wg0 takes {r} from peer {name}, which wg-easy does not give it{harm}. Remove the hook or"
                           f" command that added it, in Admin > Hooks at https://vpn.{domain}, then {restart}")
            if want - have:
                notes.append(f"note  wg0 does not take {', '.join(sorted(map(str, want - have)))} from peer {name},"
                             f" which wg-easy gives it: {restart}")
        absent = sorted(name for public, (name, _, _) in given.items() if public not in held)
        if absent:
            notes.append(f"note  wg0 does not hold {len(absent)} enabled peer(s): {', '.join(absent)}. R{restart[1:]}")
    # A route through wg0 to anything outside the tunnel's own range, in any
    # table, sends this host's own traffic for it to a peer. With the routing
    # table off wg-quick adds none, and wg0's address gives the one route the
    # tunnel needs, to its own range. A table other than off, a hook or a
    # command run by hand adds the rest. The kernel's routes of type local,
    # broadcast, anycast and multicast are wg0's own address, and lead nowhere.
    routes = os.environ.get("WG_ROUTES", "")
    if routes == "unread":
        notes.append("note  wg0's routes were NOT read (podman exec gw-wg-easy ip route failed), so whether it takes"
                     " this host's own traffic is unverified")
    else:
        tunnel = ipaddress.ip_network(cidr, strict=False)
        undo = "the routing table's fix above removes it" if rtable != "off" else restart
        for line in routes.splitlines():
            words = line.split()
            if not words or words[0] in ("local", "broadcast", "anycast", "multicast"):
                continue
            table = words[words.index("table") + 1] if "table" in words[:-1] else "main"
            try:
                dest = ipaddress.ip_network("0.0.0.0/0" if words[0] == "default" else words[0], strict=False)
            except ValueError:
                out.append(f"wg0 holds a route this check cannot read, {line.strip()}, so whether it takes this host's"
                           " own traffic is unknown")
                continue
            if dest.version == 4 and dest.subnet_of(tunnel):
                continue
            out.append(f"a route sends this host's own traffic for {dest} into wg0 (table {table}), outside the"
                       f" tunnel's {tunnel}: {undo}")
    # A key a device no longer uses is one whoever holds that device, lost or
    # sold, still holds. A peer whose last handshake is older than this, or
    # that has had none since it was made this long ago, is named, for
    # disabling at https://vpn.<DOMAIN>. A note, not a failure.
    stale_days = 90
    shakes = os.environ.get("WG_SHAKES", "")
    if shakes == "unread":
        notes.append("note  the peers' last handshakes were NOT read from WireGuard (podman exec gw-wg-easy wg show wg0"
                     " latest-handshakes failed), so a peer gone unused is unverified")
    else:
        now = time.time()
        idle = []
        for line in shakes.splitlines():
            public, _, stamp = line.partition("\t")
            if public not in given or not stamp.strip().isdigit():
                continue
            name, _, created = given[public]
            if int(stamp) == 0:
                try:
                    made = datetime.datetime.strptime(str(created)[:19], "%Y-%m-%d %H:%M:%S")
                    age = now - made.replace(tzinfo=datetime.timezone.utc).timestamp()
                except ValueError:
                    age = None
                if age is None or age >= stale_days * 86400:
                    idle.append(f"{name} (none since it was made)")
            elif now - int(stamp) >= stale_days * 86400:
                idle.append(f"{name} ({int((now - int(stamp)) // 86400)} days ago)")
        if idle:
            notes.append(f"note  {len(idle)} enabled peer(s) have completed no handshake in {stale_days} days:"
                         f" {', '.join(sorted(idle))}. A key a device no longer uses still opens the tunnel for"
                         f" whoever holds that device: disable it at https://vpn.{domain}")
print("\n".join(notes + (out if out else ["CLEAN"])))
sys.exit(0 if not out else 3 if totp else 1)
WGPY
}

# Whether a password Dozzle and Vector can read still opens admin's account:
# the copy in gw-wg-easy's environment, which container inspect hands them
# through their socket proxies, and WG_ADMIN_PASSWORD, which the next reload that
# recreates the container puts there. make wg-easy-totp changes the password as
# it turns TOTP on and leaves .env alone (docs/01-install.md, Post-install
# step 3), so neither should. Each is put to the password login, never to
# Basic authentication, which answers a TOTP account as it answers a wrong
# password: 15.5.0's answers 401 to a wrong password and to a disabled
# account, and TOTP_REQUIRED or success to the right one
# (api/auth/password.post.ts, UserService.login). Its session is a sealed
# cookie, dropped here, so asking leaves nothing behind. Prints one line per
# password that opens the account or could not be asked about. Returns 0 when
# neither opens it, 1 when one does, 4 when it cannot tell.
password_check() {
  local api="${WG_EASY_API:-http://127.0.0.1:51821/api}" cenv reply code status how fix i open=0 unknown=0
  local -a labels=() pws=()
  if ! cenv="$(pm inspect -f '{{range .Config.Env}}{{println .}}{{end}}' gw-wg-easy 2>&1)"; then
    echo "could not read gw-wg-easy's environment: $(tr -s '\n' ' ' <<<"${cenv}" | sed 's/^ *//; s/ *$//')"
    return 4
  fi
  cenv="$(sed -n 's/^INIT_PASSWORD=//p' <<<"${cenv}")"
  if [[ -n "${cenv}" ]]; then
    labels+=("the password in gw-wg-easy's environment") pws+=("${cenv}")
  fi
  if [[ "${WG_ADMIN_PASSWORD}" != "${cenv}" ]]; then
    labels+=("WG_ADMIN_PASSWORD in .env") pws+=("${WG_ADMIN_PASSWORD}")
  fi
  for i in "${!pws[@]}"; do
    if ! reply="$(printf '%s' "${pws[i]}" |
        python3 -c 'import json, sys; print(json.dumps({"username": "admin", "password": sys.stdin.read(), "remember": False}))' |
        curl -sS --max-time 10 -H 'Content-Type: application/json' --data-binary @- -w '\n%{http_code}' \
          "${api}/auth/password" 2>/dev/null)"; then
      echo "wg-easy is not answering on ${api}, so whether ${labels[i]} opens admin's account is unknown"
      unknown=1
      continue
    fi
    code="${reply##*$'\n'}" reply="${reply%$'\n'*}"
    status=""
    [[ "${code}" == 200 ]] && status="$(python3 -c 'import json, sys; print(json.load(sys.stdin).get("status", ""))' <<<"${reply}" 2>/dev/null)"
    case "${code}:${status}" in
      401:*) continue ;;
      200:TOTP_REQUIRED) how="up to its code, which 15.5.0 lets a caller guess without limit"
                         fix="change the password in wg-easy's UI under Account > Password" ;;
      200:success) how="with no second factor"
                   fix="run sudo make wg-easy-totp, which changes the password as it turns TOTP on" ;;
      *) echo "wg-easy's password login answered ${code}${status:+ ${status}} for ${labels[i]}, so whether it opens admin's account is unknown"
         unknown=1
         continue ;;
    esac
    open=1
    if [[ "${labels[i]}" == WG_ADMIN_PASSWORD* ]]; then
      echo "${labels[i]} opens admin's account ${how}, and the next reload that recreates gw-wg-easy puts it in the container's environment," \
           "where Dozzle and Vector can read it: ${fix}, or set the line back to the value gw-wg-easy holds, and keep admin's password" \
           "out of .env (docs/01-install.md, Post-install, step 3)"
    else
      echo "${labels[i]}, which Dozzle and Vector can read through their socket proxies, opens admin's account ${how}: ${fix}," \
           "and leave WG_ADMIN_PASSWORD in .env as it is (docs/01-install.md, Post-install, step 3)"
    fi
  done
  [[ ${open} -eq 1 ]] && return 1
  [[ ${unknown} -eq 1 ]] && return 4
  return 0
}

if [[ "${MODE}" == check ]]; then
  db_check
  exit $?
fi
if [[ "${MODE}" == password ]]; then
  password_check
  exit $?
fi

# The hooks are emptied, and the routing table set to off, in the database with
# wg-easy stopped: while the hooks fail, wg-easy exits before its API can
# change them, and with TOTP on the API refuses this script's login. Stopping
# it runs wg-quick down on wg0.conf as it was, its PostDown first, and every
# route through wg0 goes with wg0. Starting it writes wg0.conf from the
# database, and wg-quick runs an empty hook as nothing. The database is opened
# as db_check opens it, through no link wg-easy put in its volume.
#
# wg-quick's rules for table 51820, which auto with a 0.0.0.0/0 adds, usually
# stay until the next boot. wg-quick down removes them only while wg0 keeps
# the fwmark wg-quick up gave it, and the wg syncconf wg-easy runs after every
# start and save clears it. They send nothing anywhere while the table is
# empty, and with the table off nothing fills it.
SETTLE_PY="$(cat <<'SETTLE'
import sqlite3, sys
sys.path.insert(0, sys.argv[1])
import nofollow
folder, action = sys.argv[2:4]
# The hooks wg-easy 15.5.0 seeds, as its first start leaves them with
# DISABLE_IPV6 set, and before that. An older release named wg0 in them.
IPV4 = ("iptables -t nat -A POSTROUTING -s {{ipv4Cidr}} -o {{device}} -j MASQUERADE;"
        " iptables -A INPUT -p udp -m udp --dport {{port}} -j ACCEPT;"
        " iptables -A FORWARD -i {{interface}} -j ACCEPT; iptables -A FORWARD -o {{interface}} -j ACCEPT;")
BOTH = IPV4 + " " + IPV4.replace("iptables", "ip6tables").replace("ipv4Cidr", "ipv6Cidr")
SEEDED = [["", up, "", up.replace(" -A ", " -D ")] for up in (IPV4, BOTH)]
STEP = "select setup_step from general_table"
try:
    con = nofollow.sqlite(folder, "wg-easy.db", mode="rw" if action == "settle" else "ro")
    with con:
        if action == "settle":
            con.execute("update hooks_table set pre_up = ?, post_up = ?, pre_down = ?, post_down = ? where id = ?",
                        ("", "", "", "", "wg0"))
            con.execute("update interfaces_table set routing_table = ? where name = ?", ("off", "wg0"))
        elif action == "made":
            # The last thing a first start writes of what INIT_* gives.
            sys.exit(0 if con.execute(STEP).fetchone() == (0,) else 1)
        else:
            hooks = con.execute("select pre_up, post_up, pre_down, post_down from hooks_table where id = ?",
                                ("wg0",)).fetchone()
            hooks = [(h or "").replace("wg0", "{{interface}}") for h in hooks or ()]
            table = con.execute("select routing_table from interfaces_table where name = ?", ("wg0",)).fetchone()
            print("empty" if not "".join(hooks).strip() else "changed" if hooks not in SEEDED else
                  "seeded" if con.execute(STEP).fetchone() == (0,) else "begun",
                  "".join(str(table[0] if table else "").split()) or "none")
except (OSError, sqlite3.Error) as exc:
    sys.exit("could not %s wg-easy's database in %s/wg-easy.db: %s" % (action, folder, getattr(exc, "strerror", None) or exc))
SETTLE
)"
settle() {
  local folder state hooks table
  folder="$(volume_path gw_wg_easy 2>/dev/null)"
  [[ -e "${folder}/wg-easy.db" || -L "${folder}/wg-easy.db" ]] || return 0
  state="$(python3 -I -B -c "${SETTLE_PY}" "${ROOT}/../tools" "${folder}" read)" || return 1
  read -r hooks table <<<"${state}"
  [[ "${hooks}" == empty && "${table}" == off ]] && return 0
  if [[ "${MODE}" == first && ${MADE} -eq 0 ]]; then
    [[ "${hooks}" == seeded ]] || return 0
    in_place || return 1
  fi
  systemctl stop gw-wg-easy.service || { echo "could not stop gw-wg-easy to settle its database" >&2; return 1; }
  if ! python3 -I -B -c "${SETTLE_PY}" "${ROOT}/../tools" "${folder}" settle; then
    systemctl start gw-wg-easy.service
    return 1
  fi
  systemctl start gw-wg-easy.service || { echo "could not start gw-wg-easy" >&2; return 1; }
  [[ "${hooks}" != empty ]] && echo "hooks emptied, so wg-quick runs no iptables: the firewall masquerades peers"
  [[ "${table}" != off ]] && echo "routing table set to off, was ${table}, so wg0 takes none of this host's own traffic"
  return 0
}
# Its unit where systemd reads it, which on a first install up has yet to put
# there, with every other. None is started or restarted for it. In a clean
# environment, as in restore.sh, since load_env has exported .env.
in_place() { env -i PATH="${PATH}" HOME="${HOME}" "${ROOT}/../tools/stack.sh" "${ROOT}" install; }
# wg-easy's first start on a new volume, which makes the database, gives it
# what INIT_* says and only then runs wg-quick up. Stopped sooner, it would
# give the rest at its next start and refuse the admin it had made.
# One it was still making when an earlier run was stopped is waited for too.
MADE=0
first_start() {
  local folder state _
  folder="$(volume_path gw_wg_easy)" || return 1
  if [[ -e "${folder}/wg-easy.db" || -L "${folder}/wg-easy.db" ]]; then
    state="$(python3 -I -B -c "${SETTLE_PY}" "${ROOT}/../tools" "${folder}" read 2>/dev/null)"
    [[ "${state%% *}" != @(empty|changed|seeded) ]] || return 0
  else
    MADE=1
  fi
  echo "wg-easy starts once to make its database, which can take a few minutes"
  in_place && systemctl start gw-wg-easy.service || return 1
  for _ in $(seq 1 90); do
    python3 -I -B -c "${SETTLE_PY}" "${ROOT}/../tools" "${folder}" made 2>/dev/null && return 0
    sleep 2
  done
  echo "wg-easy has not made its database in 3 minutes: sudo journalctl CONTAINER_NAME=gw-wg-easy -n 100 shows its log" >&2
  return 1
}
if [[ "${MODE}" == first ]]; then
  if ! first_start || ! settle; then
    echo "So wg-easy may not stay up: the hooks it seeds run iptables, which the Pi's kernel lacks, until sudo ./scripts/wg-easy-config.sh empties them." >&2
    exit 1
  fi
  exit 0
fi
settle || exit 1

db_rc=0
db_said="$(db_check)" || db_rc=$?
if [[ ${db_rc} -eq 0 ]]; then
  cat <<ALREADY
wg-easy's database agrees with .env, so nothing was changed through its API and
no login was needed: device ${LAN_IF}, routing table off, wg0 on ${WG_PORT}, tunnel
${WG_SUBNET}, peers dialling ${WG_HOST}:${WG_PORT} and resolving through ${PI_LAN_IP},
keepalive ${KEEPALIVE}.
ALREADY
  exit 0
fi
# A login would be refused whatever the password, and the refusal could not
# say why, so it is not attempted.
if [[ ${db_rc} -eq 3 ]]; then
  cat >&2 <<TOTP
wg-easy's database differs from .env, and admin has TOTP on, so wg-easy refuses
this script's login whatever the password. Fix each line by hand, as it says.
The UI is at https://vpn.${DOMAIN:-<DOMAIN>}:

$(sed 's/^/  /' <<<"${db_said}")

Then run this again: once the database agrees, no login is needed. A device
that imported its configuration before a change keeps the old values until it
imports again, and a new WG_HOST or WG_PORT needs its public record or router
forward moved by hand (docs/01-install.md, Changing .env after the install).
TOTP
  exit 1
fi

API="${WG_EASY_API:-http://127.0.0.1:51821/api}"
command -v curl >/dev/null || { echo "curl is required." >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 is required." >&2; exit 1; }

# The credential goes to curl on a file descriptor, never in argv, where every
# local user could read it from the process list. Quotes and backslashes are
# escaped for curl's config syntax. A generated password contains neither.
CRED="admin:${WG_ADMIN_PASSWORD//\\/\\\\}"
CRED="${CRED//\"/\\\"}"
api() {
  local method="$1" path="$2"
  shift 2
  curl -fsS -X "${method}" -H 'Content-Type: application/json' \
    --config <(printf 'user = "%s"\n' "${CRED}") \
    "$@" "${API}/${path}"
}

up=0
for _ in $(seq 1 60); do
  if curl -fsS -o /dev/null "${API}/information" 2>/dev/null; then up=1; break; fi
  sleep 2
done

# Why wg-easy is not answering, from systemd and its log. A start whose
# wg-quick up fails exits, and systemd starts it again, so its API answers for
# a second at a time and the next request finds nothing there.
gone() {
  local restarts logs
  restarts="$(systemctl show -p NRestarts --value gw-wg-easy.service 2>/dev/null)"
  case "${restarts}" in
    "" | 0 | *[!0-9]*) restarts="" ;;
    1) restarts="once" ;;
    *) restarts+=" times" ;;
  esac
  logs="$(journalctl -q -o cat -n 200 CONTAINER_NAME=gw-wg-easy 2>/dev/null)"
  echo "wg-easy is not answering on ${API}${restarts:+, and systemd has started it again ${restarts}}." >&2
  if [[ "${logs}" == *"wg-quick up"* && "${logs}" == *"Command failed"* ]]; then
    echo "Its wg-quick up fails, which a hook added in Admin > Hooks can cause. Its log says why:" >&2
  else
    echo "Its log says why:" >&2
  fi
  echo "  sudo journalctl -o cat CONTAINER_NAME=gw-wg-easy | tail -n 40" >&2
}
[[ ${up} -eq 1 ]] || { gone; exit 1; }

# field prints a string as it is and anything else as JSON, so a port, a list
# and a string each compare against the form written below.
field() { python3 -c 'import json, sys; v = json.load(sys.stdin)[sys.argv[1]]; print(v if isinstance(v, str) else json.dumps(v))' "$1"; }
with()  { python3 -c 'import json, sys; d = json.load(sys.stdin); d[sys.argv[1]] = json.loads(sys.argv[2]); print(json.dumps(d))' "$1" "$2"; }
jstr()  { python3 -c 'import json, sys; print(json.dumps(sys.argv[1]))' "$1"; }
plain() { python3 -c 'import json, sys; print(", ".join(json.loads(sys.argv[1])) or "none")' "$1"; }
DNS_JSON="$(python3 -c 'import json, sys; print(json.dumps([sys.argv[1]]))' "${PI_LAN_IP}")"

# Which account refused decides the repair, and wg-easy's log says which:
# 15.5.0 logs "Creating initial user" when INIT_* seeds the account, and "Setup
# already done" when it starts on a database that already holds one. Read from
# the journal, which holds the lines of every container of its unit, each
# restart's a new one, as long as the journal keeps them.
refused() {
  local logs init or_totp=$',\nor TOTP is on, which refuses Basic authentication'
  logs="$(journalctl -q -o cat CONTAINER_NAME=gw-wg-easy 2>&1)" || logs=""
  init="$(pm inspect -f '{{range .Config.Env}}{{println .}}{{end}}' gw-wg-easy 2>/dev/null |
          sed -n 's/^INIT_PASSWORD=//p')"
  echo "wg-easy refused the login as admin with WG_ADMIN_PASSWORD." >&2
  # Had the database shown admin's TOTP on, this run would have stopped before
  # asking.
  if [[ ${db_rc} -eq 1 ]]; then
    echo "Its database shows no TOTP for admin, so TOTP is not the cause." >&2
    or_totp=""
  fi
  # Running this again unchanged would be refused again: with TOTP on, only a
  # database read can let a run through, and this one could not read it.
  if [[ ${db_rc} -eq 2 ]]; then
    cat >&2 <<UNREAD
Its database could not be read from here: ${db_said}.
So whether it already agrees with .env is unknown, and with TOTP on a login is
always refused. Read it as root, which needs no login when it agrees:

  sudo ./scripts/wg-easy-config.sh

UNREAD
  fi
  if [[ "${logs}" == *"Creating initial user"* && "${init}" != "${WG_ADMIN_PASSWORD}" ]]; then
    cat >&2 <<'WHY'
wg-easy created the account with another password from the one .env holds
now: INIT_* is applied once, so a WG_ADMIN_PASSWORD changed after the first
start changes nothing. make validate also names any .env line the stacks'
model reads differently from this script.
WHY
  elif [[ "${logs}" == *"Creating initial user"* ]]; then
    cat >&2 <<WHY
wg-easy created the account with this password, so it has been changed since,
in the UI, with wg-easy's CLI or by make wg-easy-totp${or_totp}.
WHY
  elif [[ "${logs}" == *"Setup already done"* ]]; then
    cat >&2 <<'WHY'
wg-easy never created the account. It started on a database that already
held one, so WG_ADMIN_PASSWORD was never applied: gw_wg_easy survived from an
earlier install: the checkout's removal and the stack's down both leave it in
place. If the others survived too, CrowdSec and Postgres still hold that
install's secrets (docs/01-install.md, Reinstalling).
WHY
  else
    cat >&2 <<WHY
Its log no longer says who created the account. It predates what the journal
keeps, or WG_ADMIN_PASSWORD changed after the first start, or the password was
changed in the UI or by make wg-easy-totp${or_totp}.
WHY
  fi
  cat >&2 <<FIX

Put the account's password in .env as WG_ADMIN_PASSWORD, or set the account to
the one in .env, which also turns TOTP off:

  sudo ../tools/stack.sh . exec wg-easy cli db:admin:reset

With no peers worth keeping, starting wg-easy afresh works too:

  sudo ../tools/stack.sh . down wg-easy && sudo podman volume rm gw_wg_easy
  sudo ./scripts/host-prep.sh && sudo ../tools/stack.sh . up wg-easy

Then run sudo make wg-easy-totp, which runs this again first, then turns TOTP
on and changes the password, leaving WG_ADMIN_PASSWORD as it is
(docs/01-install.md, Post-install, step 3): sudo make smoke and the daily run
fail until it has run. Or leave the account as it is, and set what .env says
by hand:

  Admin > Config     host ${WG_HOST}, port ${WG_PORT}, DNS ${PI_LAN_IP}, keepalive ${KEEPALIVE}
  Admin > Interface  device ${LAN_IF}, port ${WG_PORT}, then Restart Interface
FIX
}

if ! iface="$(api GET admin/interface 2>/dev/null)"; then
  code="$(curl -sS -o /dev/null -w '%{http_code}' --config <(printf 'user = "%s"\n' "${CRED}") \
            "${API}/admin/interface" 2>/dev/null)" || true
  if [[ "${code}" == 401 ]]; then
    refused
  elif [[ "${code}" == 000 ]]; then
    gone
  else
    echo "wg-easy answered ${code} when asked for its interface settings." >&2
  fi
  exit 1
fi
uc="$(api GET admin/userconfig)" || { echo "could not read wg-easy's peer defaults" >&2; exit 1; }

# --- the interface: what wg0 is, and the device it names --------------------
restart=0
new="${iface}"
was_device="$(field device <<<"${iface}")"
was_listen="$(field port <<<"${iface}")"
[[ "${was_device}" != "${LAN_IF}" ]] && new="$(with device "$(jstr "${LAN_IF}")" <<<"${new}")"
[[ "${was_listen}" != "${WG_PORT}" ]] && new="$(with port "${WG_PORT}" <<<"${new}")"
if [[ "${new}" != "${iface}" ]]; then
  api POST admin/interface --data-binary @- <<<"${new}" >/dev/null ||
    { echo "could not change wg0's device or listen port" >&2; exit 1; }
  restart=1
fi
if [[ "${was_device}" != "${LAN_IF}" ]]; then
  echo "device set to ${LAN_IF}, was ${was_device}"
else
  echo "device already ${LAN_IF}"
fi
if [[ "${was_listen}" != "${WG_PORT}" ]]; then
  echo "wg0 listens on ${WG_PORT} now, was ${was_listen}"
else
  echo "wg0 already listens on ${WG_PORT}"
fi

was_cidr="$(field ipv4Cidr <<<"${iface}")"
cidr_off=0 renumbered=0
if [[ "${was_cidr}" == "${WG_SUBNET}" ]]; then
  echo "tunnel already ${WG_SUBNET}"
elif [[ ${RENUMBER} -eq 1 ]]; then
  python3 -c 'import json, sys; d = json.load(sys.stdin); print(json.dumps({"ipv4Cidr": sys.argv[1], "ipv6Cidr": d["ipv6Cidr"]}))' \
      "${WG_SUBNET}" <<<"${iface}" | api POST admin/interface/cidr --data-binary @- >/dev/null ||
    { echo "could not move the tunnel to ${WG_SUBNET}" >&2; exit 1; }
  echo "tunnel moved to ${WG_SUBNET} from ${was_cidr}, so every peer has a new address"
  restart=1 renumbered=1
else
  cidr_off=1
fi

# Saving syncs the peers and the listen port, but the interface's own address
# changes only when wg0 restarts.
if [[ ${restart} -eq 1 ]]; then
  api POST admin/interface/restart >/dev/null || { echo "could not restart wg0" >&2; exit 1; }
  echo "wg0 restarted"
fi

# --- what peers are handed: endpoint, DNS and keepalive ----------------------
was_host="$(field host <<<"${uc}")"
was_port="$(field port <<<"${uc}")"
was_dns="$(field defaultDns <<<"${uc}")"
was_ka="$(field defaultPersistentKeepalive <<<"${uc}")"
new="${uc}"
[[ "${was_host}" != "${WG_HOST}" ]] && new="$(with host "$(jstr "${WG_HOST}")" <<<"${new}")"
[[ "${was_port}" != "${WG_PORT}" ]] && new="$(with port "${WG_PORT}" <<<"${new}")"
[[ "${was_dns}" != "${DNS_JSON}" ]] && new="$(with defaultDns "${DNS_JSON}" <<<"${new}")"
[[ "${was_ka}" != "${KEEPALIVE}" ]] && new="$(with defaultPersistentKeepalive "${KEEPALIVE}" <<<"${new}")"
if [[ "${new}" != "${uc}" ]]; then
  api POST admin/userconfig --data-binary @- <<<"${new}" >/dev/null ||
    { echo "could not change what peers are handed" >&2; exit 1; }
fi
if [[ "${was_host}:${was_port}" != "${WG_HOST}:${WG_PORT}" ]]; then
  echo "peers are told to dial ${WG_HOST}:${WG_PORT} now, was ${was_host}:${was_port}"
else
  echo "peers already dial ${WG_HOST}:${WG_PORT}"
fi
if [[ "${was_dns}" != "${DNS_JSON}" ]]; then
  echo "peers resolve through ${PI_LAN_IP} now, was $(plain "${was_dns}")"
else
  echo "peers already resolve through ${PI_LAN_IP}"
fi
if [[ "${was_ka}" != "${KEEPALIVE}" ]]; then
  echo "default persistent keepalive set to ${KEEPALIVE}, was ${was_ka}"
else
  echo "default persistent keepalive already ${KEEPALIVE}"
fi

# --- what the change leaves behind on the devices ----------------------------
# A configuration is generated when it is downloaded, so wg-easy hands out the
# new values from now on. What each device imported earlier stays as it was.
peers="$(api GET client 2>/dev/null | python3 -c '
import json, sys
want = json.loads(sys.argv[1])
try:
    clients = json.load(sys.stdin)
except ValueError:
    sys.exit(0)
for c in clients:
    own = c.get("dns")
    note = "" if own in (None, want) else "  (its own DNS, %s, overrides the default)" % (", ".join(own) or "none")
    print("  %s%s" % (c.get("name", "?"), note))
' "${DNS_JSON}")"
notes=()
if [[ ${renumbered} -eq 1 ]]; then
  notes+=("Each has a new address in ${WG_SUBNET}, so none of them can use the tunnel until it is imported again.")
elif [[ "${was_listen}" != "${WG_PORT}" ]]; then
  notes+=("wg0 no longer listens on ${was_listen}, so none of them connects until it is imported again.")
else
  [[ "${was_host}" != "${WG_HOST}" ]] &&
    notes+=("Until then they dial ${was_host}, and connect only while that name resolves publicly to this WAN address.")
  [[ "${was_port}" != "${WG_PORT}" ]] && notes+=("Until then they dial port ${was_port}.")
fi
[[ "${was_dns}" != "${DNS_JSON}" ]] && notes+=("Until then they resolve through $(plain "${was_dns}").")
if [[ ${#notes[@]} -gt 0 && -n "${peers}" ]]; then
  echo
  echo "Every device below imported its configuration before this change and still"
  echo "holds the old values. Import each again: download it, or scan its QR code,"
  echo "at https://vpn.${DOMAIN:-<DOMAIN>}, and remove the old tunnel on the device:"
  printf '%s\n' "${peers}"
  printf '%s\n' "${notes[@]}"
fi
if [[ "${was_host}" != "${WG_HOST}" ]]; then
  echo
  echo "${WG_HOST} must resolve publicly to this WAN address, DNS-only. make smoke checks it."
fi
if [[ "${was_listen}" != "${WG_PORT}" ]]; then
  echo
  echo "The router must forward UDP ${WG_PORT} to ${PI_LAN_IP} now, and no longer ${was_listen}"
  echo "(docs/05-router.md, section 3). The firewall step opens ${WG_PORT} on this Pi."
fi

if [[ ${cidr_off} -eq 1 ]]; then
  cat >&2 <<CIDR

The tunnel is ${was_cidr}, but WG_SUBNET is ${WG_SUBNET}. lan-only, CrowdSec and
the firewall follow .env, so peers arriving from ${was_cidr} are refused. Either
put WG_SUBNET back to ${was_cidr} in .env, or give every peer a new address in
${WG_SUBNET}, which breaks every configuration imported so far:

  make reload RENUMBER=1
CIDR
  exit 1
fi

# The login above worked, and wg-easy refuses one from a TOTP account, so admin
# has none (server/utils/session.ts L102-108). wg-easy-totp.sh, which runs this
# first, turns it on next and needs no note.
if [[ "${WG_EASY_TOTP_NEXT:-}" != 1 ]]; then
  cat <<'NOTOTP'

admin has no TOTP, which is why this login worked. make wg-easy-totp turns it
on and gives admin a new password, shown once (docs/01-install.md,
Post-install, step 3): sudo make smoke and the daily run fail until it is done.
NOTOTP
fi
