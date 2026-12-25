# Networking, VPN and the DMZ

## WireGuard in and out: reachability

**wg-easy runs in the host network namespace** (`network_mode: host`). On a
bridge, peer traffic would be masqueraded on its way out of the container.
Requests reaching Traefik would then come from its `gw_edge` address
(`172.28.0.x`) rather than `10.8.0.x`. The `lan-only` middleware and CrowdSec's
`clientTrustedIPs` both list `${WG_SUBNET}`, so VPN clients would be **denied**
the internal routes, and CrowdSec could not tell one peer from another. Host
networking puts `wg0` in the host namespace, so netavark's DNAT into Traefik's
bridge keeps the peer address end to end.

So the UI is routed by the file provider to `http://<PI_LAN_IP>:51821` rather
than by container labels, and port 51821 is reachable on the Pi's LAN interface
directly. `gateway.nft` admits it from `@trusted_admin`, and from `gw_edge` to
`<PI_LAN_IP>`, where Traefik's route and Uptime Kuma's monitor ask it. Every
other bridge is refused, though not every other `gw_edge` container, which is
why the admin account must have TOTP on (docs/decisions.md, wg-easy's admin
account has its TOTP on). The raw port serves the page but cannot hold a login.
The session cookie is `Secure`, as it must be for the `https://vpn.<domain>`
route through `chain-recovery`, which answers the LAN alone. A browser discards
it over plain HTTP. When Traefik itself is the thing that is down, the recovery
paths are an SSH tunnel to `http://localhost:51821`, which browsers generally
treat as a secure context, or the container's own CLI:
`sudo podman exec -it gw-wg-easy cli clients:list`.

```mermaid
flowchart LR
  PEER(["a roaming peer<br/>that imported a .conf"]) ==>|"udp ${WG_PORT} to ${WG_HOST}"| WG0
  HOME(["a device that stays at home<br/>and never imports one"]) ==>|"ordinary LAN traffic"| EDGE

  subgraph PI["Raspberry Pi 4"]
    direction TB
    WG0["wg0, 10.8.0.1, in the host netns.<br/>An inbound server: nothing here dials out,<br/>so no LAN-originated packet ever enters it"]
    EDGE["published ports on ${PI_LAN_IP},<br/>and DNS on ${DNS_VIP} while this Pi holds it"]
    TFK["Traefik: each chain judges a peer<br/>by its own 10.8.0.x address"]
    AGD["AdGuard Home"]
    SNAT["gateway_nat masquerade<br/>out of ${LAN_IF}"]
  end

  WG0 --> TFK
  EDGE --> TFK
  WG0 --> AGD
  EDGE --> AGD
  WG0 -->|"public addresses alone"| SNAT
  SNAT -->|"source becomes ${PI_LAN_IP}"| NET(["the internet"])
  WG0 -.->|"dropped in forward"| HOMEX(["LAN hosts, Proxmox, the VMs, the router,<br/>DMZ hosts, Squid, another peer"])
```

Both devices reach Traefik and AdGuard, and each chain judges a peer by its own
address, which the tunnel keeps as far as Traefik. `lan-only` lists
`${LAN_SUBNET}` and `${WG_SUBNET}` alike, which is how the television gets
Jellyfin and how a peer gets it too. `home-only` lists the LAN alone, and
`admin-only` no peer outside `WG_ADMIN_SUBNET`. **What the peer gains is not
access but a configuration that travels with it.** An allowed-IPs default of
`0.0.0.0/0` and a DNS default of `${PI_LAN_IP}` (seeded once from
`INIT_ALLOWED_IPS` and `INIT_DNS`, then held in wg-easy's Admin → Config) are
written into the `.conf` wg-easy generates, so the full tunnel and the
split-horizon resolver follow the device out of the house. Neither is *enforced*
(a peer owns its own `.conf` and can edit it), but the default is delivered,
which is more than a LAN client gets. The peer's resolver is the Pi's own
address rather than `${DNS_VIP}`, so it does not fail over to the standby. The
tunnel ends on the Pi, so the standby could help a peer only while the Pi is up
with its AdGuard down, and that is not worth re-issuing every peer's
configuration for (docs/07-standby.md §1).

What the at-home device gains from WireGuard is nothing at all. It already
reaches everything a peer reaches, and more, by being on the LAN.

### What a WireGuard peer reaches

A peer is a device away from home, and its key is a credential with no second
factor: a phone lost unlocked, or a laptop copied, carries it. So a peer gets
what the DMZ gets: the resolver, the routes through Traefik and the internet
through the full tunnel, with nothing at home directly. `gateway.nft` grants
that much by interface, and `make validate` walks every other address and port
from `wg0` and fails a rule that admits one (docs/decisions.md, A WireGuard peer
reaches AdGuard, Traefik and the internet alone).

| Target | Works | Why |
|---|---|---|
| Traefik's routes | yes, chain by chain | a published port, DNAT'd with the peer's own address kept: `chain-internal`, `chain-internal-sameorigin`, `chain-household`, `chain-household-sameorigin`, `chain-personal`, `chain-personal-map`, `chain-identity`, `chain-identity-admin` and `chain-authenticated` admit it, `chain-admin`, `chain-admin-sameorigin` and `chain-status` only from `WG_ADMIN_SUBNET`, `chain-recovery`, `chain-proxmox-host` and `chain-personal-vm` never |
| AdGuard at `${PI_LAN_IP}:53` | yes | a published port, so the split-horizon rewrite and the blocklists follow the device |
| The internet | yes | the full tunnel, masqueraded to `${PI_LAN_IP}` |
| The recovery tools: Traefik's dashboard, AdGuard's UI, wg-easy's | **no**, 403 | `chain-recovery` is `home-only`: they ask for no second factor, so that they work while Authentik is down, and a key alone must not open them |
| Squid | **no** | not a port a peer is offered: it sits on `gw_edge` beside wg-easy's login, and caches for the VMs |
| The Pi's sshd and wg-easy's API on 51821 | **no** | `trusted_admin` is the LAN or `${ADMIN_SUBNET}`, never a peer |
| Proxmox, the VMs, the router, the standby, any other LAN device | **no** | `forward` drops `wg0` to every private address. The firewall masquerades a peer to `${PI_LAN_IP}`, the address the VMs and Proxmox admit, so what a peer reached there it would reach as the Pi |
| DMZ hosts | **no** | nothing admits `wg0` into `${DMZ_IF}` |
| Another peer | **no** | nothing opens a connection into `wg0`. Replies are established |

Nothing on `wg0` may send as an address outside `${WG_SUBNET}` either:
`gateway.nft` drops it first, in `input` and `forward` alike, because a peer
given more than its own address in wg-easy, a site-to-site range, could
otherwise pose as `${ADMIN_SUBNET}` to sshd and to `admin-only`. Inside
`${WG_SUBNET}` the same range would pose as another peer, so `make smoke` reads
every peer's Server Allowed IPs from wg-easy's database and fails one that
reaches into it.

Only WireGuard tells one peer from another. The firewall takes any address in
`${WG_SUBNET}` from `wg0`, so a peer can send as another exactly when WireGuard
takes that address from it, which is when the peer's allowed IPs on `wg0` name
it. wg-easy writes them from its database: its own address and its Server
Allowed IPs. A hook or a `wg set` run by hand widens them past that. So
`make smoke` also asks `wg0` itself (`wg show wg0 allowed-ips`) and fails any
source wg-easy does not give the peer. The remedy is to remove what added it and
restart wg-easy, `sudo ../tools/stack.sh . restart wg-easy`, which writes `wg0`
from its database as it starts. Its Restart Interface button runs `wg-quick`
again on the file as it stands, a hand edit included.

IPv6 on `wg0` is dropped whole, in `input` and `forward`, ahead of every grant.
wg-easy runs with `DISABLE_IPV6` and gives no peer an IPv6 address, and the
rules above hold a source to account for IPv4 alone: the accept to the internet
names no family, and the private ranges dropped before it are IPv4's. Were the
Pi ever to route IPv6, as netavark would for a network with IPv6, a peer given
an IPv6 range by hand would otherwise pass that accept to the LAN.
`make validate` reads the drop as written in both chains, above every accept and
jump, since its walk sends IPv4 alone.

### Administering from away

The household's routes need nothing more. An administrator's own device can be
given more, and only that: set `WG_ADMIN_SUBNET` in `.env` to a range in the
upper half of `${WG_SUBNET}`, such as `10.8.0.248/29`, give the device an
address inside it on its page in wg-easy, and import its configuration again.
`admin-only` then lists that range beside `${ADMIN_SUBNET}`, so the device
reaches `chain-admin`, where Authentik still asks for the password, the second
factor and `gateway-admins`. Nothing else changes for it: no shell, no
recovery tool, nothing at home directly. wg-easy gives each new peer the
lowest free address from `.2` up (`server/utils/ip.ts`,
`nextIPFromUsedAddresses`), so an ordinary peer lands below the range, and
`make smoke` names every enabled peer inside it. A renumber,
`make reload RENUMBER=1`, re-addresses every peer from the bottom the same way,
the administrator's among them, so its address is set again afterwards.

The recovery tools and a shell stay at home deliberately. Each is a way back
when something else is broken: Traefik's dashboard, AdGuard's UI and wg-easy's
ask for no second factor so that they work while Authentik is down, and sshd
and wg-easy's API are root on this Pi. From away the way in is
`chain-admin`, whose Proxmox route opens the console of the host and of every
VM, behind Authentik and Proxmox's own login.

## WireGuard configuration

- **In**: peers created in `https://vpn.<domain>`, from home, reach the routes
  through Traefik and AdGuard over 10.8.0.0/24, and the internet. Nothing at
  home directly.
- **Out**: allowed IPs `0.0.0.0/0` gives a full tunnel. Roaming clients egress
  via the home connection with DNS pointing at AdGuard, so filtering and split
  DNS follow the device. Both defaults are seeded on wg-easy's first start from
  `INIT_ALLOWED_IPS` and `INIT_DNS` and live in its database afterwards. That is
  a peer's Allowed IPs. Its Server Allowed IPs stay empty: `0.0.0.0/0` there
  makes no full tunnel, and `make smoke` fails it.
- For split tunnel, set the allowed IPs to `${PI_LAN_IP}/32`, the one address at
  home a peer reaches, in Admin → Config (new peers) or on the peer itself,
  not in `.env`, which wg-easy 15 reads once. The internet then leaves from
  wherever the device is.
- Site-to-site is not supported: the firewall takes nothing from `wg0` but
  `${WG_SUBNET}`'s own addresses, and wg-easy's routing table is `off`, so
  nothing is routed to a peer's Server Allowed IPs. Outside `${WG_SUBNET}` they
  carry nothing, which `make smoke` notes. Inside it they are a disguise, which
  it fails. Under any other table, wg-quick routes the Pi's own traffic for them
  into `wg0`, all of it for `0.0.0.0/0`, and `make smoke` fails the table and
  each such route (docs/decisions.md, wg-easy's routing table is off).
- A key a device no longer uses still opens the tunnel for whoever holds the
  device, lost, sold or forgotten in a drawer. `make smoke` names every enabled
  peer with no handshake in 90 days, and one made 90 days ago that has never
  completed one, for disabling in wg-easy. It is a note, not a failure, since a
  device kept for travel may sit unused that long.

## The endpoint from away

A peer away from home dials `${WG_HOST}` on UDP `${WG_PORT}`. Three things
carry it to the Pi, and every check inside the house passes without any of
them:

1. `${WG_HOST}`, in a public zone of its own, resolves to the household's
   **WAN address**: the public IPv4 address the internet sees every device at
   home come from.
2. That address is the router's own, so what is sent to it reaches the router,
   not a NAT of the ISP's in front of it.
3. The router forwards UDP `${WG_PORT}` to `${PI_LAN_IP}` and nothing else
   ([05-router.md](05-router.md) §3).

`make wan` on the Pi checks the first two and prints what the record and the
forward must hold. It changes nothing, needs no root and runs before setup as
well as after, reading `.env` where it exists:

```bash
make wan                            # the WAN address, the path out and WG_HOST's record
make wan ROUTER_WAN=203.0.113.7     # the same, held against the router's own WAN address
```

### Finding the WAN address

Any of these, which should agree:

- `make wan` asks four services outside, Cloudflare's trace among them, and
  prints the address most of them saw.
- From any device at home with its own VPN off, `curl -4 https://api.ipify.org`
  or any "what is my IP" page.
- The router's status page, which shows the IPv4 address on its WAN port. This
  one is the router's view, not the internet's, and the next section turns on
  whether the two match.

An IPv6 address is not the one: nothing in the estate answers over IPv6
([05-router.md](05-router.md) §1, "IPv6: off on the LAN"), so `${WG_HOST}` has
an A record and no AAAA.

### Whether a forward can reach the Pi

A forward on the router works only while the router itself holds the WAN
address. `make wan ROUTER_WAN=<the router's WAN address>` settles it:

| The router's WAN address | What it means | What to do |
|---|---|---|
| the WAN address | the router holds the public address | forward the port, and nothing else is needed |
| in `100.64.0.0/10`, 100.64.x.x to 100.127.x.x | carrier-grade NAT: the ISP shares one public address among many customers, and nothing unasked passes it | ask the ISP for a public IPv4 address. Many give one on request, some for a fee |
| private: `10.x.x.x`, `172.16.x.x` to `172.31.x.x` or `192.168.x.x` | double NAT: another router, usually the ISP's modem, stands in front of this one | put that device in bridge mode, so this router holds the WAN address. Failing that, forward UDP `${WG_PORT}` on it to this router's WAN address too |
| another public address | the ISP translates it again | ask the ISP for a public IPv4 address that is the router's own |

Without `ROUTER_WAN` it follows the first three hops towards `1.1.1.1`. A hop in
`100.64.0.0/10` after the router is carrier-grade NAT, and fails. A private hop
there is a second router or the ISP's own network, and is a note. The path is a
hint, while the router's own WAN address is the answer. A connection with no
public IPv4 address cannot hold the endpoint, and the estate has no relay to
stand in for one.

### Static or not

An address the ISP's plan does not call static is dynamic, however long it has
stayed the same. A static one needs the record made once. A dynamic one leaves
it stale at the next change, which only a peer away from home notices, so let
the optional DDNS updater keep it (docs/01-install.md, Post-install, step 6).
Its first cycle makes the record, DNS only, and the next section is then done.

### The record

In Cloudflare, in the zone that holds `${WG_HOST}`, which is not the zone that
holds `${DOMAIN}`:

1. **DNS**, then **Records**, then **Add record**.
2. **Type** A. **Name** `${WG_HOST}`'s label within that zone: `wg` for
   `wg.example.net` in the zone `example.net`. **IPv4 address** the WAN
   address. **Proxy status** off, so it reads **DNS only** and the cloud is
   grey. **TTL** Auto.
3. Save, and delete any AAAA record of the same name.

Proxied is the dashboard's default, and a proxied record breaks WireGuard
entirely: UDP cannot pass Cloudflare's proxy. Another DNS host takes the same
A record and has no proxy to turn off. Then `make wan` again, which asks
`1.1.1.1` as a peer away from home would, and should print
`OK    ${WG_HOST} resolves to <the WAN address>`. The record name goes into
`.env` as `WG_HOST`, asked for by setup's env step.

### The first peer, and a test from outside

Post-install steps 2 and 3 come first: the forward, and wg-easy's keepalive,
which a peer copies when it is made (docs/01-install.md).

1. From home, at `https://vpn.${DOMAIN}`, make a client named after the device.
2. On the phone, install the WireGuard app and import the client by its QR
   code.
3. Turn Wi-Fi off, so the phone is on mobile data, then turn the tunnel on.
4. On the Pi, `sudo podman exec gw-wg-easy wg show wg0 latest-handshakes`
   shows that client's key with a time seconds old. wg-easy's page for the
   client shows it connected as well.
5. On the phone, `https://status.${DOMAIN}` opens. The "From outside" checks in
   [05-router.md](05-router.md) §9 go further.

A test over the home Wi-Fi proves nothing. The phone then dials the WAN address
from inside, which only works through the router's NAT loopback
(docs/01-install.md, "`WG_HOST` is in the public zone").

### Connecting by itself away from home

A peer's tunnel is full, `0.0.0.0/0`, and resolves through `${PI_LAN_IP}`, so
away from home all a phone does passes through the Pi, the household's own
names among them: ntfy's alerts, Jellyfin and the rest. So each phone turns
its tunnel on by itself on any network but the home Wi-Fi, and off again at
home, where it would dial the WAN address from inside, which works only
through the router's NAT loopback.

**iPhone and iPad.** The WireGuard app does this itself, by On-Demand:

1. In the app, select the tunnel, then **Edit**.
2. Under **On-Demand Activation**, turn on **Cellular** and **Wi-Fi**.
3. Under Wi-Fi, choose **Except these SSIDs** and add the name of each home
   Wi-Fi the household's own devices join. Leave out the guests' and the
   IoT network's, which do not reach the LAN.
4. Save, and allow the VPN configuration when iOS asks.

The tunnel then comes up on mobile data and on any other Wi-Fi, and goes down
on the home Wi-Fi. Turning the tunnel off in the app turns On-Demand off with
it, so turn it back on there rather than leave it off.

**Android.** WireGuard's own app has no rule by network, so use one of these:

- **WG Tunnel**, an open-source WireGuard client on F-Droid and Google Play,
  which imports the same QR code. Its auto-tunnel brings the tunnel up on mobile
  data and on any Wi-Fi not marked trusted: turn both on and mark each home
  Wi-Fi's name trusted, as on the iPhone. Then start the auto-tunnel. Android
  tells an app a Wi-Fi's name only with the location permission and location
  turned on, so it asks for both.
- **Android's Always-on VPN**, under **Settings**, **Network and internet**,
  **VPN**, the app's gear, with WireGuard's own app. It keeps the tunnel up
  everywhere, home included, where it then depends on the router's NAT
  loopback (docs/01-install.md, "`WG_HOST` is in the public zone"). Use it
  only where that works, and leave **Block connections without VPN** off, or
  the phone loses the internet whenever the Pi is down.

**Check it.** On mobile data the app shows the tunnel up within seconds, and
`https://ntfy.${DOMAIN}` opens. On the home Wi-Fi it shows the tunnel down,
and the same page opens from the LAN.

### When a peer away from home does not connect

| What shows | Cause | The fix |
|---|---|---|
| `make wan`: `${WG_HOST}` has no A record, or resolves elsewhere | the record is missing or stale | make it, or turn the DDNS updater on |
| `make wan`: `${WG_HOST}` resolves to a Cloudflare address | the record is proxied | set it DNS only |
| `make wan` fails carrier-grade or double NAT | the router does not hold the WAN address | as the table above says |
| `make wan` passes, and no handshake comes | nothing reaches the Pi, or something refuses it there | run `sudo tcpdump -ni ${LAN_IF} udp port ${WG_PORT}` on the Pi while the phone connects. Nothing at all is the forward, missing or to the wrong address or port, or a network that blocks UDP. Packets with no handshake are the geoblock refusing that network's country ([03-security.md](03-security.md#geoblocking-wireguard)) or a client deleted in wg-easy |
| a handshake, and no page opens | the tunnel works and what is behind it does not | [failure-modes.md](failure-modes.md), the WireGuard rows |

## Exposure model

Nothing is public but WireGuard. The router forwards `${WG_PORT}/udp` alone,
so from the internet there is one service, and it answers nothing to a packet
it cannot authenticate. Every other route answers the LAN, and most of them
WireGuard peers too, and every router refuses the internet by itself as well,
so a forward put back on the router by mistake publishes nothing: each chain
carries an allowlist, and `gateway.nft` drops a caller from outside the LAN on
its way to Traefik.

| Chain | Reachable from | For |
|---|---|---|
| `chain-recovery` | the LAN alone (`home-only`), and not the VMs, which `recovery-refused` answers 418 | the recovery tools, which must work while Authentik is down |
| `chain-internal` | LAN and WireGuard (`lan-only`) | Seerr, ntfy, the DMZ website |
| `chain-internal-sameorigin` | as `chain-internal` | Jellyfin, whose sign-in frames its own page |
| `chain-authenticated` | LAN and WireGuard, after Authentik | the DMZ API |
| `chain-identity` | LAN and WireGuard | Authentik itself |
| `chain-identity-admin` | LAN and WireGuard | Authentik's admin interface's page, without Apple's script |
| `chain-admin` | `${ADMIN_SUBNET}` and the peers in `WG_ADMIN_SUBNET`, after Authentik | every administrative surface |
| `chain-admin-sameorigin` | as `chain-admin` | the Omada controller, whose report export frames its own page |
| `chain-status` | as `chain-admin` | Uptime Kuma, its fonts from Kuma alone |
| `chain-household` | LAN and WireGuard (`lan-only`), after Authentik | Homarr, the household's dashboard, which a rate limit would break, with the apps VM's utilities. Anyone who can sign in |
| `chain-household-sameorigin` | as `chain-household` | IT-Tools, whose page frames itself |
| `chain-personal` | LAN and WireGuard (`lan-only`), after Authentik, for the group `personal` alone | the personal VM's apps: the couple's finances, bookmarks and contacts |
| `chain-personal-map` | as `chain-personal` | Dawarich's pages, where the couple have been, which draw their map from two other sites and may ask no more of them |
| `chain-proxmox-host` | `${PROXMOX_HOST}` alone, within `lan-only` | the Proxmox host's question before it sleeps through the quiet hours |
| `chain-personal-vm` | `${VM_PERSONAL_HOST}` alone, within `lan-only` | Ollama on the media VM, the model the personal VM's Inbox Zero reads mail with |

Names follow the same line. `${DOMAIN}` is a private zone: AdGuard answers
every name in it with `${PI_LAN_IP}`, and publicly it holds no address records
at all, so a device off the tunnel cannot even learn that a name exists. The
one public record is `${WG_HOST}`, in a zone of its own.

`chain-identity` applies to exactly two routes, `auth.${DOMAIN}` and the
`/outpost.goauthentik.io/` prefix on every protected host, where the sign-in
callback and sign-out land. `chain-identity-admin`, the same with a policy that
leaves out Apple's script, applies to one, the admin interface's page,
`/if/admin/` on `auth.${DOMAIN}`. Using either anywhere else fails validation.
Naming the exception is the point: those two routers once carried no chain at
all, which is how a rule gets broken without anyone deciding to break it.

Among internal-only surfaces there is a further split, and it exists to avoid a
circular dependency:

| Surface | Chain | Reason |
|---|---|---|
| Traefik dashboard, AdGuard, wg-easy | `chain-recovery` | recovery tools: must work when Authentik is down, so they ask for no second factor and answer the LAN alone, the VMs refused |
| Dozzle | `chain-admin` | logs expose paths, hosts and occasionally tokens |
| Uptime Kuma | `chain-status`: `chain-admin`'s, with a policy taking fonts from Kuma alone | it maps every host, port and job. It can also be made to probe any address. It need not be reachable while Authentik is down, because its alerts go out through `ALERT_URL` regardless. Kuma serves its page's flag font itself, from the image built here (`images/uptime-kuma`). The policy refuses one from anywhere else (AGENTS.md §4) |
| Homepage, the admin dashboard | `chain-admin` | it lists every admin tool and the address behind each, and the Pi's own load. It holds no credential, so it is a map, not a key |
| Proxmox, \*arr stack, the Omada controller, application UIs | `chain-admin`, the controller on `chain-admin-sameorigin`, the same chain framed by its own origin | `${ADMIN_SUBNET}` or `WG_ADMIN_SUBNET` **and** Authentik |
| Homarr, the household's dashboard | `chain-household` | every LAN device and peer **and** Authentik, with no rate limit, which a board's first load exceeds (AGENTS.md §4) |
| The apps VM's utilities: SearXNG, BentoPDF, IT-Tools, CyberChef, PrivateBin, ConvertX, changedetection.io | `chain-household`, IT-Tools on `chain-household-sameorigin`, the same chain framed by its own origin | the household's, so anyone who can sign in. Most have no sign-in of their own, so forward auth keeps them from every appliance on the LAN |
| The personal VM's apps: Actual Budget, Ghostfolio, Wallos, linkding, openGym, Inbox Zero, Nametag, openNutrition, Dawarich | `chain-personal`, Dawarich's pages on `chain-personal-map`, the same chain with a policy of what they may load. On `chain-internal`, openNutrition's pairing redeem and summary for openGym's web app, and what the couple's phones ask of Dawarich | every LAN device and peer **and** Authentik, but each application bound to `personal` alone, which an invitation never grants. Those that sign in through Authentik themselves have clients bound the same way, and openNutrition keeps accounts of its own behind forward auth. Its two routes for openGym's web app take openNutrition's own code or token alone, and Dawarich's for a phone take that account's key alone, both from the LAN and peers |

`chain-admin` is forward auth **and** a narrower source range: it uses
`admin-only` (`${ADMIN_SUBNET}` plus `WG_ADMIN_SUBNET`, the administrators' own
peers, or `${ADMIN_SUBNET}` alone while that is empty) where `chain-internal`
uses `lan-only`. The whole LAN includes every consumer appliance in the house,
and the administrative surfaces do not have to accept it. The recovery tools on
`chain-recovery` do accept it, for the reason above, but no peer at all, since
with no Authentik in front a WireGuard key would be all they asked for. Nor do
they accept the VMs, which run what answers the internet, the media VM's
download clients above all, and need none of the tools. So `recovery-refused`
takes every request a VM sends to the tools' three hosts, by the connection's
own address, ahead of the tools' own routers. Putting the \*arr stack behind it
matters: those panels hold indexer credentials, API keys and a file manager
pointed at your storage, and network position alone is a weak claim once any
device on the LAN is compromised. Putting AdGuard behind it would mean that a
DNS outage prevents you resolving `auth.${DOMAIN}` to log in and fix the DNS
outage.

The DMZ still matters with nothing published: it keeps its hosts, which run code
of their own, away from the LAN. It does not face the internet. Publishing
anything again reverses a recorded decision (docs/decisions.md, Nothing is
public but WireGuard). It is not a chain to pick.

### What LAN membership grants

The tables above say what a chain reaches. They do not say who is on the LAN,
and eight rendered enumerations treat that as a credential:

| Where | What membership grants |
|---|---|
| `gateway.nft` `trusted_admin` | sshd on 22, wg-easy's UI on 51821: `${ADMIN_SUBNET}` alone of the LAN with `TRUSTED_ADMIN_NARROW=1`, and never a VM `.env` names or the standby, which `input` drops above it |
| `gateway.nft` `lan_nets` | every port on every DMZ host, and Traefik on 80 and 443, forwarded: no DMZ host to a VM `.env` names, and neither to the standby |
| `lan-only` | every `chain-internal`, `chain-internal-sameorigin`, `chain-household`, `chain-household-sameorigin`, `chain-personal`, `chain-personal-map`, `chain-identity`, `chain-identity-admin` and `chain-authenticated` route: Jellyfin among them, and to WireGuard peers as well. On `chain-personal` and `chain-personal-map` only with an account in `personal` too. `chain-proxmox-host` and `chain-personal-vm` admit one address of it each |
| `home-only` | the recovery tools on `chain-recovery`, which ask for no second factor: to the LAN alone, though `recovery-refused` answers every VM `.env` names there with Traefik's own 418 |
| `admin-only` | every `chain-admin` and `chain-status` route: keyed on `${ADMIN_SUBNET}` and `WG_ADMIN_SUBNET`, so LAN membership alone does not buy it |
| CrowdSec whitelist and its allowlist `gateway` | its detections never produce a decision against the address, and the LAPI allowlist holding the same ranges refuses one added by hand and drops one pulled from the community blocklist or sent by a console, so the host bouncer has none to enforce (`make ban` refuses one first) |
| `clientTrustedIPs` | the CrowdSec plugin skips the source entirely: the IP bouncer **and** the AppSec WAF |
| Squid `http_access allow lan` | the forward proxy is offered |

Nothing in this repository *decides* membership (the router's DHCP does that),
but `make inventory` records it:

```bash
make inventory-baseline    # once, when the set is known-good
make inventory             # who is here, what it grants them, what is new since
```

It reports every address the Pi can see (AdGuard's persistent clients,
auto-clients and query stats, its own neighbour table and wg0's peers). For each
it gives the grants above that the address actually holds. Those grants are read
out of the templates, as `render.sh` renders them, on every run rather than
restated in the script, so widening `lan-only`, by a variable or a literal
range, shows up in the next report instead of silently making the tool wrong.
From the nftables ruleset it reads every rule that admits by source (an accept
naming one, or a drop of every source outside one that matches more than the
interface, as the LAN's gate on Traefik does), so a new one is reported without
a change to the script. A grant it cannot read as address ranges fails the run
rather than printing less than the truth. The baseline is refused while any
source did not answer, because the next run that reaches it would report
everything it sees as new. `make inventory-baseline FORCE=1` records it anyway.

Two limits, both structural. The Pi is not the LAN's default gateway, so every
source is a device *volunteering* something: a device that never queries
AdGuard and never addresses the Pi is absent from the inventory and present on
the LAN, holding everything in the table above. And because the router serves
DHCP, a renewed lease reads as one arrival plus one departure, which is why
the address reservations in [05-router.md](05-router.md) §1 are what make the
"what is new" half worth reading, and why this is deliberately not wired to
`ALERT_URL`.

A television, a bridged access point and a shared Wi-Fi passphrase all add to
that set, and `make validate` passes identically either way. There is no guest
access, so the passphrase is the household's alone and is rotated if it is ever
shared (docs/decisions.md, No guest access). So does the standby resolver at
`${STANDBY_LAN_IP}`, an always-on member while failover is on. `standby.nft`,
loaded then, drops its traffic to sshd and wg-easy's UI above the
`trusted_admin` accepts. It also drops its traffic to everything Traefik
publishes, so the `lan-only` and `clientTrustedIPs` rows reach nothing for it.
Without that drop it would reach wg-easy's login through `vpn.${DOMAIN}` all the
same. The standby's own firewall confines its containers' egress to the
internet, so a compromised AdGuard or Unbound there cannot use the rest of the
table. The host itself still holds the CrowdSec whitelist and Squid rows. It
also keeps the `lan_nets` row's reach into every DMZ host, which nothing drops
for it. Note also what is not in the Pi's path at all: a LAN device reaching
`${PROXMOX_HOST}:8006`, or another LAN device, is switched traffic that no rule
here can see. For the Proxmox host, its own firewall can refuse it
(docs/08-proxmox.md §8).

[06-segments.md](06-segments.md) works through the consumer devices this
applies to (a wired TV and a downstream Wi-Fi router carrying IoT and phones)
and the controls that are actually available. [09-iot.md](09-iot.md) takes the
appliances out of the set: a network of their own, which the router routes.


### What every device actually gets

Two things are commonly assumed about this deployment and only one of them is
true. **AdGuard is offered to every device on the main network and enforced for
none of them.** **WireGuard does nothing at all for a device that stays at
home**: it is an inbound tunnel with no upstream, and its allowed-IPs and DNS
defaults are values wg-easy writes into a *peer's* configuration file,
not settings on the server. A television, a vacuum or a laptop that never
imports a peer configuration is untouched by it.

The class that does benefit is the one that leaves: a roaming peer resolves
through AdGuard, gets the `*.${DOMAIN}` rewrite, reaches the household's routes
through Traefik and egresses on the household's own address. It reaches nothing
at home directly. Filtering follows the phone out of the house. That is the only
true reading of "devices benefit from WireGuard", and it is a per-device setup
step rather than a gateway setting.

The last column assumes failover is on. With it off, `DNS_VIP` and
`STANDBY_LAN_IP` empty in `.env`, read `${PI_LAN_IP}` wherever it says
`${DNS_VIP}`: nothing fails over, and there is no standby.

| Device class | AdGuard | Seen individually | WireGuard | Decided by | Resolver, and whether it fails over |
|---|---|---|---|---|---|
| Wired LAN client | offered, not enforced | yes | none | the device | `${DNS_VIP}` from DHCP: follows it to the standby |
| Wireless client behind a bridged AP | offered. Lost if the AP relays DNS or NATs | only in bridge mode | none | the access point | `${DNS_VIP}`: follows it, unless the AP relays |
| Television | offered, not enforced | yes, if it asks | none outbound | the device | `${DNS_VIP}`: follows it |
| IoT appliances, on their own network (09-iot.md) | offered by that network's DHCP: the only control that touches their dominant risk. Enforced only with 09-iot.md §4.3 | yes: the router routes the segment and translates nothing | none | the router's rules and the device | `${DNS_VIP}`: follows it to the standby once the standby's `.env` names `IOT_SUBNET` too (09-iot.md §7). **It does not** until then |
| **Phone/laptop that roams** | at home offered. **Away, carried by the tunnel** | yes | **yes: the only class that benefits** | `stacks/access.yaml` | at home `${DNS_VIP}`, and follows it. Away `${PI_LAN_IP}` through the tunnel, which ends on the Pi |
| Guest device | **none**: there is no guest access, by decision (docs/decisions.md, No guest access) | not applicable | none | who holds the Wi-Fi passphrase, which is the household's alone and rotated if shared (06-segments.md §3.2) | none. One given the passphrase is a wireless client above, holding everything LAN membership grants until it is rotated |
| Work machine on a corporate tunnel | **no** while that tunnel is up | intermittent | none, and deliberately | outside this repository | its employer's |
| Proxmox host, LAN VMs | unknown: their resolvers are set in the guest | if they comply | inbound only | outside this repository | the host: `${PI_LAN_IP}`, or `${DNS_VIP}` with failover on, then `1.1.1.1`, asked in order (docs/08-proxmox.md §5). A VM: whatever its guest sets, `${DNS_VIP}` if it should follow |
| Media VM's \*arr containers | **no, by design**: they resolve through their own tunnel | absent, intentionally | a different tunnel | the media VM's `stacks/vpn.yaml` | gluetun's DNS over TLS, through the tunnel |
| The VMs' other containers: the media VM's outside the tunnel, and every one on the apps and personal VMs | offered through each VM's Podman settings, `dns_servers`, not enforced. The only LAN resolver its firewall lets them ask | as one client, the VM's address | through Traefik only | each VM's `DNS_SERVERS`, in media/, apps/ and personal/ | `${PI_LAN_IP}` by default. `${DNS_VIP}` when failover is on, and then it follows |
| DMZ hosts | offered, **and enforced** | yes | inbound only | `gateway.nft.tmpl` | `${PI_LAN_IP}`, **never** fails over, by decision |
| The Pi's own containers | **no**, apart from Squid, which names AdGuard itself | container attribution unverified | terminates it | `host-prep.sh`, in Podman's settings | `1.1.1.1`, then `9.9.9.9`: none needs the rewrite. The host itself uses `${PI_LAN_IP}`, then `${STANDBY_LAN_IP}` with failover on, then `1.1.1.1` |

The DMZ is the exception that proves the rule: it is the one segment the Pi
genuinely routes, so it is the only place a rule can make AdGuard mandatory
rather than advertised. `gateway.nft` drops DMZ traffic to 53 and 853 anywhere
but AdGuard. Nothing equivalent is possible for the LAN, because the LAN's
packets never cross the Pi.

**Who fails over, and who stays on `${PI_LAN_IP}`.** Failover is optional. With
it off the router advertises `${PI_LAN_IP}`, and nobody fails over. With it on,
the router advertises `${DNS_VIP}` and nothing else. keepalived keeps that
address on this Pi while its AdGuard, Unbound and clock pass their probes, and
moves it to the standby resolver, a Pi Zero 2 W, when they do not
(docs/07-standby.md). Every device that honours DHCP follows the address, and so
gets DNS and ad-blocking through a Pi outage. The standby's blocklists are
leaner, so filtering is narrower during the takeover. What does not follow is
everything that names the Pi's AdGuard by configuration: DMZ hosts and WireGuard
peers at `${PI_LAN_IP}`, Squid at AdGuard's address on `gw_edge` and the probes
that test the Pi on purpose.
That is a decision, not an oversight. Each of them depends on the Pi anyway: the
Pi routes the DMZ, `wg0` ends on the Pi and Squid runs on it. The DMZ's
enforcement also drops every DMZ packet bound for the LAN, the standby included.
So `${PI_LAN_IP}:53` stays published, and the floating address is added beside
it.

**Proving the chain split: from a LAN client, not from the Pi.** A probe
run on the gateway reaches Traefik from `${PI_LAN_IP}`, as netavark leaves
a host's own connection its address (observed on Podman 5.4.2), and that
one address, inside `${ADMIN_SUBNET}` or not by where the Pi sits, says
nothing of how wide `admin-only` is. It would answer the same whether
`admin-only` were narrow or reverted to the whole LAN: a pass that means
nothing. From an ordinary LAN machine outside `${ADMIN_SUBNET}`:

```bash
curl -so /dev/null -w '%{http_code}\n' https://traefik.${DOMAIN}   # 200 or 302: chain-recovery admits the LAN
curl -sI https://pve.${DOMAIN}                                   # 403:        chain-admin does not
```

The first is a GET because `api@internal` registers its routes for GET alone
(Traefik v3.8.3 `pkg/api/dashboard/dashboard.go`), so `-I`'s HEAD is answered
405 even for an admitted client. The 403 comes from `admin-only`, before any
service, whatever the method.

Both halves are needed: the first alone cannot tell a working allowlist from a
missing route, and the second alone cannot tell a narrow `admin-only` from a
broken one. `scripts/smoke.sh` deliberately omits this check rather than
shipping a version of it that cannot fail. `scripts/client-check.sh` runs both
halves from a client and works out which side of `${ADMIN_SUBNET}` that client
is on. Inside, it expects the forward-auth redirect rather than a 403. Run from
a WireGuard peer, it needs `make client-env`'s output given by hand, since a
peer reaches no sshd. There it expects the dashboard's 403, and the redirect
only inside `WG_ADMIN_SUBNET`.

**What no cell in that table covers is DNS-over-HTTPS.** A device resolving over
443 to an IP literal makes no lookup any blocklist can see and takes no path any
rule here can observe. That is not a gap to be closed. It is the boundary of
what a gateway that is not the default route can do.

### Why this is already a secure external access path

The external access path is WireGuard, and it is the only one. A peer holds a
key on the device, so reaching anything from away needs the device as well as a
password. Behind the tunnel the peer meets narrower allowlists than a LAN
client. It reaches the household's routes through Traefik, the resolver and the
internet, but no recovery tool and nothing at home directly. `chain-admin`
answers only an administrator's own device, after Authentik's forward auth and
second factor. The internet sees one UDP port that answers nothing to a packet
it cannot authenticate. A tunnel broker would add a public service rather than
remove one. Its only real advantage, no inbound port at all, matters under CGNAT
or when you cannot control the router. Neither applies here.

## DMZ

A single-NIC Pi can still run a genuine three-legged firewall, using an
802.1Q VLAN sub-interface as the third leg.

```
          ┌───────────── Pi 4 (gateway) ─────────────┐
 WAN ───► │  eth0        192.168.0.2   LAN           │ ◄─── LAN clients
 (router) │  eth0.20     10.20.0.1     DMZ (VLAN 20) │ ───► DMZ hosts
          │  wg0         10.8.0.1      VPN           │
          └──────────────────────────────────────────┘
```

**What a DMZ is not.** Your router almost certainly has a setting called "DMZ
host" that forwards all unsolicited inbound traffic to one address. That is the
opposite of a DMZ: it removes a boundary rather than adding one. Leave it
disabled. A DMZ is a segment with *enforced policy*, and the policy is the
entire point:

| Direction | Policy | Rationale |
|---|---|---|
| LAN → DMZ | allow, from `${LAN_SUBNET}` only | administration. A forward put back on the router brings nothing in |
| VMs and the standby → DMZ | **drop** | LAN addresses that administer nothing |
| VPN → DMZ | **drop** | a key alone administers nothing. From away, a DMZ host is reached through its route |
| DMZ → LAN | **drop** | the rule the whole design exists for |
| DMZ → VPN | **drop** | as above |
| DMZ → router | **drop** | no management plane access |
| DMZ → internet | allow, masqueraded | updates, outbound API calls |
| DMZ → Pi | ports 53, 80, 443 only, as published | DNS and Traefik, nothing else: granted in `forward`, since both are containers |
| DMZ → Pi (ICMP) | echo-request, dest-unreachable, time-exceeded | diagnostics. These terminate on the Pi rather than crossing it |
| DMZ, from outside `${DMZ_SUBNET}` | **drop**, first in `input` and `forward` | forged: a DMZ host posing as a LAN device |
| `wg0`, from outside `${WG_SUBNET}` | **drop**, first in `input` and `forward` | forged: a peer given a site-to-site range, posing as `${ADMIN_SUBNET}` |
| DMZ and `wg0`, over IPv6 | **drop**, beside those two | every rule below judges IPv4 alone |
| any → established | allow | replies to permitted flows |

The table is a set of permissions. The ruleset is an ordered list, and the
order is where the enforcement actually lives.

```mermaid
flowchart TB
  P(["a packet from ${DMZ_IF}, in the forward chain"]) --> R0
  R0{"from outside ${DMZ_SUBNET}?"} -->|"yes"| D0(["drop: forged, before<br/>even ct state established"])
  R0 -->|"no"| RL
  RL{"first addressed to 127.0.0.0/8,<br/>before netavark's DNAT?"} -->|"yes"| DL(["drop: loopback is<br/>the host's alone"])
  RL -->|"no"| R1
  R1{"ct status dnat, to @docker_nets<br/>on 53, tcp or udp?"} -->|"yes"| A1(["accept: AdGuard"])
  R1 -->|"no"| R2{"ct status dnat, to @docker_nets<br/>on tcp 80 or 443, or udp 443?"}
  R2 -->|"yes"| A2(["accept: Traefik, HTTP/3 included,<br/>and nothing else on that network"])
  R2 -->|"no"| R3{"to @lan_nets, @vpn_nets,<br/>@docker_nets or ${ROUTER_IP}?"}
  R3 -->|"yes"| D1(["drop"])
  R3 -->|"no"| R4{"to 10/8, 100.64/10, 172.16/12,<br/>192.168/16 or 169.254/16?"}
  R4 -->|"yes"| D2(["drop: egress is internet-only"])
  R4 -->|"no"| R5{"out ${LAN_IF}, to port 53 or 853?"}
  R5 -->|"yes"| D3(["drop: AdGuard or no resolver at all"])
  R5 -->|"no"| A3(["accept: DMZ egress.<br/>No port match, and terminal"])
```

Two things are only visible in the ordering. The accepts at the top are
**permissions**. What *enforces* AdGuard is the pair of drops at `R5`, which sit
above a terminal accept that has no port match at all. And that enforcement is
exactly as wide as those two drops: `53` and `853`, out `${LAN_IF}`. DoH on 443
is indistinguishable from any other HTTPS request and leaves through `A3`, here
as everywhere else in this deployment.

`ct status dnat` in `R1` and `R2` is what holds the DMZ to the published ports.
A DMZ host's default route is this Pi, so it can address a container directly,
and that packet was never DNAT'd: it falls through to `R3`. `RL` guards every
source, not the DMZ alone. netavark translates a packet sent to a loopback
publish, such as the LAPI's `127.0.0.1:808`, from anywhere, as it does any
other. Without `RL` that packet would meet whichever grant its translated port
matched (docs/decisions.md, Into the container bridges, `forward` admits only
what was DNAT'd).

Because `${DMZ_SUBNET}` traffic can never initiate a connection into
`${LAN_SUBNET}`, a compromised DMZ host can attack other DMZ hosts at most. It
cannot pivot to Proxmox, the NAS or your laptop.
`ct state established,related accept` still lets it answer Traefik, so the
proxying path is unaffected.

### Requirements

- A **managed switch** carrying VLAN 20 as a tagged member on the ports serving
  the Pi and the Proxmox host, untagged on any port hosting a physical DMZ
  device. Without VLAN capability in the switch, the DMZ collapses to a routed
  subnet on the same broadcast domain and any host can simply set a static IP to
  join it. This is the one component you cannot substitute in software.
  An 802.1Q-capable router such as the ER7206 can fill this role for a small
  deployment, but only as a layer-2 participant: if it holds an address in
  `${DMZ_SUBNET}` it will route DMZ↔LAN itself and bypass every rule in
  `gateway.nft`. See [05-router.md](05-router.md) §4.
- `nftables` and `systemd-networkd` on the Pi. Where NetworkManager is
  installed, as on Raspberry Pi OS, `dmz-setup.sh` tells it to leave
  `${LAN_IF}` and `${DMZ_IF}` alone, inside the same auto-revert. Its reapply
  would otherwise delete addresses it did not add, keepalived's `${DNS_VIP}`
  among them.
- On Proxmox: make `vmbr0` VLAN-aware, then set VLAN tag 20 on the network
  device of each DMZ VM, and VLAN tag 1 on every other guest's, which with no
  tag joins every VLAN the bridge carries. The DMZ VM's gateway is
  `${DMZ_PI_IP}`, its DNS is `${PI_LAN_IP}`, not `${DNS_VIP}`, which the
  standby can hold, on the LAN the DMZ may not reach. Use static addressing:
  no DHCP is provided on the DMZ by design, so an attacker gains nothing from
  a rogue DHCP request.

### Applying it safely

```bash
sudo ./scripts/dmz-setup.sh                 # nftables comes from make packages
sudo nft list ruleset
```

`dmz-setup.sh` snapshots the gateway's two tables, `inet gateway` and
`ip gateway_nat`, applies the new ones, then waits 120 seconds for you to type
`keep`. If you do not, because you have just locked yourself out, it restores
the snapshot automatically. Firewall changes on a headless remote gateway should
never be one-way. The revert covers the addressing too: the networkd units, and
NetworkManager's unmanaged-devices file where it wrote one. It removes the units
before it puts its copies back, so a copy that fails stops the run before
anything changes. `12-lan.network` carries `KeepConfiguration=static`, so
neither the change nor its revert strips `${DNS_VIP}` from `${LAN_IF}`.

One mistake survives that test, so the script checks it before asking. A wrong
`${ROUTER_IP}` leaves the Pi answering SSH from the LAN, which needs no
gateway, while it reaches nothing past the LAN: no DNS, and no image pulls.
The script refuses a `${ROUTER_IP}` off `${PI_LAN_IP}`'s /24 before touching
anything. After applying, it reverts unless the default route goes via
`${ROUTER_IP}` and the router answers ARP there. Proving that usually takes a
second. A gateway that never answers costs about 40 seconds before the revert.

Two more are refused before anything changes (docs/decisions.md, `dmz-setup.sh`
refuses a taken `PI_LAN_IP` and a terminal the switch would freeze):

- **A `${PI_LAN_IP}` another host answers on.** The switch would put two hosts
  on one address, and the router answers either way. The script asks by ARP,
  with any stale neighbour entry flushed first, and names the holder's MAC.
- **A terminal the switch would freeze.** The switch leaves `${LAN_IF}` holding
  `${PI_LAN_IP}` and `${DNS_VIP}` alone, so a terminal that reached the Pi at
  another address freezes with the prompts in it. Outside tmux or screen the
  script refuses. Inside one, it says before `Proceed?` how to answer once the
  terminal freezes: log in at `${PI_LAN_IP}`, then `tmux attach` or
  `screen -r`.

Another survives it that no check on the Pi can see: a `trusted_admin` that
shuts out the next login, because the session applying it is established and
outlives the reload. When the candidate's set differs from the loaded one (a
first run, or a change to `TRUSTED_ADMIN_NARROW` or a range the set holds), the
script says so before `Proceed?`. Within the same 120 seconds it prints the
`ssh` command for a fresh login and asks whether that succeeded: from
`${LAN_SUBNET}`, or with the switch on from `${ADMIN_SUBNET}`. No WireGuard peer
reaches sshd. Anything but `y` reverts ([06-segments.md](06-segments.md) §2.1).
A set it cannot compare, it says so and treats as changed.

Both `input` and `forward` are default-drop, and in both the first rules drop
anything from the DMZ or `wg0` sent from outside that segment's own range. The
`forward` chain enumerates a short list of permitted flows. It passes
established and related traffic, and the DMZ to AdGuard and Traefik on their
published ports. It passes DMZ egress to the internet, with every private range
dropped first so the accept cannot pick up anything but the internet. VPN peers
get the same: AdGuard, Traefik and the internet alone. It passes the LAN into
the DMZ. Last, it passes container bridge traffic: anything out of the bridges,
and into them only what netavark DNAT'd from a published port
(`ct status dnat`), since a host that routes `${DOCKER_SUBNET}` via the Pi could
otherwise address a container directly. From an internal network it passes
nothing DNAT'd at all: a container there could send to its bridge's address, the
network's gateway, as to a published port. Above all of them it drops whatever
was first addressed to `127.0.0.0/8`: netavark DNATs a loopback publish such as
the LAPI's for a packet from anywhere, and the host's own connections to it
never cross `forward` (docs/decisions.md, Into the container bridges, `forward`
admits only what was DNAT'd).

Forwarded VRRP is dropped above the VPN and bridge accepts, and so, with
failover on, are the drops for the standby, which `forward` reaches by a jump to
`standby_forward`. They drop anything forwarded to the standby's SSH, at
`${STANDBY_LAN_IP}` or at `${DNS_VIP}` while it holds that, and anything
forwarded to its AdGuard API unless it comes from `gw-dns`, the bridge the sync,
AdGuard and Unbound share. They also drop the standby's own traffic to Traefik's
published ports. Everything the Pi forwards leaves as `${PI_LAN_IP}`, so the
standby could not tell a VPN peer from the Pi, were a peer not already dropped
to every private address (docs/decisions.md, `${PI_LAN_IP}` as a source stands
for all the Pi masquerades). Anything not listed is dropped and rate-limit
logged, broadcast and multicast to the Pi itself aside: `input` drops those
unlogged ([../../docs/decisions.md](../../docs/decisions.md#broadcast-and-multicast-are-dropped-unlogged-on-every-host-2026-12-25)).

Two bridges are narrower than the rest, each by drops of its own above the VPN
and bridge accepts. `gw-ddns`, which holds the optional DDNS updater and its
token, reaches public addresses on 443 and 53 and nothing else. `gw-dozzle`,
which holds Dozzle alone, reaches the VMs' addresses on 7007 (an agent's port)
and 2375 (a remote engine API's) and nothing else. It has no internet, no other
LAN host and not even DNS, since every address Dozzle dials is written out in
`.env`. From outside the bridges only what netavark DNAT'd enters either, and
neither publishes anything. Traefik and Uptime Kuma reach Dozzle on a third, the
internal `gw-logs`, which nothing else is on (docs/03-security.md, "Dozzle's
network").

### Interaction with netavark

Podman's netavark keeps its rules in a table of its own, `inet netavark`,
through nftables, as the estate's Podman settings choose
(`firewall_driver = "nftables"`, docs/podman.md at the repository's root).
The `inet gateway` table hooks `forward` at priority `filter - 10`, so it is
evaluated before netavark's chain at `filter`. A drop there is final, and an
accept still leaves netavark's chain to apply, whose policy is accept: it
drops invalid packets, accepts replies into each network and anything out
of one, and takes nothing else (observed on Podman 5.4.2). So nothing of
netavark's drops what this table accepts, and nothing of netavark's keeps
one network from another: this table's drops between bridges do
(docs/03-security.md).

**A published container port is filtered in `forward`, not in `input`.** This is
the single most important thing to understand about this ruleset, and an earlier
version of this document had it backwards. netavark publishes a port by a DNAT
rule in its own `PREROUTING` chain, at `dstnat`, which rewrites the destination
*before* the routing decision. By the time the packet is evaluated, its
destination is the container's address on a `gw_*` bridge (not a local address),
so the kernel forwards it. It never reaches `input` at all.

The consequences are worth stating plainly:

| Service | Namespace | Filtered in |
|---|---|---|
| Traefik, AdGuard, Squid, CrowdSec LAPI | container, published port | `forward` |
| wg-easy UI (51821), sshd (22) | host | `input` |
| keepalived's VRRP from the standby (protocol 112) | host | `input`, above `ct state established` |

keepalived is the one host service with a rule placed *above* conntrack. VRRP
has no ports, so generic connection tracking pairs the standby's adverts with
this Pi's own. Below `ct state established` they would be accepted as replies,
without the source and TTL-255 tests the rule exists to apply
(docs/decisions.md, VRRP is unicast, judged per packet, with no authentication).

So the DMZ's permitted destinations, DNS and Traefik, are granted in the
`forward` chain against `@docker_nets`. The `input` chain's job for the DMZ is
the single blanket drop that keeps it away from the host's own services. The
container-source rules in `input` remain meaningful in the other direction: a
container reaching a service the *host* offers does terminate on the host.

If you add a published port and cannot reach it, the `forward` chain is the
first place to look. If you add a host-namespace service and cannot reach it,
the `input` chain is.

### Remaining limitation

A VLAN DMZ trusts the switch. Anyone with physical access to it, or to a port
misconfigured as a VLAN 20 member, is inside the segment. There is no software
mitigation for this: it is the reason the managed switch is a requirement
rather than a suggestion.

## Squid

Listens on `<PI_LAN_IP>:3128` for LAN and container sources and anonymises `Via`
and `X-Forwarded-For`. It caches package artefacts, which materially reduces WAN
usage when Proxmox VMs are rebuilt.

### What it can and cannot do

Plainly put, the obvious expectation that a cache makes the internet faster is
wrong here, and the obvious fix for that is dangerous.

| Traffic | Cacheable | Why |
|---|---|---|
| Debian, Ubuntu and Proxmox repositories as their installers and container images write them | **yes** | plain HTTP: `archive` and `security.ubuntu.com`, `deb.debian.org` from Debian's container images (read from `debian:trixie`) and netinst (its documented default, not checked against the installer: unverified), Proxmox's No-Subscription repositories (docs/08-proxmox.md §6). Packages are signed, so transport encryption buys little |
| Debian's official cloud images. Proxmox's enterprise repositories | no | HTTPS by default. The cloud images read `https://deb.debian.org` from `/etc/apt/mirrors/debian.list` and `debian-security.list`, as two GitHub copies of `debian-cloud-images` have it. salsa.debian.org, its home, could not be reached, so this is unverified upstream. The enterprise repositories also need a subscription |
| HTTP ISO and image downloads | **yes** | plain HTTP |
| Container image pulls | no | HTTPS. Squid sees `CONNECT registry-1.docker.io:443` and can only relay the tunnel |
| Alpine `apk`, most language package managers | no | HTTPS by default |
| Ordinary web browsing | no | HTTPS, and much of it is already personalised or edge-cached |

Three things follow, and none of them are faults to be fixed:

1. **This does not speed up browsing.** Nothing is intercepted: Squid has no
   intercept port and the ruleset no redirect, so only a client configured to
   use the proxy passes through it. LAN clients use the router as their
   default gateway, so their traffic never reaches the Pi at all, and VPN
   peers and DMZ hosts cannot use it even when configured, since `forward`
   grants each only 53, 80 and 443 and `http_access` admits only `lan` and
   `containers`.
2. **A transparent cache would require intercepting TLS.** SSL-bump means a
   private CA on every device, broken certificate pinning and a gateway able to
   read every session. It is rejected (docs/decisions.md, Squid caches plain
   HTTP alone).
3. **A low hit rate is the expected reading**, not a problem. The number that
   matters is the hit rate on plain HTTP, which `make cache-report` separates
   from tunnelled bytes for exactly this reason.

### Pointing clients at it

Squid is opt-in, so a client nobody configured contributes nothing:

```bash
# On each Debian/Ubuntu VM
echo 'Acquire::http::Proxy "http://<PI_LAN_IP>:3128";' | sudo tee /etc/apt/apt.conf.d/01proxy

# For shell tools
export http_proxy=http://<PI_LAN_IP>:3128
```

Do not set `Acquire::https::Proxy` expecting cache hits: HTTPS repositories
tunnel through and are only proxied, never stored.

A VM made from Debian's cloud images (`genericcloud`, `nocloud`) names its
mirrors in `/etc/apt/mirrors/debian.list` and `debian-security.list`, as
`https://` (unverified upstream, as above: read the VM's own files). For cache
hits, change both to `http://`
(`sudo sed -i 's#^https://#http://#' /etc/apt/mirrors/debian*.list`). apt still
verifies the signed Release files. Left as they are, the VM's updates tunnel
through Squid and nothing is stored.

### Tuning, and why

- **`cache_dir aufs`**, not `ufs`. `ufs` performs cache I/O on Squid's main
  thread, so on SD-card storage one slow read stalls every other client. `aufs`
  uses the same on-disk format, so an existing cache survives the change with no
  re-initialisation.
- **`SQUID_CACHE_MB` and `SQUID_MAX_OBJECT_MB`** are in `.env`, because the
  right size depends on storage you have and this repository does not.
  Validation keeps the object limit at or below a quarter of the cache. A limit
  near the cache size means the largest downloads evict everything else.
- **Package indexes revalidate on every request.** `InRelease`, `Release`,
  `Packages*` and `Translation-*` are pinned to `0 0% 0 refresh-ims`. Serving a
  stale index against a fresh signed `Release` is what produces apt's
  `Hash Sum mismatch`, and the catch-all pattern would otherwise allow it.
- **`quick_abort_min -1 KB`** finishes a download the client abandoned, so the
  next VM to request the same package gets a hit rather than paying again.

### Checking it earns its place

```bash
make cache-report
```

It reports tunnelled versus plain-HTTP bytes, the plain-HTTP hit rate, which
client addresses are actually using the proxy, and the busiest cacheable
origins. An empty client list is the answer to "is this doing anything", and
it prints the configuration needed to fix that.
