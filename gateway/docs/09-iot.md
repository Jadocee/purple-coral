# The IoT network: a second access point, for appliances

The household's appliances belong on a network of their own: a second Wi-Fi
router, run as an access point, carrying the Roborock Qrevo and anything like it
(docs/decisions.md, Appliances live on an IoT network the router routes). The
access point is an old TP-Link dual-band router, already on the Omada switch.
The network is not built yet, so until the switch's VLANs are set the access
point and its appliances are on the LAN (§6). The Omada EAP723 carries the
household's and the work network's SSIDs, and none of this segment's
([10-work-devices.md](10-work-devices.md) §5). This page is how to build the
segment so that it isolates something, and how to prove it does. It follows
[06-segments.md](06-segments.md) §3.7: the ER7206 routes the segment but never
VLAN `${DMZ_VLAN_ID}`, and the access point bridges.

The short answers:

- **Shape.** A new VLAN with its own subnet, routed by the ER7206, which also
  serves its DHCP. The old TP-Link router runs as an access point on one
  switch port that carries that VLAN untagged and nothing else, its DHCP
  server and DNS relay off.
- **The boundary is three router rules**, in order: permit DNS to AdGuard,
  deny the LAN, deny the DMZ. They are stateful, so the LAN can still open a
  connection into the segment and get its replies.
- **AdGuard works with no change on the Pi. `IOT_SUBNET` confines the rest.**
  The router hands the segment `${DNS_VIP}`, and the Pi's firewall already
  admits the query. AdGuard sees each appliance's own address, because the
  router routes between the segments rather than translating. Name the segment
  as `IOT_SUBNET` in the Pi's `.env` and the standby's. The Pi then drops
  everything else it would forward from it, and the standby answers its DNS
  while it holds `${DNS_VIP}`. `make validate` checks the range (§7).
- **The vacuum** joins a visible 2.4 GHz WPA2 SSID with band steering off. Its
  control path is the vendor's cloud, so nothing it needs crosses the
  boundary. Once `IOT_VACUUM_HOST` names it, AdGuard lets it resolve
  Roborock's names and the time servers' and refuses it every other, while
  the phones keep the app as they are (§8.3).
- **The access point hangs off the Omada managed switch.** The router's four
  LAN-capable ports are full. An Omada managed switch on one of them carries the
  access point beside the LAN's wired devices, and its VLANs keep the two apart
  once they are set (§6). The TV stays on the LAN.
- **Then rotate the household passphrase.** The vacuum knew it, and until it
  changes a hostile appliance can simply rejoin the LAN.

This page writes VLAN 30 and `192.168.30.0/24`. Any ID but 1 and
`${DMZ_VLAN_ID}`, and any subnet that overlaps none of `${LAN_SUBNET}`,
`${DMZ_SUBNET}`, `${WG_SUBNET}` and `${DOCKER_SUBNET}`, works the same:
substitute yours throughout. `make validate` refuses a collision once the
subnet is `IOT_SUBNET` in `.env` (§7), and knows nothing of the segment
before. With failover off, `DNS_VIP` and `STANDBY_LAN_IP` empty in `.env`,
read `${PI_LAN_IP}` wherever it says `${DNS_VIP}`.

---

## 1. The design

```mermaid
flowchart TB
  NET(["Internet: the vendor's cloud, NTP, firmware"])

  subgraph RTR["TP-Link ER7206: routes VLAN 1 and VLAN 30, only switches VLAN ${DMZ_VLAN_ID}"]
    direction TB
    GW1["VLAN 1 gateway, ${ROUTER_IP}"]
    GW30["VLAN 30 gateway, 192.168.30.1<br/>the segment's DHCP, handing out ${DNS_VIP}"]
    ACL["three rules, stateful, in order:<br/>1 permit 53 to ${DNS_VIP} and ${PI_LAN_IP}<br/>2 deny ${LAN_SUBNET}<br/>3 deny ${DMZ_SUBNET}"]
  end

  subgraph LAN["${LAN_SUBNET}, untagged VLAN 1"]
    direction LR
    PI["the Pi: AdGuard"]
    REST["the TV, the PCs and the consoles on the Omada switch,<br/>Proxmox and its VMs, the main Wi-Fi router and its phones"]
  end

  subgraph SEG["192.168.30.0/24, VLAN 30, untagged on the access point's port alone"]
    direction LR
    AP["the old TP-Link router as an access point,<br/>192.168.30.2: no DHCP, no DNS relay"]
    VAC(["the vacuum: 2.4 GHz, WPA2"])
  end

  DMZ(["${DMZ_SUBNET}, behind the Pi, through the router's static route"])

  VAC --- AP --- GW30
  GW30 --> ACL
  ACL -->|"rule 1: DNS"| PI
  ACL -.->|"rule 2: denied"| REST
  ACL -.->|"rule 3: denied"| DMZ
  ACL -->|"everything else: out to the internet"| NET
  GW1 -->|"the LAN may open connections into the segment,<br/>and their replies come back"| GW30
```

| What | Value | Why |
|---|---|---|
| VLAN ID | 30 | not the LAN's 1, and not `${DMZ_VLAN_ID}`, which the router must only switch (05-router.md §4) |
| Subnet | `192.168.30.0/24` | outside every range in `.env` |
| The router's address in it | `192.168.30.1` | the segment's gateway and DHCP server. A router-routed segment requires one. The no-address rule is VLAN `${DMZ_VLAN_ID}`'s alone |
| DHCP pool | `192.168.30.100` to `192.168.30.199` | room below it for fixed addresses |
| The access point | `192.168.30.2`, reserved or static, outside the pool | its UI has one address to administer and to test |
| The vacuum | `192.168.30.20`, reserved | a stable identity in AdGuard's log, for a per-client rule |
| DNS handed out | `${DNS_VIP}` alone, secondary empty | as on the LAN, for the same reasons (05-router.md §2) |

What the segment can reach, and how many layers stand in the way, with
`IOT_SUBNET` set (§7):

| From the segment to | The router | The Pi or the host | Layers |
|---|---|---|---|
| the internet | permitted | not in the path | none, by design: it is what the appliances need |
| AdGuard, 53 on `${DNS_VIP}` or `${PI_LAN_IP}` | permitted, rule 1 | accepted: a published port, DNAT'd and admitted by `iot_forward` | none, by design: the appliances need DNS |
| the Pi's 22 and 51821 | denied, rule 2 | dropped: `trusted_admin` holds `${LAN_SUBNET}` at most | two |
| the Pi's 80 and 443 | denied | dropped by `iot_forward`, and callers from outside `lan_nets` never reach Traefik | two |
| the Pi's 3128 | denied | dropped by `iot_forward`, and callers from outside `lan_nets` never reach Squid | two |
| `${PROXMOX_HOST}`, its UI and SSH | denied | its firewall admits `${ADMIN_SUBNET}` and `${PI_LAN_IP}` alone (08-proxmox.md §8) | two |
| the standby | denied | its firewall answers nothing outside `${LAN_SUBNET}` but the segment's DNS, and that only once its own `.env` names `IOT_SUBNET` (§7) | two, and one for DNS at `${STANDBY_LAN_IP}` |
| the DMZ | denied, rule 3 | dropped by `iot_forward`, and only `lan_nets` is let into `${DMZ_IF}` | two |
| every other LAN device: the TV, phones, laptops, the household access point | denied | not in the path | **one, the router's** |
| the router's own UI, on either of its addresses | not covered by the three rules in standalone mode (§4.1). It answers `${ADMIN_SUBNET}` alone only where the firmware limits it (05-router.md §11) | not in the path | **one, where the firmware limits it, otherwise none** |
| another appliance in the segment | never sees it: switched inside the segment | not in the path | the access point's client isolation, if it has one |

Into the segment, the LAN is permitted and that is all. The DMZ's egress is
internet-only and wg0's peers reach no private address, both dropped on the Pi.
The media VM's Proxmox firewall lists the internet by public range, and nothing
on the router forwards into the segment from outside.

## 2. Why this shape, and not another

| Option | Verdict | Why |
|---|---|---|
| **The ER7206 routes a new VLAN. The router bridges it as an access point** | **chosen** | each appliance keeps its own address, so AdGuard, the router's client list and `make inventory` can name it. The boundary sits on the one device every packet crosses, and nothing changes on the Pi |
| The router keeps routing, its WAN on the new VLAN rather than on the LAN | the fallback, for a router with no usable access-point mode | the boundary is the same three rules, since the router's WAN address is inside the segment. The cost is attribution: AdGuard and the ER7206 see one client, that router's WAN address. Nothing names an appliance |
| The router routing, its WAN on the LAN, its own firewall dropping private destinations | last resort | its WAN address is inside `${LAN_SUBNET}` and inherits every grant 06-segments.md §1 lists. One lost rule on hardware nothing here renders fails open, silently |
| The router routing, its WAN on the LAN, nothing more | rejected | the downstream NAT of 06-segments.md §3.4: it filters the direction nobody needed, and the ER7206 cannot filter it, since its WAN address and the Pi share one subnet |
| A guest SSID on the household access point | rejected | where it isolates it also blocks `${PI_LAN_IP}:53`, taking AdGuard from the device trusted least. Where it does not, it isolates nothing (06-segments.md §3.4) |
| VLAN `${DMZ_VLAN_ID}` | rejected | one flat segment: an appliance would reach every DMZ host directly, past everything the Pi applies (06-segments.md §2.5) |
| A fourth leg on the Pi | rejected | nothing on the Pi serves DHCP, and an appliance cannot be addressed by hand from its app (06-segments.md §2.4) |

## 3. Before you start

The access point is the household's old TP-Link dual-band router. Record what
nobody has written down yet:

- its model, hardware version and firmware.
- whether TP-Link still publishes firmware for it.
- whether its mode change factory-resets it.
- which port of the Omada switch it hangs off. Label both ends of that cable.

An old router that no longer receives fixes is acceptable here and nowhere else.
In this segment its compromise reaches what the appliances already reach. On the
LAN it would hold every grant of 06-segments.md §1.

The ER7206 has four LAN-capable ports, and the Pi, the Proxmox host, the main
Wi-Fi router and the Omada switch's uplink fill them (05-router.md §4). The
access point hangs off that switch, which the work network of
[10-work-devices.md](10-work-devices.md) shares (§6).

The order of work, each step proved before the next:

1. Export the router's configuration, encrypted (05-router.md §11), so there
   is a way back.
2. Build the segment on the router (§4) and the access point (§5).
3. Prove it from a laptop (§10). Nothing has moved yet, so a mistake costs
   nothing.
4. Move the vacuum (§8), then any other appliance (§9).
5. Rotate the household passphrase (§11).
6. Export the router's configuration again.

## 4. The router

Creating a *network* (a VLAN ID with its own subnet, gateway address and
DHCP scope) is the operation 05-router.md §4 forbids for VLAN
`${DMZ_VLAN_ID}` on the same screen. Here it is required. Check which VLAN ID
is in the field before saving.

The labels below are those of TP-Link's FAQs 3309, 4025 and 4040 for its
business routers, and FAQ 3745 for Omada Controller, read rather than seen on
this unit. What each step must achieve is stated beside it, and §10 proves it.

### 4.1 Standalone

1. **Network > LAN**, *Add*: name `IoT`, VLAN 30, IP address `192.168.30.1`,
   mask `255.255.255.0`, DHCP server on, the pool from §1, Primary DNS
   `${DNS_VIP}`, Secondary DNS empty. IPv6 for it stays off, as for the LAN
   (05-router.md §1).
2. **Network > VLAN > VLAN**, edit VLAN 30. TP-Link tags a new LAN entry's
   VLAN on every LAN port, so prune it to one member: the Omada switch's
   uplink port (§6), egress **TAG**. Take it off the Pi's, the Proxmox host's
   and the main Wi-Fi router's ports. The member stays in VLAN 1, untagged,
   for the LAN devices on the switch's other ports.
3. **Network > VLAN > Port**: that port keeps PVID 1, since its untagged
   frames are the LAN's. The switch gives the access point's port PVID 30
   (§6). Only an access point on a router port of its own would take VLAN 30
   untagged there, PVID 30 and out of VLAN 1, so that no LAN broadcast
   leaves through it.
4. **Preferences > IP Group**: an entry and a group for each of `IOT`
   (`192.168.30.0/24`), `LAN` (`${LAN_SUBNET}`), `DMZ` (`${DMZ_SUBNET}`) and
   `RESOLVERS` (`${DNS_VIP}` and `${PI_LAN_IP}`).
5. **Preferences > Service Type**: `DNS`, TCP and UDP, destination port 53,
   unless the firmware already has one.
6. **Firewall > Access Control**, three rules. A smaller ID has the higher
   priority, so the permit takes the smallest:

   | ID | Policy | Service | Direction | Source | Destination |
   |---|---|---|---|---|---|
   | 1 | Allow | `DNS` | ALL | `IOT` | `RESOLVERS` |
   | 2 | Block | ALL | ALL | `IOT` | `LAN` |
   | 3 | Block | ALL | ALL | `IOT` | `DMZ` |

   TP-Link documents this one-way block for the ER7206 in standalone mode
   from firmware 1.2 on its V1 hardware: the blocked network cannot open a
   connection to the other, and the other can still reach it. Rule 3 is not
   redundant. `${DMZ_SUBNET}` is a static-route destination rather than one of
   the router's networks, so a rule naming the LAN never covers it, and the
   Pi's drop should not be the DMZ's only one.

   **The rules may not cover the router itself.** They govern what the router
   routes. A user of V1 firmware 1.2.3 reports a blocked VLAN still reaching the
   router's ping and login page at its gateway address, and the reply in
   TP-Link's community calls it a limitation of standalone access control,
   pointing to a controller where the page must be blocked. So in standalone
   mode the UI's own limit to `${ADMIN_SUBNET}` (05-router.md §11), where the
   firmware has one, is all that stands between an appliance and the login page.
   The two `curl` lines of §10.1 say whether it holds. If either answers, the
   page is one long password and the firmware's fixes away from every appliance
   in the segment: keep both current, or move to a controller.

### 4.2 Under an Omada controller

Not used: the household's Omada controller never adopts the router
(docs/decisions.md, An Omada controller for the access point and the switch).
This stays for a change of mind, which first needs a managed switch beside the
router (05-router.md §4, step 1).

Stateful gateway rules need Omada Controller 5.9 or later.

1. **Settings > Wired Networks > LAN**, *Create New LAN*: name `IoT`, purpose
   *Interface*, VLAN 30, gateway `192.168.30.1/24`, DHCP on with the pool from
   §1, DNS Server *Manual* with `${DNS_VIP}` (*Auto* hands out the gateway
   itself), IPv6 off.
2. **The port.** Under a controller, a network of purpose *Interface* is tagged
   only on the gateway LAN ports it is given, and a port's PVID can be changed
   on the gateway's own **Ports** page. But the default LAN stays untagged on
   every gateway LAN port and cannot be taken off one (TP-Link's FAQs 3157, 4073
   and 4279). A gateway port with PVID 30 would still send the LAN's broadcasts,
   untagged, to the access point and every appliance behind it, so no gateway
   port can be an access port for the segment alone. So the access point hangs
   off an 802.1Q switch, on a port whose profile has the IoT network as its
   native network and nothing tagged. A controller cannot hold VLAN
   `${DMZ_VLAN_ID}` to two gateway ports either, so the gateway's LAN ports
   carry nothing but a managed switch's uplink (05-router.md §4). Here that is a
   switch beside the router, holding the Pi, the Proxmox host, the main Wi-Fi
   router and the Omada switch's uplink.
3. **Settings > Profiles > Groups**: an IP group `DMZ` holding
   `${DMZ_SUBNET}`, and an IP-port group `RESOLVERS-53` holding
   `${DNS_VIP}/32` and `${PI_LAN_IP}/32` on port 53.
4. **Settings > Network Security > ACL > Gateway ACL**, three rules, this
   order:

   | Order | Policy | Direction | Protocols | Source | Destination | States Type |
   |---|---|---|---|---|---|---|
   | 1 | Permit | LAN→LAN | TCP, UDP | network `IoT` | IP-port group `RESOLVERS-53` | Auto |
   | 2 | Deny | LAN→LAN | All | network `IoT` | network LAN | Auto |
   | 3 | Deny | LAN→LAN | All | network `IoT` | IP group `DMZ` | Auto |

   *Auto* matches the new, established and related states. TP-Link's own example
   of this boundary is rule 2, exactly.
5. Leave the controller's mDNS service off, as at every routed boundary
   (docs/decisions.md, No mDNS or SSDP reflector at any routed boundary).

Where the firmware cannot express a port, permit the two addresses outright
in rule 1. To a source outside the LAN the Pi offers nothing more: AdGuard,
Squid's refusal, the WireGuard port the internet already reaches, and ping.

### 4.3 Optional: make AdGuard the segment's only resolver

On the LAN this cannot be enforced, because ordinary traffic never crosses the
Pi and the router's ability to filter it is unconfirmed (06-segments.md §2.2).
This segment's traffic crosses the router at every packet, so a fourth rule
below the permit can refuse every other resolver: source `IOT`, destination
anything, TCP and UDP 53 and 853, Block (standalone) or Deny, LAN→WAN
(controller). Its source is the segment, so it cannot catch the Pi's or the
standby's own recursion: the trap 05-router.md §2 warns of. Whether this
firmware expresses a port-scoped rule to the WAN is still unconfirmed
(docs/gaps.md, item 12). The `dig @1.1.1.1` line of §10.1 is what says. DNS over
HTTPS, on 443, stays out of reach here as everywhere.

## 5. The access point

| Setting | Value | Why |
|---|---|---|
| Operation mode | access point, sometimes called bridge mode | the router routes the segment. A second router inside it would translate every appliance to one address (06-segments.md §3.2) |
| DHCP server | off | one per segment, the ER7206's |
| DNS relay or forwarder | off | AdGuard must see each appliance, and a relay hides them behind the access point |
| Its own address | `192.168.30.2/24`, gateway `192.168.30.1`, DNS `${DNS_VIP}` | static, or reserved on the router. Its firmware checks resolve like everything else |
| SSID | letters, digits and hyphens, such as `home-iot`. Broadcast rather than hidden, and not the household's name | Roborock's pairing fails on unusual characters and hidden networks, and two SSIDs under one name would hand devices between segments |
| Radios | 2.4 GHz on. 5 GHz off, or under another name | the vacuum joins 2.4 GHz alone, and band steering under one name is the commonest pairing failure |
| Channel | 1, 6 or 11, fixed, at 20 MHz. Never the EAP723's 2.4 GHz channel | 2.4 GHz-only devices cope best with these, and neighbouring access points should not share a channel |
| Security | WPA2-Personal, AES | the Qrevo supports WPA2. WPA3-only and some transition modes refuse IoT clients. WEP and open networks are unsupported |
| Passphrase | long, random, the segment's alone | a device that learns it gains the segment and nothing else |
| WPS | off | it joins a device with no passphrase |
| Client isolation | on, if offered | appliances have no reason to reach one another. Turn it off only for a pair that needs it |
| Guest network | off | a second network on the same bridge, which no rule here names |
| UPnP, VPN client and server | off | as 06-segments.md §3.2 |
| Remote, cloud or app management | off | a second way in, secured by someone else |
| Admin account | renamed where the firmware allows. A long random password, in the password manager | its UI answers inside the segment, where no router rule sees the traffic |
| Management restricted to named devices | to your admin machine, if offered | the only control over who reaches that UI from inside the segment |
| Firmware | current before it goes in | its web UI is the one interface the appliances can always reach |
| Its LAN ports | unused, or used only for appliances meant for the segment. Labelled | in access-point mode they are bridged into VLAN 30 |
| Its WAN port | empty, labelled | some models use it as the uplink in access-point mode. Follow the manual, and leave nothing in the other |

On most consumer hardware the mode change factory-resets the unit, so set the
SSID and passphrase after it rather than before.

## 6. Where it plugs in, and the television

**The Omada switch carries it** (05-router.md §4). The router's four LAN-capable
ports hold the Pi, the Proxmox host, the main Wi-Fi router and the uplink of an
Omada managed switch. Every other wired device hangs off that switch: the access
point, the two work docks, PC 1, PC 2, the TV and an unmanaged gigabit switch
with the Steam Machine and the PlayStation 5. The Omada controller on the apps
VM adopts it and sets its ports by port profile (docs/decisions.md, An Omada
controller for the access point and the switch, and apps/docs/03-services.md).
Until its VLANs are set, every port is on VLAN 1, so the access point's
appliances are LAN members. Set it like this:

| Port | VLAN 1 | VLAN 30 | VLAN 40 | PVID |
|---|---|---|---|---|
| the uplink, to the router | untagged | tagged | tagged, once the work network is built | 1 |
| the access point, the spare Wi-Fi router | not a member | untagged | not a member | 30 |
| work laptop 1's dock and work laptop 2's dock | not a member | not a member | untagged | 40 |
| PC 1, PC 2 and the TV | untagged | not a member | not a member | 1 |
| the unmanaged gigabit switch, with the Steam Machine and the PlayStation 5 | untagged | not a member | not a member | 1 |
| any spare | untagged, or disabled | not a member | not a member | 1 |

In the controller, before the switch is adopted, that table is three networks
and five port profiles, at **Settings > Wired & Wireless Networks > LAN**:

- The networks: `Default`, VLAN 1, which the controller makes itself, then
  `IoT`, VLAN 30, and `Work`, VLAN 40, each of purpose *VLAN*. Never one for
  VLAN `${DMZ_VLAN_ID}`.
- The profiles, each named for what it carries. `Uplink`: native network
  `Default`, with `IoT` and `Work` tagged. `IoT`: native network `IoT`,
  nothing tagged. `Work`: native network `Work`, nothing tagged. The
  controller's own `Default` for PC 1, PC 2, the TV and the gaming switch, and
  its `Disable` for every spare.
- No port keeps the controller's `All`, which adoption gives every port. It
  takes untagged frames into `Default` and carries every other network
  tagged, so the access point or a dock on one puts its devices on the LAN.
  Unplug the access point and both docks before adoption, and plug each back
  in once its port holds its profile.

At the router end, the uplink's port becomes a trunk to match (§4.1, steps 2
and 3): VLAN 1 untagged with PVID 1 and VLAN 30 tagged, and VLAN 40 tagged
once the work network is built (10-work-devices.md §6). The main Wi-Fi
router's port stays VLAN 1 alone. The switch's own address belongs in VLAN 1,
reserved on the router and listed in the apps VM's `OMADA_DEVICES`. Its login
is the controller's Device Account, and the controller's own backups hold its
settings (§12). Label the access point's port and both ends of the uplink's
cable.

Four arrangements look equivalent and are not:

- **The access point on an unmanaged switch**, such as the gaming switch,
  takes the one VLAN of the port that switch hangs off. If that is VLAN 1,
  its appliances are LAN members and the segment isolates nothing. If it is
  VLAN 30, every other device on that switch, the consoles here, is in the
  segment.
- **VLAN 30 tagged into an unmanaged switch** looks like a trunk and is not.
  The switch hands the tagged frames to every port, so any device behind it
  can join the segment with one command, while the access point, which sends
  untagged, stays on the LAN.
- **The TV in one of the access point's LAN ports** is the TV in the segment.
- **The TV on the IoT SSID** is the same, by radio.

**The TV stays on the LAN** (docs/decisions.md, The wired TV stays on the LAN,
unsegmented). In this segment `media.${DOMAIN}` would answer it 403, because
`lan-only` is `${LAN_SUBNET}` and `${WG_SUBNET}` exactly, and the fix is never
to widen `lan-only`. Casting and AirPlay from the household's phones would stop
at the boundary, which nothing here reflects across by decision, and the TV
would become bannable. A TV segment, if one is ever wanted, is its own plan
(06-segments.md §2.4 and §2.5), not this one.

And never give the TV the IoT passphrase. A device in both segments at once
joins them.

**AdGuard refuses the TV Samsung's tracking.** Reserve the TV's address on the
router, set `TV_HOST` to it in `.env` and run `make reload`. AdGuard then
refuses that one address each name of `config/static/adguard/tv.txt` and those
under it: Samsung's automatic content recognition, which reports what the screen
shows, its advertising and its device logs. The rules outrank every list and
exception, touch no other device and leave sign-in, the app store, firmware
updates and streaming alone (docs/decisions.md, The television's refusals are
its own). `make smoke` checks them daily. Turn off viewing information and
interest-based advertising in the TV's own privacy settings as well, so that
nothing rests on the list alone. If an app on the TV fails afterwards, take its
name out of `tv.txt` and reload.

**One more reason the VLAN stays off the Proxmox host's port.** A guest with no
VLAN tag on the VLAN-aware `vmbr0` is a member of every VLAN from 2 to 4094 that
reaches the host, and can open a sub-interface on any of them. Every LAN guest
takes VLAN Tag 1 (08-proxmox.md §5), which closes that, for VLAN
`${DMZ_VLAN_ID}` too. Keeping VLAN 30 off the host's port is the second layer.

## 7. AdGuard, the Pi and the standby

**DNS works with no change.** A query from `192.168.30.x` arrives on
`${LAN_IF}`, and netavark DNATs it to AdGuard in prerouting. The accept of what
netavark translated for a published port admits it in `forward` (AGENTS.md
invariant 11). The drop above that accept, of 53 from every source outside the
private ranges, passes it, since the segment is private. That drop stops what a
forward of 53 on the router would bring in (docs/decisions.md, AdGuard's 53
refuses every source outside the private ranges). Nothing in the segment needs
the Pi for anything else.

**`IOT_SUBNET` names the segment, and confines it** (docs/decisions.md,
`IOT_SUBNET` names the IoT network and confines it on the Pi). That accept
admits every port published on the Pi but those the drops above it keep to the
LAN: Traefik's 80 and 443 and Squid's 3128. So while nothing names the segment
it reaches AdGuard alone today, and any port published later as well. Name it in
the Pi's `.env`:

```bash
IOT_SUBNET=192.168.30.0/24
```

then run `make validate` and `make dmz`. `iot.nft` renders only while the
variable is set, and fills `iot_forward`, which `forward` jumps to ahead of that
accept: the segment's DNS to AdGuard is admitted, and everything else the Pi
would forward from it is dropped. `input` needs nothing, since `trusted_admin`
holds `${LAN_SUBNET}` at most. `make validate` refuses a range that is not
private, that overlaps another segment or that nft would read as another range.
It also walks the chain: DNS to AdGuard must pass, and every other published
port, the DMZ, the peers, sshd and wg-easy's API must stop. Never add the range
to `lan-only`, `lan_nets` or any other allowlist to make something work: that
hands the segment the DMZ, Jellyfin and every `chain-internal` route.

**Attribution survives**, because the router routes between the segments and
translates nothing. AdGuard's query log and Top clients show each appliance's
own address. One address answering for the whole segment means the access
point is still relaying DNS, or still routing.

**Give each appliance a persistent client** in AdGuard, named for the device and
identified by its reserved address, with filtering on. A client given settings
of its own with filtering off escapes every rule, the vacuum's of §8.3 among
them. `make reload` and `make smoke` then name it. When a blocklist breaks an
appliance's app, write a per-client exception in **Custom filtering rules** with
`$client` rather than turning filtering off for anyone (06-segments.md §3.5). A
blocklist that covers a vendor's connectivity-check hostname makes an appliance
declare the network dead, which is indistinguishable from a real fault
(06-segments.md §5).

**Failover needs the same line on the standby.** Its firewall,
`table inet standby`, answers DNS from its `dns_clients` set, which is
`${LAN_SUBNET}` and, once the standby's own `.env` names the same
`IOT_SUBNET`, the segment as well. Its `make validate` holds the grant to
exactly those, and its `make firewall` loads it. The Pi's `make validate`
checks that the standby's checkout can take the range, but it cannot see
the standby's `.env`, so it reminds you rather than proving it. The standby's
`make smoke` fails once the sync has brought it the vacuum's or the
television's rules for an address it does not answer. Left empty there, the
segment resolves nothing while the standby holds `${DNS_VIP}`, and its
appliances lose their cloud until the Pi takes the address back.

**What the tools say about it:**

- `make inventory` lists the segment's appliances that AdGuard has seen. They
  show as *in `${IOT_SUBNET}`* and granted `iot_forward` alone. While
  `IOT_SUBNET` is empty, they show as *outside every declared subnet*.
- `./scripts/client-check.sh`, run from the IoT SSID with what `make client-env`
  prints on the Pi pasted into the shell, checks the segment instead of the LAN.
  It checks its address, gateway and lease, its resolver and AdGuard. It also
  checks that nothing on the Pi, the router, Proxmox or the standby answers it
  over TCP (§10.1). Without `IOT_SUBNET` it fails the LAN's membership checks,
  by design.
- CrowdSec does not spare the segment: it is outside the whitelist and
  `clientTrustedIPs`, and a decision against an appliance would cut its DNS
  as well. Nothing CrowdSec reads sees the segment today (Traefik never
  answers it and no host log is acquired), so only a decision added by hand
  could.

## 8. The vacuum

### 8.1 What it needs

- A visible 2.4 GHz network secured with WPA2 (or WPA). WEP, open and enterprise
  networks are unsupported. WPA3-only networks, hidden SSIDs and unusual
  characters in the name or passphrase are the usual pairing failures.
- The internet: Roborock's cloud, its control path, over HTTPS and over MQTT
  with TLS on 8883, and NTP and firmware. The segment permits all of it.
- DNS, through AdGuard.
- Nothing on the LAN. Its local API, TCP 58867, is something a controller
  connects to, not something the robot calls. The segment admits connections
  from the LAN, so a future controller there, Home Assistant say, could still
  reach it. Integrations report that the robot closes that API while it cannot
  reach its cloud.

### 8.2 Moving it onto the segment

The robot keeps one network. Moving it means resetting its Wi-Fi and pairing
it again from the Roborock app. A Wi-Fi reset is not the factory reset the
manual describes separately.

1. Prove the segment first (§10's first block). Nothing below works on a
   broken one, and the failure would look like the robot's.
2. On the phone, join the IoT SSID for the duration, and keep the Roborock
   app's location permission granted: Android and iOS both demand it before
   an app may read the network's name.
3. In the app, add the device: choose the model, or scan the QR code under the
   robot's top cover, and reset its Wi-Fi as the app shows, holding the two
   buttons it names until the robot announces the reset.
4. Give it the IoT SSID's passphrase. When the app asks, join the robot's own
   hotspot, named `roborock-vacuum-…` or similar, then return to the app. A
   phone may offer to leave that hotspot, which has no internet, for mobile
   data: stay on it.
5. Wait for the app to report the robot online. It has joined the segment and
   registered with the cloud.
6. On the router, reserve `192.168.30.20` to the robot's MAC address from the
   IoT network's client list. Restart the robot so it takes that address. Then
   the AdGuard client of §7, and its names (§8.3).
7. Return the phone to the household SSID and **forget the IoT network on
   it**, or it may prefer it later and lose the household's services. The app
   keeps working through the cloud.
8. Remove any reservation the robot held on the LAN, and check the household
   access point's client list no longer shows it.
9. Watch the robot's queries in AdGuard for a day. Queries appearing is the
   proof it uses the resolver. Their absence is ambiguous (06-segments.md
   §2.2).

### 8.3 Its names: Roborock's cloud and time, nothing else

While `IOT_VACUUM_HOST` gives the robot's reserved address in the Pi's `.env`,
AdGuard refuses that one address every name but the ones in
`config/static/adguard/vacuum.txt`, each with the names under it. The list holds
`roborock.com`, whose API and MQTT brokers are the robot's control path. It also
holds the NTP pool and five public time services, which the robot's clock needs
before any certificate verifies, its cloud's included. Anything else it asks,
telemetry under another name, a connectivity check, a vendor's SDK, is answered
`0.0.0.0`, as every blocked name is. The rules name the robot's address alone,
so the phones keep the Roborock app, and the app keeps the robot, through the
cloud (docs/decisions.md, The robot vacuum resolves Roborock's names and the
time servers' alone).

```bash
IOT_VACUUM_HOST=192.168.30.20
```

1. Set it, then run `make vacuum-report`. It reads AdGuard's query log for that
   address over seven days, or `DAYS=`. It sorts what the robot asked into the
   names `vacuum.txt` allows and the names it would refuse, with how often and
   when it last asked each. It changes nothing, so it runs before the rules
   exist, on what the robot asked while it was refused nothing.
2. Add each name the robot needs to `vacuum.txt`, one a line. Nothing here
   tells a name the robot needs from telemetry. The robot does. A name under
   `roborock.com` needs no line.
3. `make reload`. Its filters step writes the rules and proves them: a name
   outside the list refused the robot, each name in it allowed, nobody else
   touched. `make smoke` proves the same every day, and the standby sync
   carries the rules to the standby.
4. Watch the app for a day: the map, a clean started remotely, the
   notifications. If it loses the robot, `make vacuum-report` again. A name
   refused that the robot asks every minute is the first suspect. To take the
   rules away, empty `IOT_VACUUM_HOST` and `make reload`.

**How the rules are written.** One block of AdGuard's Custom filtering rules,
between `! BEGIN selfhost-gateway vacuum` and `! END selfhost-gateway vacuum`,
which `./scripts/adguard-filters.sh --print-rules` prints as:

```text
*$client=192.168.30.20,important
@@||roborock.com^$client=192.168.30.20,important
@@||pool.ntp.org^$client=192.168.30.20,important
...
```

The first refuses the robot every name, ahead of any exception the household's
own rules make, because `important` outranks a rule without it. Each of the rest
is an important exception, which outranks the first. Exceptions are used, not
`$denyallow` on the first rule, because AdGuard checks every CNAME in an answer
against the rules unless an exception allowed the question. Roborock's brokers
are CNAMEs for AWS load balancers. Written with `$denyallow`, the robot's
question passes and its answer is refused at the CNAME (docs/records.md, under
The robot vacuum's rules). The rules around the block are the operator's, which
nothing here touches. An edit inside it is undone at the next reload, and
`make smoke` fails it until then.

**What they cannot do.** They filter names, so an address the firmware carries
needs no lookup and meets none. They name the robot's IPv4 address, so a query
from another address or over IPv6 escapes them. They let through everything
under `roborock.com`, Roborock's own telemetry with its cloud. A blocklist's
entry for a Roborock name no longer reaches the robot, since its exception
outranks one. An allowlist subscribed in **Filters, DNS allowlists** outranks
them all: AdGuard asks those first.

## 9. Which devices belong here

| Device | Network | Why |
|---|---|---|
| Cloud-controlled appliances: robot vacuums, smart plugs and bulbs with their own Wi-Fi, purifiers, mowers | the segment | their control path is the vendor's cloud, and they need nothing at home but DNS |
| Cameras and doorbells | the segment | the most attacked devices in any house, with the same control path |
| The TV, a streaming stick, a speaker the household casts to | the LAN | discovery is multicast and stops at the boundary by decision, and Jellyfin answers the LAN alone |
| Games consoles: the Steam Machine and the PlayStation 5 | the LAN, behind the Omada switch | their remote play and local streaming find the household's PCs and phones on the local network, which the boundary would cut. Their NAT type is the router's matter either way (05-router.md §10) |
| A printer | the LAN | AirPrint and IPP Everywhere are found over mDNS |
| A local controller, Home Assistant or a Zigbee bridge | the controller on the LAN, the appliances here | the controller opens the connections, which the segment admits |
| Phones and laptops | the LAN | the onboarding tool, joining the IoT SSID only to pair (06-segments.md §3.4) |

## 10. Prove it

### 10.1 From a laptop on the IoT SSID

Wi-Fi only: unplug its Ethernet, or a dual-homed laptop tests the LAN
instead. `./scripts/client-check.sh`, given `make client-env`'s output (§7),
runs most of what follows in one pass. The commands below are the same
proof by hand, and only they test the LAN laptop's listener.

```bash
ip -4 addr                                    # 192.168.30.x, from the pool
ip route                                      # default via 192.168.30.1
sudo nmap --script broadcast-dhcp-discover -e <iface>   # one offer, from 192.168.30.1: the access point serves none
nslookup example.com                          # Server: ${DNS_VIP}, and an answer
dig +short example.com @${PI_LAN_IP}          # an answer: rule 1 covers both addresses
curl -so /dev/null -w '%{http_code}\n' https://example.com   # 200: the internet
ip -6 addr show scope global                  # nothing
ip -6 route show default                      # nothing
```

In AdGuard's query log, those lookups carry the laptop's own `192.168.30.x`,
never `192.168.30.2`.

Every one of these must fail. Use TCP: an ICMP probe proves nothing about a
rule written for TCP (06-segments.md §4).

```bash
for p in 22 80 443 3128 51821; do nc -vz -w3 ${PI_LAN_IP} $p; done
nc -vz -w3 ${PROXMOX_HOST} 8006
nc -vz -w3 ${DMZ_WEB_HOST} 80
nc -vz -w3 ${STANDBY_LAN_IP} 22               # with failover on
curl -skI -m5 https://${ROUTER_IP}/           # no login page, on either of
curl -skI -m5 https://192.168.30.1/           #   the router's addresses
nc -vz -w3 <a LAN laptop> 8080                # while `python3 -m http.server 8080` runs on it
dig +time=3 +tries=1 example.com @1.1.1.1     # times out, with §4.3 applied
```

The listener stands in for every LAN device without a firewall of its own,
the TV first among them. Unlike a ping, whether it answers does not depend on
the target's ICMP policy (06-segments.md §4).

### 10.2 From the LAN

```bash
curl -skI -m5 http://192.168.30.2/ | head -1  # from a machine in ${ADMIN_SUBNET}: the access point's UI answers (https:// if that is all it serves)
./scripts/client-check.sh                     # still passes: nothing changed for the LAN
```

The first line is the proof that the rules are stateful: rule 2 refuses the
segment's connections, not the replies to the LAN's. If it fails, the
firmware's rule blocks both directions. The boundary still holds, but every
connection into the segment, the access point's UI included, is lost with it.

### 10.3 Which layer is holding

Disable rules 2 and 3 for a minute and re-run §10.1's failures:

- still failing: the Pi's 22, 51821, 80, 443 and 3128, Proxmox's 8006, the DMZ
  host and the standby, each of which has a second layer of its own.
- the LAN laptop's listener now answers. The router is the only layer there.

Enable the rules and run §10.1 again. If this step is skipped, record the
second layers as untested.

## 11. Rotate the household passphrase

Every appliance moved here knew the household passphrase. A device that knows it
can rejoin the LAN, with everything 06-segments.md §1 lists, whenever it or
whoever controls it chooses. The segment isolates nothing from a hostile
appliance until the passphrase changes, and changing it is the only way to take
it back (docs/decisions.md, No guest access). Rotate it once the last appliance
has moved, and enter the new one on every household device. The household's SSID
moving to the EAP723 is the moment: give it the new passphrase there
(10-work-devices.md §5). The IoT passphrase is the appliances'. A household
phone joins that network only to pair one, and forgets it afterwards.

## 12. Keeping it true

| What must hold | Where | Re-check after |
|---|---|---|
| VLAN 30's one member on the router is the Omada switch's uplink port, tagged, which keeps VLAN 1 untagged with PVID 1. On the switch, the uplink is tagged and the access point's port alone untagged, with PVID 30 and out of VLAN 1, and no port on the profile `All` | the router's VLAN pages, the controller's port profiles | a firmware update, an Omada re-adoption, a restore of the controller, recabling and any new LAN entry, which tags its VLAN on every port again |
| VLAN 30 is on none of the Pi's, Proxmox's or the main Wi-Fi router's router ports, and on no switch port but the uplink and the access point's | the same | the same |
| The three rules exist, are enabled and are in order | the router's access control | a firmware update or a re-adoption, either of which can re-push a configuration without them |
| The segment's DHCP still hands out `${DNS_VIP}` alone | the IoT network's DHCP | an adoption: controllers default to the gateway |
| IPv6 still off on the segment | the IoT network | as for the LAN, 05-router.md §10 |
| The access point still bridges, with DHCP, relay, WPS and remote management off | the access point | every firmware update or reset of it: re-run §10.1's first block |
| The household passphrase has changed since the last appliance left the LAN | the EAP723's household SSID | once, and again if an appliance ever goes back |
| `IOT_SUBNET` is the segment's subnet, the same on the Pi and the standby | both `.env` files. `make validate` on each, then `make dmz` and the standby's `make firewall` | a renumbering of the segment, and a rebuild of either host from `.env.example` |
| `TV_HOST` is the TV's reserved address, and AdGuard holds its rules as `tv.txt` gives them | the Pi's `.env` and `config/static/adguard/tv.txt`. `make smoke` daily | a new reservation, a new TV, an edit to Custom filtering rules in AdGuard's UI, and an app on the TV failing |
| `IOT_VACUUM_HOST` is the robot's reserved address, and AdGuard holds its rules as `vacuum.txt` gives them | the Pi's `.env` and `config/static/adguard/vacuum.txt`. `make smoke` daily, `make vacuum-report` | a new reservation, a new robot, an edit to Custom filtering rules in AdGuard's UI, and the app losing the robot |

Export the router's configuration after the change, encrypted, as 05-router.md
§11 describes. The controller's own backups hold the switch's settings. The
IoT access point's configuration is in no backup: keep its settings beside its
password in the password manager.

## 13. What this does not do

- **Stop telemetry under the vendor's own name.** With `IOT_VACUUM_HOST` set the
  vacuum resolves nothing outside `vacuum.txt` (§8.3). What it sends under
  `roborock.com`, or to any address it carries, still leaves the house as before
  (06-segments.md §1).
- **Validate the router.** `make validate` checks `IOT_SUBNET` and what the
  Pi does with it, and passes identically with the router's rules present,
  misordered or gone. §10 is the only proof of those, and only when re-run.
- **Give every LAN device two layers.** The router's rule is the only thing
  between an appliance and the TV, a phone or a laptop.
- **Guard the access point from its own clients.** Traffic inside the segment
  never reaches the router.
- **Keep the router's login page from the segment** in standalone mode,
  unless the firmware limits its UI by source (§4.1).
- **Fail over by itself.** Until the standby's `.env` names `IOT_SUBNET`
  too, the segment has no resolver while the standby holds `${DNS_VIP}`
  (§7).
- **Reach DNS over HTTPS.** As on the LAN, an appliance that brings its own
  resolver on 443 is out of reach.
