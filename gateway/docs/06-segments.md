# Consumer devices: the television, and the downstream Wi-Fi router

Two questions, one subject: devices you own but do not control, sitting inside
the network's most trusted address range. A smart TV on ethernet and a Wi-Fi
router carrying a robot vacuum and everyone's phones are the same problem seen
from two angles.

The short answers:

- **The TV.** Leave it on the LAN for now. A VLAN buys containment of lateral
  movement and nothing else. The cheaper control that addresses the same threat
  lives in Traefik, not in the router. If you segment it later, the ER7206
  routes that segment rather than the Pi, and it is never VLAN 20.
- **AdGuard.** Yes, it should and it is configured to. Nothing enforces it, and
  nothing on the Pi can. Make the five-minute measurement.
- **The VPN.** No, on every reading. No LAN device egresses through a tunnel in
  this design.
- **The Wi-Fi router.** Put it in access-point mode with its DHCP server, DNS
  relay, UPnP and VPN features off, and manage it as a radio rather than as a
  network. The phones stay on it. The vacuum and its like go on a network of
  their own, which [09-iot.md](09-iot.md) builds.
- **Work-issued devices.** Off the LAN as well, on a network that reaches
  the internet and nothing at home, proposed in
  [10-work-devices.md](10-work-devices.md).

This page is written with DNS failover on. With it off, `DNS_VIP` and
`STANDBY_LAN_IP` empty in `.env`, the one advertised resolver is
`${PI_LAN_IP}`: read the Pi wherever it says `${DNS_VIP}` or the standby.

---

## 1. What a segment buys, and what it does not

Two different problems get argued as one.

| Problem | What it is | Does a VLAN fix it? |
|---|---|---|
| Telemetry, ACR, vendor analytics | egress from the device to its vendor | **No.** That traffic leaves the house identically on VLAN 1 or VLAN 30 |
| Lateral movement | the device reaching, or being reached by, everything else | **Yes.** This is the only thing a segment addresses |

So the question is never "do I trust this device". It is two questions: *if this
device were hostile, what could it reach? What does closing that cost?*

### `${LAN_SUBNET}` is this deployment's credential

The answer to "what could it reach" is unusually specific here, because eight
rendered enumerations name the LAN's addresses:

| Where | What LAN membership grants |
|---|---|
| `gateway.nft` `trusted_admin` | sshd on 22, and wg-easy's UI on 51821, in the host namespace, unless `TRUSTED_ADMIN_NARROW=1` keys it on `${ADMIN_SUBNET}` (§2.1) |
| `gateway.nft` `lan_nets` | every port on every DMZ host, and Traefik on 80 and 443, forwarded from `${LAN_IF}` |
| `lan-only` (`middlewares.yaml.tmpl`) | every `chain-internal`, `chain-internal-sameorigin`, `chain-household`, `chain-household-sameorigin`, `chain-personal`, `chain-identity`, `chain-identity-admin` and `chain-authenticated` route: Jellyfin among them. Those on `chain-household`, `chain-household-sameorigin`, `chain-personal` and `chain-authenticated` ask for Authentik first. `chain-personal` admits the group `personal` alone. `chain-proxmox-host` and `chain-personal-vm` admit one address of it each |
| `home-only` (`middlewares.yaml.tmpl`) | every `chain-recovery` route: Traefik's dashboard, AdGuard and wg-easy, which ask for no second factor. No WireGuard peer reaches them, and `recovery-refused` answers the VMs 418 |
| `admin-only` (`middlewares.yaml.tmpl`) | nothing by itself: every `chain-admin` and `chain-status` route is keyed on `${ADMIN_SUBNET}`, and on `WG_ADMIN_SUBNET`'s peers where set |
| CrowdSec whitelist and its allowlist `gateway` | no decision against the address. The LAPI allowlist holds the same ranges, refusing one added by hand and dropping one from the community blocklist or a console. `make ban` refuses one first |
| `clientTrustedIPs` | the CrowdSec plugin skips the source entirely: the IP bouncer **and** the AppSec WAF |
| Squid `http_access allow lan` | the forward proxy is offered |

docs/02-networking.md explains at length why LAN sources are trusted, and how
much less a VPN source is. It never says who decides what is on the LAN, and
nothing in this repository can. Plugging in a television, bridging an access
point or reading out the Wi-Fi passphrase all add members to that set, and
`make validate` passes identically either way.

One member is this deployment's own: the standby resolver at `${STANDBY_LAN_IP}`
(docs/07-standby.md). It is the exception with written limits. `gateway.nft`
drops it to 22 and 51821 above the `trusted_admin` accepts, and to everything
Traefik publishes, so the `lan-only` and `clientTrustedIPs` rows reach nothing
for it. The standby's own firewall keeps its containers' egress off every
private address, so what it runs cannot use the rest of this table. The standby
itself keeps the CrowdSec whitelist and Squid rows, and the `lan_nets` row's
reach into every DMZ host, which nothing drops for it.

The VMs at `${VM_MEDIA_HOST}`, `${VM_APPS_HOST}` and `${VM_PERSONAL_HOST}` are
three more. `gateway.nft` drops them to 22 and 51821 above the same accepts, and
Traefik's `recovery-refused` answers them 418 at the recovery tools. So the
`trusted_admin` row reaches nothing for them, and `home-only` no tool.

### The direction nobody argues

A television is not only a client. It runs a casting receiver, a vendor control
API and an embedded web server, all patched on the vendor's schedule.
CVE-2023-6317 to CVE-2023-6320, disclosed in April 2024, were the middle one:
LG's remote-control service on TCP 3000 and 3001, which LG intended for LAN
access only. An unauthenticated bypass of its PIN prompt minted a privileged
account, and three command injections behind it reached root.

A segment therefore protects the LAN from the TV *and* the TV from every guest
phone. It also breaks every phone-to-TV feature the household uses daily. Both
halves are real and only one of them usually gets written down.

---

## 2. The television

### 2.1 The decision

**Not yet.** Take the free controls, make the measurement nobody has made and
write the exception down. Segmentation stays a costed escalation rather than a
default.

The reasoning is not that the risk is imaginary. Network position alone is the
authentication for `chain-internal` and `chain-recovery`. Traefik's dashboard,
on the latter, publishes the whole router, middleware and backend map to anyone
who reaches it, though not the bouncer key (docs/decisions.md, The bouncer key
is read from a file). The reasoning is that a VLAN is an expensive way to buy
that particular containment when a cheaper control sits inside this repository,
where it can be rendered, validated and reverted:

> **The cheapest real control splits `lan-only` in two, and it is applied.**
> `chain-admin` uses its own `ipAllowList`, `admin-only`: `${ADMIN_SUBNET}`,
> plus `WG_ADMIN_SUBNET`'s peers where set (docs/decisions.md, `chain-admin`
> uses `admin-only`, narrower than `chain-internal`'s). So the Proxmox, Dozzle
> and \*arr *routes* are out of reach of the TV, the vacuum, a guest's phone or
> any bridged wireless device. It costs one middleware definition, one
> substituted line and one variable through invariant 4's three-place chain. It
> needs no VLAN, no hardware and no `nft` change. Casting keeps working.
> `validate.sh` asserts the split. It rejects an `admin-only` range that covers
> `${LAN_SUBNET}`, which would read as correct and enforce nothing.
>
> Price it honestly in the same breath. It leaves the recovery tools alone: the
> Traefik dashboard, AdGuard and wg-easy stay open to the LAN, on
> `chain-recovery`. That is AGENTS.md §4's recovery property, and narrowing it
> is what makes a DNS outage unrecoverable. It does not touch Squid's
> `allow lan`. It cannot touch a direct LAN connection to
> `${PROXMOX_HOST}:8006`, because both hosts are on the LAN and that traffic is
> switched. The Pi is not in the path and never can be, but the host's own
> firewall can refuse it (docs/08-proxmox.md §8). And a device rooted by an
> attacker re-addresses itself around an `ipAllowList`. The split contains an
> unprivileged appliance and opportunistic scanning, which is the realistic
> threat.

`chain-internal` cannot simply be narrowed the same way, because Seerr is on it
and Jellyfin on its variant, for every LAN device: see §2.4.

`trusted_admin` is the set that admits sshd, and wg-easy's UI on 51821, in the
host namespace. No WireGuard peer is in it. It can be narrowed the same way, to
`${ADMIN_SUBNET}`, by `TRUSTED_ADMIN_NARROW=1` in `.env`. It ships **off**
(docs/decisions.md, `trusted_admin` narrows only behind
`TRUSTED_ADMIN_NARROW=1`). Until the operator turns it on, the set stays the
whole LAN (docs/gaps.md, item 10). It is the dangerous half. The SSH session
that applies it is established and survives the reload, so `dmz-setup.sh`'s
120-second auto-revert passes while the next login fails. To turn it on:

1. Prove a second way in first: a console on the Pi, since no WireGuard peer
   reaches sshd.
2. Reserve your admin machines into `${ADMIN_SUBNET}`.
3. Apply the switch through `dmz-setup.sh`, never by hand.
4. Before typing `keep`, make a fresh SSH login from `${ADMIN_SUBNET}`.
   `dmz-setup.sh` asks for it whenever the set changes, and reverts on anything
   but `y`.

It narrows the host's own ports only. wg-easy's login through `vpn.${DOMAIN}`
stays on `chain-recovery`, open to the whole LAN, for the recovery property.

### 2.2 Does it go through AdGuard?

Three separate answers, and the third is the one that matters: it should, it is
configured to and nobody has watched it. The measurement below has never been
made.

**What is configured.** The router advertises `${DNS_VIP}` and only `${DNS_VIP}`
(05-router.md §2). That is one address, held by the Pi while its AdGuard,
Unbound and clock are healthy and by the standby resolver otherwise
(docs/07-standby.md). With failover off it advertises `${PI_LAN_IP}` alone. On
the Pi, netavark DNATs the TV's query in prerouting into a `gw_*` bridge. So the
`forward` chain filters it, by the accept of what netavark translated for a
published port, and it never reaches `input` (AGENTS.md invariant 11). A
published port keeps its client's address, and the only masquerade in
`table ip gateway_nat` matches `${DMZ_SUBNET}`. So AdGuard records the TV's own
address rather than the Pi's. The standby runs the same Podman settings, so
during a takeover its AdGuard records the TV's address too, in its own six-hour
query log. Split horizon then rewrites `*.${DOMAIN}` to `${PI_LAN_IP}` on either
node. That is the TV's only route to Jellyfin: the media VM's ruleset admits its
published ports, 8096 among them, from the Pi alone.

**What enforces it: nothing, and nothing on the Pi can.** Ordinary LAN egress
goes LAN → router → WAN and never crosses the Pi (AGENTS.md §2), so no rule in
`gateway.nft` can drop, redirect or even observe a LAN device's DNS. The
advertised resolver is configuration compliance from a cooperative client.

**What the blocklists do and do not cover.** HaGeZi's DoH/VPN/Proxy bypass list
in `config/static/adguard/filters.tsv` is a list of hostnames, so it can only
fire on a lookup: the *bootstrap* resolution of a public resolver's name, and
only from a device that asks AdGuard at all. The list does not describe itself
that narrowly. That limit is this repository's reading of what a hostname list
can do. What its header does concede is the enforcement it cannot provide,
addressed to the operator: redirect outbound UDP 53 to an internal server, and
block DoT and DoQ on 853. Neither control exists here, for the reason above. A
device using DNS-over-HTTPS to an IP literal makes no lookup, so no blocklist
can fire.

The measurement, which takes five minutes and has never been made:

```
# On the router: reserve the TV's MAC, and confirm the client list shows the
# reservation in use (a stale lease will otherwise masquerade as a bypass).
# In AdGuard: filter the query log to that address, power-cycle the TV,
# open one streaming app. Use the Pi's AdGuard, and check first that the Pi
# holds DNS_VIP (make failover-status). During a takeover the queries are in
# the standby's log instead.
```

Queries must appear within seconds. **An empty log is ambiguous**: "the TV is
quiet" and "the TV has moved to DoH and is invisible" both produce it. So add a
positive control: resolve a known-blocked domain from the TV and see it in the
log.

Two traps if you ever reach for router-side enforcement:

- **Never deny outbound 53 network-wide.** Unbound recurses to the root servers
  from `${PI_LAN_IP}`, and the standby's Unbound from `${STANDBY_LAN_IP}`. A
  blanket rule takes the whole household's DNS while reading as hardening. A
  rule that exempts only the Pi is worse, because it is silent: the standby
  keeps passing its local probes and fails the whole LAN on the day it takes
  over. Exempt both (05-router.md §2).
- **Denying 53 and 853 does not address DoH**, which runs on 443. A control
  that does not cover the failure it is filed against produces the appearance
  of enforcement, which is worse than none.

Whether the ER7206 can express an outbound ACL on destination port at all is
unconfirmed (docs/gaps.md, item 12). So is whether its "DNS Override" feature
exists on this unit. TP-Link gates it on Omada Controller v5.15.20+ and matching
gateway firmware, and the ER7206 V1's newest firmware recommends Controller
5.13. Neither is a step you can follow yet.

### 2.3 Does it go through the VPN?

No, on every reading. **No LAN device egresses through any tunnel in this
design.** The media stack's VPN covers its download containers, on a different
machine.

| Reading | Answer |
|---|---|
| wg-easy on the Pi | wg0 is *inbound* remote access with no upstream tunnel. A peer's full-tunnel traffic exits via the home connection through the router: the same exit address the TV already uses. Routing the TV into it would change its exit address by exactly nothing |
| gluetun on the media VM | its guarantee is namespace sharing (`network_mode: service:gluetun`), which is why it is a structural kill switch rather than a firewall rule. Physical hardware cannot join a container's namespace. Reproducing it means a tunnel container, a kill switch and policy routing. This tree contains no `ip rule`, no fwmark and no secondary routing table |
| the router's own VPN | already rejected (docs/decisions.md, Rejected: the router's own VPN) |
| a VPN app on the TV | breaks the TV's primary function, even with an Australian exit. Netflix documents that it serves a VPN only the titles it holds worldwide rights to, or refuses it (E106). ABC iview documents that a VPN, even one set to Australia, may stop it establishing your location |
| **the TV reachable *over* the inbound VPN** | no: a peer reaches nothing at home directly, so a phone abroad can neither reach the TV's control API nor cast to it. A peer reaches Jellyfin itself, through `media.${DOMAIN}` |

A VPN app on the TV also collides with the AdGuard half of the same question.
Resolve at home while egressing through a provider, and you have exactly the
leak pattern the media stack's resolution through its tunnel exists to prevent
(docs/decisions.md, The media stack resolves through the commercial tunnel). The
tunnel hides the traffic while every hostname is resolved from the home address.
Resolve through the tunnel instead, and you lose the `*.${DOMAIN}` rewrite.
`media.${DOMAIN}`, whose zone publishes no records at all, does not resolve, so
Jellyfin, deliberately not public, becomes unreachable.

And the repository has already decided this question one layer down:
docs/04-services.md excludes Jellyfin from the tunnel because playback "needs to
be reachable and serve at line rate. Sending playback through a commercial VPN
would be pointless and slow". A television is the client end of that stream.

**The arrangement the question is reaching for does exist, for phones.** A
roaming WireGuard peer egresses through a tunnel *and* resolves through AdGuard
(allowed IPs `0.0.0.0/0` with AdGuard as its DNS: the peer defaults wg-easy is
seeded with). It works because the peer is a general-purpose computer that can
run a WireGuard client and because it is *away* from the home network. A
television inside the house has nothing to gain from a tunnel that terminates in
the same house.

### 2.4 What isolating it would actually cost

Every item here is a consequence of the TV's address leaving `${LAN_SUBNET}`.
None of them is hypothetical.

1. **Jellyfin returns 403.** `lan-only` is exactly `${LAN_SUBNET}` and
   `${WG_SUBNET}`, and `media.${DOMAIN}` carries `chain-internal-sameorigin`.
   **Do not fix this by adding the segment to `lan-only`**: that one line hands
   the TV every `chain-internal`, `chain-internal-sameorigin`,
   `chain-household`, `chain-household-sameorigin`, `chain-personal`,
   `chain-identity`, `chain-identity-admin` and `chain-authenticated` route. The
   recovery tools are on `home-only`, and §2.1's split keeps Dozzle, Proxmox and
   the \*arr UIs out of it too. That narrows the blast radius without removing
   the objection. The correct fix is a separate `ipAllowList` on
   `chain-internal-sameorigin`, which the `jellyfin` router alone is on. Note
   what that drags with it: `validate.sh`, which holds that chain to
   `chain-internal`'s composition but for its frame header, README's chain list,
   AGENTS.md §4's table and docs/02-networking.md's chain tables all change
   together.
2. **The TV becomes bannable, and the ban takes its DNS with it.** The new
   subnet is outside `whitelists.yaml.tmpl` and outside `clientTrustedIPs`. A
   TV app hammering a 404 can earn a CrowdSec decision. The host bouncer drops
   it in the kernel ahead of the gateway tables, so the TV loses DNS and
   Jellyfin together while the query log shows nothing. Either add the segment
   to both files or decide deliberately that it is bannable.
3. **Discovery ends, permanently.** There is no mDNS reflector, no Avahi, no
   SSDP relay and no IGMP proxy in this deployment (docs/decisions.md, No mDNS
   or SSDP reflector at any routed boundary). One is reconsidered only as part
   of a segmentation plan that says which services may cross, and in which
   direction. Casting, AirPlay, DLNA, Spotify Connect, vendor remote apps,
   Wake-on-LAN (an L2 broadcast) and Jellyfin's own client auto-discovery (UDP
   7359) all die at a routed boundary. A unicast permit does not restore them,
   because the discovery packets never arrive. The TV must then be pointed at
   `https://media.${DOMAIN}` by hand. That name resolves only because of
   AdGuard's rewrite, so the TV's media path acquires a hard dependency on the
   gateway's DNS for a server that is not on the Pi. The standby holds the same
   rewrite, but it answers `${PI_LAN_IP}`. Jellyfin is reached through Traefik
   on the Pi, so a Pi outage stops playback either way.
4. **Reachability over WireGuard is not what changes**: a peer already
   reaches no LAN device directly (§2.3's last row).
5. **The TV is probably dual-homed.** A television on ethernet still has the
   Wi-Fi passphrase saved from setup, on a different MAC address. A
   reservation, a source-scoped ACL and a port PVID each cover one interface.
   Move the ethernet port into a VLAN and the TV may simply associate to the
   SSID and be back inside `${LAN_SUBNET}`, with the segment looking correct
   and enforcing nothing. **Forget the Wi-Fi network on the TV, and verify it
   has.** This is free and it is a prerequisite for every other step.
6. **DHCP.** A television can take a reservation, so this is survivable for the
   TV. But nothing in this deployment serves DHCP, and nothing can be made to.
   AdGuard is bridge-networked with only 53/tcp+udp published, and its DHCP
   server requires host networking. That would lose `gw_dns` and its
   `172.28.1.53` upstream. It would move its DNS from `forward` to `input`,
   where `iifname "${DMZ_IF}" drop` kills the DMZ's DNS. And it would lose the
   address on `gw_edge` that Traefik's route to it dials. The standby is no way
   round it either: it is bridge-networked the same way and deliberately serves
   no DHCP. This is the fact that gives the TV and the vacuum different answers.

### 2.5 If you segment it anyway: who routes the segment

**Never VLAN 20.** The DMZ is one flat layer-2 segment: intra-subnet traffic is
switched and never enters the `forward` chain. So no rule in `gateway.nft` can
separate a TV from `${DMZ_WEB_HOST}` and `${DMZ_API_HOST}`. The TV would reach
`http://${DMZ_API_HOST}:8080` directly, with no Traefik, TLS, rate limit,
CrowdSec or AppSec. Nor would Authentik stand in front of the
`chain-authenticated` backend. It would also make the TV bannable in CrowdSec,
as every DMZ host is. And it would carry VLAN 20 over the Omada switch's uplink
to the TV's port, moving the DMZ's physical perimeter out of the cupboard.
`validate.sh` cannot see any of this. Invariant 3 checks that no route answers
the internet, never who else shares the DMZ's VLAN.

That leaves a genuine trade rather than a rule. The fork is not "segment or
not", which is settled above as not yet. It is *who routes it*, if one is ever
built. Neither column is the safe one:

| | Router-routed | Pi-routed (a fourth leg) |
|---|---|---|
| Where the policy lives | ER7206 ACLs: not in git, rendered, validated or backed up. Implicit-permit, so a failure is silent-open. Re-pushed on an Omada re-adoption | `gateway.nft.tmpl`: in git, rendered from `.env`, applied through `dmz-setup.sh` with its 120-second auto-revert |
| DHCP | the router serves it | nothing does. Hand-address the TV |
| Throughput | never touches the Pi | internet video crosses the Pi's single 1 GbE interface twice. Jellyfin already does today, because Traefik proxies it |
| Availability | TV keeps working when the Pi reboots (bar DNS: the standby's firewall answers only `${LAN_SUBNET}`, so a segment gets no failover without a rule there too) | the Pi becomes a packet single point of failure for the household's most-used appliance |
| The ordering trap | does not arise | a per-segment drop written below the container-bridge `oifname` accept silently never matches, and `nft -c` cannot catch it because nftables accepts an `iifname` for an interface that does not exist |

The router-routed option is the smaller change, and the recommended one *if* a
segment is built. But the Pi-routed option is the only one of the two in version
control at all. And the DMZ carries the identical unchecked-ordering weakness,
with 05-router.md §9's empirical checklist as the mitigation. That precedent,
not a prohibition, is what a Pi-routed segment would have to follow.

**Building one takes the menu action 05-router.md §4 forbids for VLAN 20.**
Creating a *network* on the ER7206 (a VLAN ID with its own subnet, gateway
address and DHCP scope) is **required** for a TV segment. For VLAN 20 it
silently voids every DMZ rule in `gateway.nft`. Same operation, opposite
requirement. The failure is invisible. Check which VLAN ID is in the field
before saving.

**The Pi still needs rules even when the router routes the segment.** Traffic
from a router-routed VLAN arrives on `${LAN_IF}` and matches none of the
`iifname "${DMZ_IF}"` rules. The container-bridge `oifname` accept takes it, so
it reaches *every* published container port. Squid's TCP handshake completes and
`http_access allow lan` refuses at layer 7, which `nc -vz` never sees. Mirror
the DMZ's shape, above the container-bridge accept. Put it above the drop of
callers from outside the LAN too, which would otherwise take a subnet it does
not know for the internet and refuse it Traefik:

```
iifname "${LAN_IF}" ip saddr <TV_SUBNET> ip daddr @docker_nets ct status dnat udp dport 53 accept
iifname "${LAN_IF}" ip saddr <TV_SUBNET> ip daddr @docker_nets ct status dnat tcp dport 53 accept
iifname "${LAN_IF}" ip saddr <TV_SUBNET> ip daddr @docker_nets ct status dnat tcp dport { 80, 443 } accept
iifname "${LAN_IF}" ip saddr <TV_SUBNET> ip daddr @docker_nets ct status dnat udp dport 443 accept
iifname "${LAN_IF}" ip saddr <TV_SUBNET> ip daddr @docker_nets counter drop
```

The IoT network of [09-iot.md](09-iot.md) has its own version of these, rendered
from `IOT_SUBNET` as `iot.nft` (09-iot.md §7). It admits DNS alone, since
nothing in it is a Traefik client, and drops everything else it would have the
Pi forward. `make validate` walks it. A TV segment would deserve the same, a
variable and a chain of its own, rather than the lines above pasted into
`gateway.nft.tmpl`.

The router-side deny list has one rule readers omit: the router holds the static
route `${DMZ_SUBNET}` via `${PI_LAN_IP}`. On the Pi, `gateway.nft`'s
`iifname "${LAN_IF}" oifname "${DMZ_IF}" ip saddr @lan_nets accept` admits only
`@lan_nets` into the DMZ, so a TV segment outside `${LAN_SUBNET}` is refused
there. Keep an explicit deny for `${DMZ_SUBNET}` on the router anyway, so that
the DMZ does not depend on one rule. A network-typed selection misses it,
because it is a static-route destination and not one of the router's own
networks. And never let the segment in by adding it to `lan_nets`, which also
widens the anti-publish drop's notion of the LAN.

And be honest about coverage: under a router-routed VLAN, **nothing on the Pi
backstops TV → `${PROXMOX_HOST}` or TV → any LAN host.** That direction never
traverses the Pi. Only 22 and 51821 (`input`, `@trusted_admin`) and, once the
rules above exist, the container ports have a genuine second layer.

### 2.6 A non-security reason to separate it

"Its own network" is also the natural unit for the ER7206's Bandwidth Control
(05-router.md §6). Capping the TV so a 4K stream does not ruin a video call is a
legitimate household reason to separate it. It needs no deny rule at all, and is
unrelated to everything above. If that is the actual motivation, say so: it
changes which parts of §2.5 matter.

### 2.7 The cheap controls, in order

1. **Forget the Wi-Fi network on the TV.** Free, and a prerequisite for
   everything else (§2.4.5).
2. **Turn ACR / viewing information off in the TV's own settings.** No menu path
   is named here because it differs across Tizen, webOS, Android TV and Google
   TV and none has been confirmed. Treat it as unverifiable vendor compliance:
   take it, since it is free, but do not count it as an enforced control.
   Re-check it after any TV firmware update or factory reset. Nothing here would
   notice it being restored.
3. **Reserve its address on the router** and make the AdGuard measurement in
   §2.2.
4. **Set `${ADMIN_SUBNET}`** to the range you administer from. The `lan-only`
   split in §2.1 is already applied. The variable is what makes it mean
   anything. Reserving your machines into the range is not enough on its own:
   a reservation puts *your* devices inside it and keeps nothing else out, so
   the range must also be excluded from the router's DHCP pool
   (05-router.md §1). Otherwise the next device to take a lease is an
   administrator.
5. **Confirm nothing is forwarded to it**: 05-router.md §3's table is still
   the whole NAT list, with UPnP and "DMZ host" off.
6. **Consider not networking it at all.** The cheapest and most effective
   control for a TV's telemetry, its ACR, its listening services and its
   unpatched web server is to not give it an address: no cable and no
   passphrase. Drive the panel from a small streaming box you can actually
   update, which is also a better Jellyfin client. It is the only option on this
   page that is provable with a check that cannot be faked: no lease, no ARP
   entry, no queries and no address in the TV's own settings.

---

## 3. The downstream Wi-Fi router

An Omada EAP723 replaces it. Adopted by the Omada controller on the apps VM, it
bridges the household's SSID onto VLAN 1 and the work network's onto VLAN 40,
and it meets §3.7's list (10-work-devices.md §5). The downstream router retires
once the EAP723 is shown to cover the house. Until then this section applies to
it, and §3.6's checks and §4 apply to the EAP723's household SSID as well.

### 3.1 First establish what it is

Everything turns on one fact, and the cable tells you before any command does:
**WAN-to-LAN means it is routing. LAN-to-LAN means it is bridging.** Confirm
from a laptop joined to its Wi-Fi:

```bash
ip -4 addr        # an address inside ${LAN_SUBNET} -> already bridged
ip route          # default via the Wi-Fi box, on a foreign subnet -> router/NAT mode
```

Also record what nobody has written down: its make and model, and whether it is
a mesh kit or the ISP's own box. The household's main Wi-Fi router has a router
port of its own, beside the Pi, the Proxmox host and the Omada switch's uplink
(05-router.md §4), so that port alone decides its VLAN: VLAN 1 untagged, and a
member of nothing else.

### 3.2 The decision

**Put it in access-point / bridge mode and manage it as a radio, not as a
network.** One SSID. Every wireless device becomes an ordinary LAN client with a
DHCP reservation. The phones stay on it. The appliances go on the IoT network of
[09-iot.md](09-iot.md) (docs/decisions.md, Appliances live on an IoT network the
router routes).

```mermaid
flowchart TB
  W(["a phone, the vacuum, a guest's laptop"]) --> BOX{"what is the box doing?"}

  BOX -->|"routing and NATting<br/>(out of the carton)"| NAT["one source address for everything behind it:<br/>the box's own"]
  BOX -->|"bridged, but the DNS relay<br/>was left on"| RLY["frames pass through untouched,<br/>but QUERIES are re-sourced by the box"]
  BOX -->|"bridged, relay and<br/>DHCP both off"| BR["every device is an ordinary<br/>${LAN_SUBNET} member"]

  NAT --> N1(["AdGuard, Traefik, CrowdSec and Vector<br/>all see one client. Per-device filtering,<br/>per-device attribution and per-device<br/>banning collapse together"])
  RLY --> R1(["AdGuard sees one client, while Traefik and Vector<br/>still see the real address. Only the DNS half<br/>collapses, which is why this is the step<br/>most often skipped: nothing looks wrong"])
  BR --> B1(["a reservation, a $client rule and a<br/>ban can each name one device"])

  BR -.->|"but if its DHCP server is left on too"| DHCP(["two servers answer first-response,<br/>and internal name resolution goes intermittent<br/>for whichever devices lease from the wrong one"])
```

The three states are not degrees of the same thing. Full NAT collapses
everything the deployment attributes by source address. A leftover DNS relay
collapses only AdGuard's view and leaves every other log correct. That is
precisely why it survives a bridge-mode conversion that otherwise went right.

| Step | Why |
|---|---|
| AP / bridge mode | see §3.3 |
| DHCP server **off** | exactly one DHCP server exists on `${LAN_SUBNET}`, and it is the ER7206 |
| DNS forwarder / relay **off** | the step most often skipped. It collapses AdGuard's per-client view exactly as NAT does, with nothing to indicate it |
| UPnP/IGD **off** | a device behind it must not be able to open a path without being asked |
| remote/WAN management **off** | as for the ER7206 |
| any VPN client or server **off** | a VPN-client SSID is a second egress policy with no kill switch, on hardware this repository neither renders nor validates. A VPN server is the second remote-access path 05-router.md §7 rejects |
| client or AP isolation **off**, and the 5 GHz radio as [11-vr-streaming.md](11-vr-streaming.md) §2 sets it | the Quest streams SteamVR from the household's computers over this radio, and isolation stops it finding them |
| static management address, reserved on the ER7206 | the same arrangement §1 of 05-router.md uses for the Pi, and for the same reason |
| uplink port untagged VLAN 1, **not** a member of VLAN `${DMZ_VLAN_ID}` | a consumer AP is a transparent layer-2 bridge. A port left tagged for VLAN 20 puts wireless clients inside the DMZ with a passphrase as the only barrier |
| passphrase known to the household alone, and **rotated if it is ever shared** | there is no guest access (docs/decisions.md, No guest access). Whoever holds the passphrase is a `${LAN_SUBNET}` member with everything §1's table grants. Changing it on the AP, then on every household device, is the only way to take that back |

Two practical notes. On most consumer hardware **the mode change
factory-resets the unit**, so record the SSID and passphrase first and re-enter
them afterwards: dozens of devices then re-associate without anyone walking
the house. And once bridged its WAN port is unused: label it, or something gets
plugged into it.

### 3.3 What bridging buys, and what it costs

Bridging buys **attribution**. In router/NAT mode every device behind the box
collapses to one source address in AdGuard's query log, in Traefik's access log
and in Vector's archive. That address is inside `${LAN_SUBNET}`, so `lan-only`
passes and the CrowdSec whitelist covers it. Nothing fails. You simply stop
being able to tell which device did anything.

AdGuard's rate limit is per device only by a setting. `ratelimit` (20 queries
a second by default, 1000 here) buckets clients by masked prefix rather than by
address. `ratelimit_subnet_len_ipv4` defaults to 24, which puts every device in
`${LAN_SUBNET}` in one budget whether the downstream box NATs or not. It is 32
here, so the limit is per address. Bridging is what makes an address a device.
`adguard-setup.sh` holds both (01-install.md, Post-install), the sync mirrors
them to the standby and `make smoke` checks them. The limit applies to UDP
only, so a client that falls back to TCP is not limited at all.
`ratelimit_whitelist` exempts the addresses it lists
(`internal/dnsforward/config.go` at the pinned release). List only a host that
resolves for many devices, never a range.

The box may also be advertising itself as resolver to its clients. Whether that
bypasses split horizon depends on the model: a box that forwards to the resolver
its WAN lease supplied still reaches AdGuard, and the only casualty is
attribution. A box with a hardcoded or ISP resolver loses the `*.${DOMAIN}`
rewrite as well. Prove which with `nslookup traefik.${DOMAIN}` from a device on
that SSID, and read the `Server:` line: `${DNS_VIP}` is right, and the box's own
address is the relay. A relay also cuts its clients off from the failover, since
what happens when the Pi's AdGuard stops depends on where the box forwards.

Bridging costs the incidental inbound barrier the downstream NAT provided. Every
wireless device is now individually inside `${LAN_SUBNET}` and therefore inside
every enumeration in §1. That is the trade, stated plainly: legible logs and one
fewer undocumented policy, in exchange for a larger trusted set. The `lan-only`
split in §2.1 is what pays most of it back.

One capacity consequence: every wireless device now takes a lease from the
ER7206. 05-router.md §1 specifies the pool only by what it excludes, and says
nothing about its size. A default pool, forty devices and phones cycling
randomised MACs per SSID will exhaust it. The symptom looks like flaky Wi-Fi.

### 3.4 Why not the obvious alternatives

**Double NAT as the boundary: rejected.** A consumer router filters WAN→LAN and
passes LAN→WAN, and it does not know its WAN is your trusted LAN. So the
direction nobody needed is blocked, and the one that matters is wide open. It is
masqueraded to a single address that inherits `lan-only`, `@trusted_admin`'s SSH
and 51821 grants (unless `TRUSTED_ADMIN_NARROW=1` keys that set on
`${ADMIN_SUBNET}`, §2.1), `@lan_nets`'s reach into every DMZ host, Squid's
`allow lan`, `clientTrustedIPs` and the CrowdSec whitelist. The ER7206 cannot
filter it either: that address and the Pi are on one subnet, so the traffic is
switched and never routed. The genuine fault is the WAN's placement inside
`${LAN_SUBNET}`, which is why the answer is bridge mode rather than a different
NAT arrangement.

**A guest SSID as the IoT boundary: rejected.** Both of its plausible shapes are
bad, and which one you have is unverifiable from here. Suppose the guest bridge
blocks private-to-private traffic. TP-Link documents that verbatim for its Omada
access points, naming all three RFC1918 ranges, but nowhere for its consumer
routers, whose manuals say only whether guests may "access your local network".
Then the vacuum cannot reach `${PI_LAN_IP}:53` and loses AdGuard, stripping
filtering from the device trusted least. If it is station isolation only, there
is no boundary against the wired LAN at all. Vendor documentation for several
likely vendors also says guest isolation loses effect in AP/bridge mode, or that
forcing it on leaves guest clients with no lease and no internet. Writing "the
vacuum is isolated" into this repository on the strength of a checkbox label is
the failure AGENTS.md §6 names (docs/decisions.md, Rejected: a guest SSID or a
downstream NAT as the IoT boundary).

**Isolating the phones: rejected, and backwards.** Phones are the onboarding
tool for every IoT device in the house and the client for mDNS and SSDP
discovery. Isolating them ends casting, AirPlay, AirPrint and local smart-home
control. It also forces the vacuum's control entirely through the vendor cloud,
increasing dependence on the risk segmentation was meant to reduce. Isolate
untrusted appliances, if anything is isolated at all.

**A VLAN-capable AP for the appliances: not needed.** They have a network of
their own, with an old router bridging one radio on an untagged access port,
which reaches the same place (09-iot.md). The EAP723 carries the household's and
the work network's SSIDs (§3.7).

### 3.5 The vacuum

Its dominant risks are vendor telemetry, cloud-account compromise and
conscription for outbound abuse. None of them is touched by any SSID
arrangement. What does touch the first is AdGuard, which is why a guest bridge
that blocks it makes things worse.

It belongs on the IoT network. 09-iot.md §8 has its settings and onboarding. Two
things to know before writing policy for it:

- **Its control path is the cloud.** Blocking its telemetry often breaks the
  app, and the realistic outcome of that is somebody disabling filtering for the
  whole house on a Sunday. Make the exception per client instead. AdGuard takes
  a `$client` or `$ctag` modifier in **Custom filtering rules**, and a
  persistent client can have filtering turned off entirely. What it cannot do is
  enable one blocklist for one client. Filter lists are global, and the
  per-client fields are the filtering, parental, safe-browsing and safe-search
  toggles, blocked services, upstreams and tags. So the reservation buys a
  rule-level lever, not a per-device list. The vacuum's lever is pulled the
  other way: every name is refused its address but Roborock's and the time
  servers', which the robot's cloud and clock need. The phones running the app
  are untouched (09-iot.md §8.3).
- **Onboarding needs layer 2.** Setting up a new device generally requires the
  phone on the same segment, over SoftAP or Bluetooth. Any future IoT segment
  needs an onboarding procedure written next to it, or the segment gets
  dismantled the first time something is replaced.

Give it a DHCP reservation so its query-log identity is stable, and check for a
full day that queries actually appear.

### 3.6 Managing it over time

"How should it be managed" has an ongoing reading, and it is the part with no
answer in this repository today:

- **Who administers it, and where does its password live?** There is no place.
  `.env` is the only secret store and it belongs to the Pi. `backup.sh` archives
  the Podman volumes, the Authentik dump and `.env`. Of the router it takes only
  the export put beside them (05-router.md §11), and of the AP nothing at all.
- **Firmware updates re-verify nothing automatically.** An update or a factory
  reset can restore router mode and its DHCP server, and the failure is silent:
  everything keeps working and attribution quietly stops. Re-run §4's Wi-Fi
  block after every one.
- **It is one more device holding configuration this repository cannot render or
  validate.** AGENTS.md §9 lists it beside the edge router.

### 3.7 If a real IoT boundary is later wanted

It is wanted, and [09-iot.md](09-iot.md) is the plan: the router-routed option
of §2.5, one bridged radio on an untagged access port and no reflector, since
every device that is discovered stays on the LAN. What follows is the
requirement it was built against.

The requirement is an access point that:

- bridges, and holds no address in any client VLAN.
- runs no DHCP server and no DNS relay.
- terminates no tunnel.
- offers per-SSID 802.1Q tagging with a trunk uplink.
- offers a 2.4 GHz SSID without forced band steering, and WPA2 as well as WPA3:
  many IoT devices support neither 5 GHz nor WPA3.
- administers locally with the WAN down.

Per-SSID tagging buys ports and radios, not security: one bridged radio per
segment on an untagged access port reaches the same place. And the real
decision is not the hardware: it is where those wireless VLANs terminate. On
the ER7206 means policy this repository cannot validate. On the Pi means
clients it cannot serve DHCP to.

The plan decides discovery as well. A reflector for mDNS and SSDP is
reconsidered with it and never on its own (docs/decisions.md, No mDNS or SSDP
reflector at any routed boundary). Without one, casting and every other
discovered service stop at the new boundary (§2.4).

The household's EAP723 meets the list in standalone mode, and carries the
household's and the work network's SSIDs. The IoT network keeps a radio of
its own, an old TP-Link router on an untagged access port (09-iot.md), so
the segment trusted least never shares a configuration with the household's.

---

## 4. Verification

### The television, as it stands today

```bash
# From a LAN client
nslookup media.${DOMAIN}            # Server: ${DNS_VIP} -> ${PI_LAN_IP}
```

- Make §2.2's measurement, with its positive control. **Queries must appear.**
- Play a title from `media.${DOMAIN}` on the TV. Success confirms that the
  AdGuard rewrite, `chain-internal`, `lan-only` and the media VM's accept for
  the Pi are all lined up. It is also the before-measurement for any later
  segmentation, because this is the exact path segmentation breaks.
- In the TV's network settings, confirm the Wi-Fi network is forgotten.
- On the router, read the NAT / Virtual Server list: only the rows in
  05-router.md §3, none pointing at the TV, UPnP and "DMZ host" off.
- After turning ACR off, watch the query log for that client for an hour.
  Domains still appearing but blocked means the TV is still fingerprinting and
  only DNS is stopping it. Domains disappearing means the toggle worked. These
  are different states.

State honestly what cannot be tested: **no check in this repository can prove a
LAN device is not also using a hardcoded DoH endpoint.**

### The Wi-Fi router

```bash
# From a wireless client, all of it at once: membership, one layer-2 hop, one
# DHCP server, one resolver, the rewrite, filtering and the chain split
./scripts/client-check.sh                    # after: eval "$(ssh pi 'cd /opt/selfhost/gateway && make -s client-env')"

# The same things by hand
ip -4 addr                                   # an address inside ${LAN_SUBNET}
nslookup traefik.${DOMAIN}                   # -> ${PI_LAN_IP}, and the Server: line must be ${DNS_VIP}
sudo nmap --script broadcast-dhcp-discover -e <iface>   # one offer, from ${ROUTER_IP}

# From the Pi, while that client pings ${PI_LAN_IP}
sudo tcpdump -ni ${LAN_IF} icmp              # source must be the client's own address
```

With `TRUSTED_ADMIN_NARROW=1`, the Pi refuses `ssh pi` from a client outside
`${ADMIN_SUBNET}`, the one that must prove `chain-admin` refuses the LAN. Run
`make -s client-env` on the Pi instead, and paste what it prints into that
client's shell in place of the `eval`.

The tcpdump is the decisive test: it reads the source address rather than the
reply, so the `input` chain's blanket ICMP accept cannot make it pass
spuriously. If every wireless device shows the same address, the box is still
translating or still relaying DNS.

- In AdGuard, **Top clients** must list wireless devices separately. One address
  accounting for the whole house means NAT or a DNS relay is still in play. Note
  the wrinkle: iOS 14+ and Android 10+ use a randomised per-SSID MAC address by
  default, so a phone's address is not the one on any label and has to be read
  off the device or its current lease. On WPA2 or WPA3 it is stable (Apple
  defaults to Fixed, Android's randomisation is persistent and survives
  forgetting the network), so a reservation holds once made. It breaks on a
  factory reset, on "reset network settings" and on open or weak SSIDs, where
  Apple rotates the address every two weeks.
- On the router, read the VLAN membership of the main Wi-Fi router's port:
  untagged VLAN 1, not a member of VLAN `${DMZ_VLAN_ID}`. This is the one
  failure with no software mitigation.
- **These will succeed unless `TRUSTED_ADMIN_NARROW=1` (§2.1). They document
  what LAN membership grants, and are not checks that must fail:**

  ```bash
  nc -vz -w3 ${PI_LAN_IP} 22
  nc -vz -w3 ${PI_LAN_IP} 51821
  nc -vz -w3 ${PROXMOX_HOST} 8006
  curl -so /dev/null -w '%{http_code}\n' https://traefik.${DOMAIN}
  ```

  With `TRUSTED_ADMIN_NARROW=1`, the first two time out from a client outside
  `${ADMIN_SUBNET}` and connect from inside it: the switch's proof from the LAN.
  `curl -sI https://pve.${DOMAIN}` and `curl -sI https://logs.${DOMAIN}` from a
  client outside `${ADMIN_SUBNET}` must return 403, and the same two from a
  machine inside it must not. That pair is the §2.1 split's proof. Both halves
  are needed: a one-sided check cannot tell an allowlist from a missing route.
  The router is `pve`, not `proxmox`.

**Do not use `ping <another wireless client>` to test client isolation.**
Windows ships with inbound ICMP echo blocked on all three firewall profiles. So
a Windows target may not answer whether isolation is on, off or absent from the
firmware. The result is uninterpretable in the other direction too. Non-Windows
clients answer, and Windows answers once File and Printer Sharing is enabled.
That is normally the default on a Private network, and home Wi-Fi is a Private
network. It is the same vacuous-test pattern 05-router.md §9 closes with. Bind a
listener (`python3 -m http.server 8080`) on a second client and probe that port
instead.

### If a TV segment is ever built

Test from a laptop patched into the TV's port with that PVID. A television has
no shell.

- Must work: an address in the new subnet, and the default route via the
  router's leg **in that subnet** (a router-routed segment requires the router
  to hold an address in it: 05-router.md §4's no-address rule is VLAN 20's
  alone). `nslookup traefik.${DOMAIN}` must answer `${PI_LAN_IP}`, and
  `curl -sI https://media.${DOMAIN}` must return 200 or 302.
- Must fail: `nc -vz -w3 ${PROXMOX_HOST} 8006`, `nc -vz -w3 ${DMZ_WEB_HOST} 80`
  and `nc -vz -w3 ${PI_LAN_IP}` on 22, 3128 and 51821. Use TCP probes, not ICMP:
  a router ACL matches by service, so an ICMP-only probe can pass against a rule
  that permits TCP.
- Then the check that separates the two layers: temporarily disable the
  router's catch-all deny and re-run them. Only 22 and 51821 (and the
  container ports, once §2.5's rules exist) must still fail. Everything else
  passes on the router's ACLs alone, and should be recorded as untested if this
  step is skipped.
- After any router firmware upgrade or Omada re-adoption, re-run every failing
  check. Adoption re-pushes the controller's configuration, so a hand-made ACL
  is exactly the thing that does not survive. Its loss is silent: the segment
  keeps working and stops isolating.

---

## 5. What none of this can enforce

- **Which resolver a LAN device uses.** The Pi is not the LAN's default
  gateway. That traffic never crosses it. The advertised resolver is compliance
  from a cooperative client, and so is the failover: `${DNS_VIP}` moving to
  the standby helps exactly the devices that were using it.
- **DNS-over-HTTPS, at all.** An IP-literal endpoint makes no bootstrap lookup.
  Separating DoH from ordinary HTTPS on a shared CDN address needs SNI
  inspection, on a Pi that LAN traffic does not cross. Interception is refused
  (docs/decisions.md, Squid caches plain HTTP alone), and so is drawing LAN
  traffic through the Pi (docs/decisions.md, Rejected: a transparent or LAN-wide
  cache).
- **Anything held on the router or the AP.** `make validate` passes identically
  whether an ACL exists, is correctly ordered or was silently re-pushed away.
  Those settings are also not in `backup.sh`.
- **Telemetry, by any network control available here.** Segmentation does not
  touch the risk most people buy it for.
- **Membership of `${LAN_SUBNET}`.** §1's enumerations key on it, and nothing
  records or detects who joins.

Two failure modes are worth expecting rather than diagnosing from scratch:

- An allowlist-shaped egress rule that omits NTP leaves a device with a drifting
  clock and TLS failures in every app.
- Most TVs and IoT devices decide "the network is broken" by fetching a vendor
  connectivity-check URL. A blocklist covering that hostname disables the
  device's apps in a way indistinguishable from a dead network.

Both belong in the operator's head before the first blocklist complaint arrives.
