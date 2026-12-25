# Work-issued devices: a network of their own (planned)

Laptops and phones issued by an employer are household members' devices that the
household does not manage. Someone else administers them, installs what they run
and decides what they report. Today, on the household passphrase, they are LAN
members with everything that grants. This page sets out where they belong
instead, on Ethernet and on Wi-Fi. It also says how to look after them (§9).
Four decisions are taken: a network of their own, one 802.1Q switch, a work SSID
on the household's Omada EAP723 and AdGuard as its resolver (§11). The switch is
in, with both work docks on it (§6). The network itself is not built yet, and
five decisions are still open. The changes a review found since, not yet made,
are in [docs/plans/work-vlan.md](../../docs/plans/work-vlan.md).

The short answers:

- **They leave the LAN.** A work laptop on `${LAN_SUBNET}` is whitelisted from
  CrowdSec and skips the AppSec WAF. It may open a login on the Pi's sshd and
  wg-easy's API, and it reaches every port of every DMZ host (§1). Its endpoint
  agent may inventory the household's devices for the employer.
- **Shape.** A fourth network, VLAN 40, routed by the ER7206 like the IoT
  network of [09-iot.md](09-iot.md). Unlike that one, it is closed in both
  directions: it reaches the internet and nothing at home, and nothing at home
  reaches it. Ethernet comes from the Omada managed switch the work docks hang
  off, through a trunk on its uplink's router port (§6). Wi-Fi comes from a work
  SSID on the household's Omada EAP723, beside the household's own (§5).
- **DNS from AdGuard, unlogged, with one refusal.** AdGuard keeps no log or
  statistics of the segment and applies none of the household's lists to it.
  It refuses the names in `config/static/adguard/work.txt` alone, among them
  the occupancy agent that reports every Wi-Fi network in range of a work
  laptop (§7).
- **On the Pi, one variable.** `WORK_SUBNET` names the segment, and
  `make reload` writes AdGuard's rules and client for it. The standby's `.env`
  names it too. The Pi's firewall needs no change: its own rules already stop
  everything sensitive from a source outside the LAN. One proposed rule would
  make that whole (§8).
- **Until it exists**, the IoT network, once built, is a better place for a
  work laptop than the LAN (§3).
- **Then rotate the household passphrase.** Every work device that joined the
  LAN knows it. A docked laptop whose Wi-Fi still joins the household's network
  is on both at once (§6).

---

## 1. Why not the LAN

A work device is the clearest case of 06-segments.md §1's question (*if
this device were hostile, what could it reach?*), because two parties can
make it hostile: whoever attacks the employer, and the employer's own tools.

**What `${LAN_SUBNET}` grants it** is every row of 06-segments.md §1's table.
While `TRUSTED_ADMIN_NARROW` is off, as it ships, a work laptop on the LAN may
open a login on the Pi's sshd and wg-easy's API. It reaches every port on every
DMZ host, every `lan-only` route and the recovery tools, which ask for no second
factor. CrowdSec never bans it, the AppSec WAF skips it and Squid serves it.

**What it brings with it.** An employer's device runs software whose job is
to see and act on its surroundings:

- **Endpoint detection and response.** Microsoft Defender for Endpoint, for one,
  inventories the unmanaged devices on the network its laptops join. It listens
  passively to the multicast discovery traffic every network carries. On
  networks the employer chooses to monitor, which can include a home's, it also
  probes them actively (Microsoft Learn, *Device discovery*). The household's
  devices, names and vendors then sit in the employer's console.
- **Remote administration.** The employer's IT, and whoever compromises it,
  can run commands on the device at any hour. A device on the LAN puts that
  reach one hop from everything above.
- **A target worth more than the house.** Attackers who want the employer
  aim at its staff's laptops, wherever they are.

**And the other direction.** The employer is owed a device that the household's
own phones, tablets, guests' devices and appliances cannot reach. Many
remote-working policies ask for exactly that. A laptop on a flat LAN with a
television and a vacuum is the arrangement they ask to avoid.

**The privacy runs both ways too.** On the LAN, the household's AdGuard logs
every lookup the work device makes, and the work device's agent can catalogue
the household. Apart, neither holds the other's data.

## 2. The design

```mermaid
flowchart TB
  NET(["Internet: the employer's VPN and cloud, and everything else"])

  subgraph RTR["TP-Link ER7206: routes VLAN 1, VLAN 30 and VLAN 40"]
    direction TB
    GW40["VLAN 40 gateway, 192.168.40.1<br/>the segment's DHCP, handing out ${DNS_VIP}"]
    ACL["rules, stateful, in order:<br/>1 permit 53 to ${DNS_VIP} and ${PI_LAN_IP}<br/>2 deny the segment every private range<br/>3 deny ${LAN_SUBNET} the segment<br/>4 deny the IoT network the segment"]
  end

  subgraph WORK["192.168.40.0/24, VLAN 40"]
    direction LR
    AP["the EAP723's work SSID, bridged to VLAN 40:<br/>no address in the segment, clients isolated"]
    DESK["the two work docks on the Omada switch,<br/>untagged VLAN 40, behind its uplink's trunk"]
    LAP(["work laptops and phones"])
  end

  DNS(["AdGuard at ${DNS_VIP} and ${PI_LAN_IP}:<br/>no log, no household lists, work.txt refused"])
  LAN(["${LAN_SUBNET}: the Pi, Proxmox, the household"])
  IOT(["the IoT network, VLAN 30"])
  DMZ(["${DMZ_SUBNET}, behind the Pi"])

  LAP --- AP --- GW40
  LAP --- DESK --- GW40
  GW40 --> ACL
  ACL -->|"rule 1: DNS alone"| DNS
  ACL -->|"everything else: out to the internet"| NET
  ACL -.->|"rule 2: denied"| LAN
  ACL -.->|"rule 2: denied"| IOT
  ACL -.->|"rule 2: denied"| DMZ
  LAN -.->|"rule 3: denied"| GW40
  IOT -.->|"rule 4: denied"| GW40
```

| What | Value | Why |
|---|---|---|
| VLAN ID | 40 | not the LAN's 1, the IoT network's 30 or `${DMZ_VLAN_ID}`, which the router only switches |
| Subnet | `192.168.40.0/24` | outside every range in `.env` and the IoT network's. Check that no employer's VPN routes it: a tunnel that claims the device's own network leaves it unable to reach its gateway |
| The router's address in it | `192.168.40.1` | the segment's gateway and DHCP server |
| DHCP pool | `192.168.40.100` to `192.168.40.199` | room below it for fixed addresses |
| The access point's address in it | none. The EAP723 is administered on its address in `${LAN_SUBNET}`, reserved on the router | an access point holds no address in a client VLAN (06-segments.md §3.7), so the segment reaches its UI only through the router, which rule 2 refuses |
| DNS handed out | `${DNS_VIP}` alone, secondary empty. With failover off, `${PI_LAN_IP}` | as on the LAN (05-router.md §2): AdGuard is the one resolver that refuses work.txt's names (§7) |
| IPv6 | off | as everywhere (docs/decisions.md, IPv6 is off end to end) |

What the segment can reach, and how many layers stand in the way:

| From the work network to | The router | The Pi or the host | Layers |
|---|---|---|---|
| the internet | permitted | not in the path | none, by design: it is what the devices need |
| the LAN's devices: phones, laptops, the TV, printers | denied, rule 2 | not in the path | **one, the router's** |
| AdGuard, 53 on `${DNS_VIP}` or `${PI_LAN_IP}` | permitted, rule 1 | answered, unlogged: the accept for published ports admits it (§8) | none, by design: the devices need DNS |
| the Pi's 22 and 51821 | denied | dropped: `trusted_admin` holds `${LAN_SUBNET}` at most | two |
| the Pi's 80 and 443 | denied | dropped: callers outside `lan_nets` never reach Traefik | two |
| the Pi's 3128 | denied | the handshake completes, and Squid's `allow lan` refuses at layer 7 | one, and a refusal |
| `${PROXMOX_HOST}` | denied | its firewall admits `${ADMIN_SUBNET}` and `${PI_LAN_IP}` alone (08-proxmox.md §8) | two |
| the standby | denied | its firewall answers nothing outside `${LAN_SUBNET}` but the IoT and work networks' DNS, each once its own `.env` names it (§7) | two, and one for DNS at `${STANDBY_LAN_IP}` |
| the DMZ | denied | only `lan_nets` is let into `${DMZ_IF}` | two |
| the IoT network | denied | not in the path | **one** |
| the router's own UI | not covered by the rules in standalone mode (09-iot.md §4.1) | not in the path | one where the firmware limits it, otherwise none |
| the EAP723's UI, on its LAN address | denied, rule 2 | not in the path. Behind the rule, its login is the site's Device Account (§5) | one, and a login |
| another work device on the access point | never sees it: client isolation | not in the path | the access point's |

Into the segment, rule 3 denies the LAN and rule 4 the IoT network. The Pi lets
the DMZ out to the internet alone and forwards wg0's peers to no private address
(docs/decisions.md, A WireGuard peer reaches AdGuard, Traefik and the internet
alone). Nothing on the router forwards into the segment from outside.

## 3. Why this shape, and not another

| Option | Verdict | Why |
|---|---|---|
| **A network of their own, routed by the ER7206, closed both ways** | **chosen** (§11, decision 1) | the boundary sits on the one device every packet crosses, and each device keeps its own address. Nothing at home depends on it or is reached by it. The pattern is the IoT network's, which this repository knows how to prove |
| The IoT network | **the interim**, once it is built | its router rules keep it from the LAN and the DMZ. The devices would share it with appliances, separated from them on Wi-Fi alone. Their DNS would be AdGuard's, logged there and down whenever the Pi and the standby both are |
| The LAN, with `TRUSTED_ADMIN_NARROW=1` | a mitigation, not a place | narrowing closes sshd and wg-easy's 51821 to it (docs/decisions.md, `trusted_admin` narrows only behind `TRUSTED_ADMIN_NARROW=1`). Every other grant of §1 stays, Traefik's route to wg-easy's login among them. The device's agent still sees the household |
| A guest SSID on the household access point | rejected | as for the IoT network (docs/decisions.md, Rejected: a guest SSID or a downstream NAT as the IoT boundary). Whether a bridged guest network isolates anything cannot be shown from here, and a checkbox label is not a boundary |
| A router of its own, its WAN on the LAN | rejected | its WAN address is a LAN member with every grant above, and the NAT filters the direction nobody needed (06-segments.md §3.4) |
| A router of its own, its WAN on VLAN 40 | the fallback for employer-supplied hardware | an employer's teleworker router or access point takes its WAN from this segment and is boxed in by the same rules. The cost is attribution: the router sees one client |
| The device's own firewall alone | not a boundary the household controls | the employer configures it and may change it. It does nothing for the household's side |

## 4. The router

As in 09-iot.md §4, this needs a *network*: a VLAN with its own subnet, gateway
and DHCP scope. The same screen must never create one for VLAN `${DMZ_VLAN_ID}`,
so check the VLAN ID before saving. The labels are those of TP-Link's FAQs 3309,
4025, 4074 and 4279 and the ER7206 user guide, read rather than seen on this
unit. §10 proves what they must achieve.

### 4.1 Standalone

1. **Network > LAN**, *Add*: name `Work`, VLAN 40, IP address
   `192.168.40.1`, mask `255.255.255.0`, DHCP server on, the pool from §2,
   Primary DNS `${DNS_VIP}`, Secondary DNS empty, IPv6 off.
2. **Network > VLAN > VLAN**, edit VLAN 40. A new LAN entry's VLAN joins every
   LAN port in standalone mode (FAQ 4279), so prune it to one member: the Omada
   switch's uplink port (§6), egress **TAG**. That port stays in VLAN 1,
   untagged, with PVID 1. Take VLAN 40 off the Pi's, the Proxmox host's and the
   main Wi-Fi router's ports. The last takes it back when the EAP723 takes that
   port (§5).
3. **Preferences > IP Group**: entries and groups for `WORK`
   (`192.168.40.0/24`), `LAN` (`${LAN_SUBNET}`), `IOT` (the IoT network,
   once it exists), `RESOLVERS` (`${DNS_VIP}` and `${PI_LAN_IP}`) and
   `PRIVATE`, which holds three entries: `10.0.0.0/8`, `172.16.0.0/12` and
   `192.168.0.0/16`. **Preferences > Service Type**: `DNS`, TCP and UDP,
   destination port 53. 09-iot.md §4.1 makes `RESOLVERS` and `DNS` too, and
   one of each serves both networks.
4. **Firewall > Access Control**, in this order, the smallest ID winning:

   | ID | Policy | Service | Direction | Source | Destination |
   |---|---|---|---|---|---|
   | 1 | Allow | `DNS` | ALL | `WORK` | `RESOLVERS` |
   | 2 | Block | ALL | ALL | `WORK` | `PRIVATE` |
   | 3 | Block | ALL | ALL | `LAN` | `WORK` |
   | 4 | Block | ALL | ALL | `IOT` | `WORK` |

   Rule 1 lets the segment reach AdGuard and nothing else at those two
   addresses. Each block is one-way and stateful (FAQ 3309): the blocked side
   cannot open a connection, and replies to the other side's still pass. Rule 2
   names every private range rather than the LAN, the DMZ and the IoT network
   one by one. A network added later is then covered without a new rule. Rule 2
   also keeps the segment from the EAP723's UI, which answers on the LAN. Rule 4
   belongs to the IoT network's list as much as to this one: without it,
   appliances may open connections to work devices, because the IoT network's
   own rules deny the LAN and the DMZ alone. Where the IoT network is not built,
   leave rule 4 out until it is.

The rules govern what the router routes. Traffic to the router's own
addresses may pass them in standalone mode (09-iot.md §4.1): its UI's own
limit to `${ADMIN_SUBNET}`, where the firmware has one, is the only control.

### 4.2 Under an Omada controller

Not used: the household's Omada controller never adopts the router
(docs/decisions.md, An Omada controller for the access point and the switch).
This stays for a change of mind, which first needs a managed switch beside the
router (05-router.md §4, step 1).

1. **Settings > Wired Networks > LAN**, *Create New LAN*: name `Work`,
   purpose *Interface*, VLAN 40, gateway `192.168.40.1/24`, DHCP on with the
   pool from §2, DNS Server *Manual* with `${DNS_VIP}`, IPv6 off. Give it
   one gateway LAN port, the one toward §6's switch. The default LAN stays
   untagged on every gateway port (FAQ 4073), so the work ports hang off a
   switch, never off the gateway itself.
2. **Settings > Profiles > Groups**: an IP group `PRIVATE`, as in §4.1, and
   the IP-port group `RESOLVERS-53` of 09-iot.md §4.2.
3. **Settings > Network Security > ACL > Gateway ACL**, direction LAN→LAN,
   States Type *Auto*, this order:

   | Order | Policy | Protocols | Source | Destination |
   |---|---|---|---|---|
   | 1 | Permit | TCP, UDP | network `Work` | IP-port group `RESOLVERS-53` |
   | 2 | Deny | All | network `Work` | IP group `PRIVATE` |
   | 3 | Deny | All | network LAN | network `Work` |
   | 4 | Deny | All | network IoT | network `Work` |
   | 5 | Deny | All | network `Work` | *Gateway Management Page* |

   Rule 5 is the one the standalone router cannot express: TP-Link's FAQ 4074
   denies a network the gateway's own interface addresses with it. It drops
   every packet the segment sends to them, so after adding it confirm that a
   device's lease still renews (§10). Remove it if leases start lapsing.
   Leave *Bi-Directional* unticked on each: every rule here is one-way on
   purpose, and States Type *Auto* already admits the replies.

## 5. Wi-Fi: the EAP723

The household's TP-Link Omada EAP723 is adopted by the Omada controller on the
apps VM and set there, never on its own interface (docs/decisions.md, An Omada
controller for the access point and the switch, and apps/docs/03-services.md).
It carries two SSIDs: the household's untagged on VLAN 1 and the work network's
on VLAN 40 (§11, decision 3). The household's SSID moves here from the main
Wi-Fi router, which retires once the EAP723 is shown to cover the house. The IoT
network keeps a radio of its own, an old TP-Link router (09-iot.md), so no IoT
SSID goes on the EAP723. It takes either the main Wi-Fi router's port on the
router (05-router.md §4) or a port on §6's switch. Either port is a trunk, VLAN
1 untagged and VLAN 40 tagged. A mis-set SSID puts its devices on the wrong
network silently, so §10 is run once per SSID.

It runs on 802.3at PoE+ from the switch or an injector. A 12 V 1.5 A adapter
also powers it. Neither the injector nor the adapter comes in the box, and an
802.3af port is not enough.

| Setting | Value | Why |
|---|---|---|
| Mode | adopted, through the controller's address set as its Inform URL. Cloud Access off in the controller | the controller holds its settings and their backups. TP-Link's cloud is a second way in, secured by someone else |
| Its address | in `${LAN_SUBNET}`, reserved on the router and listed in the apps VM's `OMADA_DEVICES`, on the untagged VLAN. Management VLAN off | it holds no address in the work segment (06-segments.md §3.7), and the controller admits it by that address |
| Its own login | the site's Device Account, set by the controller on adoption | its own interface then answers nothing a client of the work SSID could use, which rule 2 refuses as well |
| Work SSID | its own name, such as `home-work`, broadcast, on VLAN 40 | not the household's, and not the IoT network's |
| Work SSID's bands | 5 GHz, with 2.4 GHz under the same name for range | conferencing wants the 5 GHz band's capacity, and work devices handle band steering |
| Work SSID's security | WPA3-Personal, or WPA2/WPA3 where a device needs WPA2. A long random passphrase, the work network's alone | a device that learns it gains the internet and nothing else |
| SSID isolation | on for the work SSID, off for the household's | two work devices, perhaps two employers', have no reason to reach each other. Steam Link needs it off on the household's ([11-vr-streaming.md](11-vr-streaming.md) §2) |
| 5 GHz radio | as [11-vr-streaming.md](11-vr-streaming.md) §2 sets it | the Quest streams SteamVR over it from the household's computers |
| Household SSID | VLAN off, so untagged on VLAN 1. A new passphrase | moving the household onto it is the rotation §9 and 09-iot.md §11 ask for |
| Guest Network | off on every SSID | Omada's guest mode blocks every private address. The boundary here is the router's rules, not a checkbox |
| Firmware | current, pushed by the controller once checked against TP-Link's advisories | the controller holds both networks' settings, behind the gateway's `chain-admin` |

## 6. Ethernet: the work docks

**The cabling** is 05-router.md §4's. Both work docks hang off the Omada managed
switch, with most of the household's wired devices. Until the switch's VLANs are
set, every port on it is on VLAN 1. A docked work laptop is then a LAN member
with every grant of §1.

**The switch's ports** are set as 09-iot.md §6's table gives them, one switch
for both networks. The docks' ports are untagged members of VLAN 40 alone, with
PVID 40. Every other port but the uplink stays out of VLAN 40.

The uplink's router port becomes a trunk to match (§4.1, step 2). It carries
VLAN 1 untagged with PVID 1, and VLAN 40 and the IoT network's VLAN 30 tagged.
It never carries VLAN `${DMZ_VLAN_ID}`. The main Wi-Fi router's port stays
VLAN 1 alone until the EAP723 takes it (§5). No work port may reach the switch's
own address, which §10 checks.

**Never send VLAN 40 tagged into an unmanaged switch.** It hands the tagged
frames to every port, so each device behind it can join the work network with
one command. A work dock plugged into it stays on the LAN, untagged.

**Docks follow the port, not the laptop.** A personal laptop in the work
dock lands on the work network, which costs it the household's services and
nothing more. A work laptop in a household port lands on the LAN with every
grant of §1, which is the failure this page exists to prevent. Label the
work ports `WORK`, on the switch and at the docks: the labels are the only
control over that.

**A docked laptop is on every network it knows.** Ethernet puts it on
VLAN 40, and its Wi-Fi still joins any network it remembers. If that is the
household's, the laptop is a LAN member as well, and §1 applies in full.
Forget the household network on each work laptop before it moves, and rotate
the passphrase once all have (§9). On the work SSID, both links are VLAN 40.

## 7. DNS

**AdGuard, as on the LAN, with three differences.** The segment's DHCP hands
out `${DNS_VIP}` alone, as the LAN's does (05-router.md §2), and rule 1 lets the
segment reach port 53 there and at `${PI_LAN_IP}`, nothing more. `WORK_SUBNET`
in `.env` names the segment, and `make reload` gives AdGuard three things for
it, which `scripts/adguard-filters.sh` writes and `make smoke` checks:

- **No log.** A persistent client named *Work network*, keyed by
  `WORK_SUBNET`, keeps the segment out of the query log and the statistics.
  The household holds no record of an employer's lookups, internal ones
  included where the employer's DNS is not tunnelled.
- **None of the household's lists.** One exception for the range,
  `@@*$client=${WORK_SUBNET}`, outranks every list for the segment, and the
  client turns off safe browsing, parental control, safe search and blocked
  services. A household
  blocklist that caught an employer's telemetry or sign-in endpoint would
  become a support ticket the household cannot explain.
- **One refusal.** Each name in `config/static/adguard/work.txt`, and every
  name under it, is refused to the segment by a rule marked `important`, which
  outranks the exception. Everyone else resolves those names as before.

`make validate` holds the range apart from every other segment in `.env`, and
the rules to the names in `work.txt`. Emptying `WORK_SUBNET` and reloading
takes the rules and the client away.

**What it refuses: SVLive Presence Service.** Serraview's occupancy agent, from
Eptura, runs on the Windows laptops of employers that book desks and measure
office use with it. It reports the signed-in user and domain, the computer's
name, addresses and MACs, and the name, BSSID and signal strength of every
Wi-Fi access point in range, from which a floor plan places the user (Eptura
Knowledge Center, *Data Collected by SVLive*). Every customer's endpoint is
`{customerid}-svlive.svlive.serraview.com` on TCP 443, so one name in
`work.txt`, `svlive.serraview.com`, covers them all (*SVLive Network Access and
Ports*). Its server accepts the employer's own public addresses alone. Away
from them the agent records the user as working remotely and tries again every
minute (*SVLive FAQs*). Each attempt from home still carries the household's
access points and the neighbours' to Serraview, and places no one on a floor
plan. Refused the name, the agent sends nothing. On Windows 11 24H2 its polling
shows the location icon (*Validate the Windows Installation*). The refusal
stops what leaves the house, and whether the icon goes out is the agent's
affair. Serraview's web application and booking sites lie elsewhere under
`serraview.com`, and resolve as before.

**What it cannot do:**

- **Reach a device on its employer's VPN.** A full tunnel, or an agent that
  takes over the device's DNS, asks the employer's resolvers, and the agent's
  reports leave through the employer's network. That traffic is the
  employer's, and nothing here sees it.
- **Refuse what is not listed.** An agent that reaches its server by address,
  or by a name outside `work.txt`, passes. A name goes into `work.txt`, then
  `make reload`.
- **Overrule the employer.** Read its remote-working policy first (§9). Its
  server refuses reports from outside the employer's addresses, so the
  refusal costs it no record it would have kept, but a policy may still
  forbid interfering with its agents. Then take the name out of `work.txt`.

**Availability.** Work now waits on AdGuard. While the Pi is stopped,
reinstalled or failing, the standby answers the segment at `${DNS_VIP}`, once
its own `.env` names the same `WORK_SUBNET`. adguardhome-sync carries the rules
and the client to it, so a takeover changes nothing the devices see. The Pi's
`make validate` checks that the standby's checkout can take the range, and the
standby's holds its DNS grant to it. With failover off there is no fallback: the
segment resolves nothing while AdGuard is down, as the LAN does.

## 8. The Pi

**Its firewall needs no change.** The segment uses AdGuard alone on the Pi,
which the accept of published ports already admits, and `WORK_SUBNET` names it
to AdGuard rather than to nftables. If the router's rules are missing, the Pi
still stops sshd and wg-easy's API, Traefik, the DMZ and the peers on its own
(§2's table). It does not stop Squid completing a handshake, which passes the
accept of what netavark translated for a published port, as AdGuard's queries
do (AGENTS.md invariant 11). The IoT network's traffic does the same while
`IOT_SUBNET` is unset (docs/decisions.md, `IOT_SUBNET` names the IoT network and
confines it on the Pi).

**Proposed, as a decision of its own** (§11, decision 7): one rule in
`gateway.nft`'s `forward` chain, straight after `jump iot_forward`:

```
iifname "${LAN_IF}" ip saddr != @lan_nets drop comment "a routed network nothing here names reaches nothing the Pi forwards"
```

Whatever the router routes to the Pi from a network that `.env` does not name
would then reach no published port and no DMZ host. It covers this segment, any
later one and a router rule lost in a firmware update. The IoT and work networks
bear its cost. Their DNS needs no change on the Pi today (09-iot.md §7), but
would then need an accept of its own above the drop: `iot_forward`'s for the IoT
network once `IOT_SUBNET` is set, and one like it naming `WORK_SUBNET`.
`make validate` would walk the rule as it walks `iot_forward`. Nothing else
forwarded arrives on `${LAN_IF}` from outside the LAN. Replies are established
and the WireGuard port terminates on the host. The router forwards nothing else.

## 9. Looking after the devices

| Practice | Why |
|---|---|
| Work devices join the work network alone, by Wi-Fi or the `WORK` port | every other place is the LAN |
| Forget the household network on each work laptop, and rotate the passphrase once the last has moved | a docked laptop still joins any network it remembers (§6). Each knew the passphrase, as may the employer's device management. Whoever knows it can rejoin the LAN (docs/decisions.md, No guest access) |
| No household WireGuard peer on a work device | a peer's key is a household credential with no second factor, on a device whose files the employer can read (docs/decisions.md, A WireGuard peer reaches AdGuard, Traefik and the internet alone) |
| No household account on a work device: Authentik, Jellyfin, the personal VM's apps | the employer's tools may record the browser, and a session there outlives the visit |
| No work device in `${ADMIN_SUBNET}`, and no household administration from one | the range is the household's administrative reach (05-router.md §1) |
| No scanning tools on a work device: test with a personal laptop on the work network (§10) | `nmap` and `nc` sweeps on a managed laptop raise alerts with the employer's security team |
| Print from a personal device, or over USB | a printer reachable from the segment is a hole in rule 2. One allow rule above it for the printer's address and 631 is the exception (§11, decision 8) |
| Present with a cable | casting and AirPlay discovery stop at every routed boundary (docs/decisions.md, No mDNS or SSDP reflector at any routed boundary) |
| A phone that is the household's, with a work profile, stays on the LAN | the profile's apps tunnel to the employer. The device is the household's |
| Employer-supplied network hardware takes its WAN from a `WORK` port | §3: the same rules box it in |
| Record each work device: owner, employer, MAC, how it connects | `make inventory` never sees them, since AdGuard keeps no log or statistics of them (§7). The router's client list and this record are the only accounts of them |
| Read the employer's remote-working policy before building | some ask for a separate network, a minimum Wi-Fi security or a full-tunnel VPN, and some forbid interfering with the employer's agents, which `work.txt` does (§7). This design meets the usual ones, and the policy may decide §11's questions |

## 10. Prove it

Test from a **personal** laptop on the work SSID, then on a `WORK` port, with
its other links down. Run nothing of this on a work device (§9). Run the first
block on the household SSID as well. It must give an address in `${LAN_SUBNET}`
there and one in `192.168.40.0/24` on the work SSID. Otherwise an SSID is mapped
to the wrong VLAN.

```bash
ip -4 addr                                    # 192.168.40.x, from the pool
ip route                                      # default via 192.168.40.1
resolvectl dns || cat /etc/resolv.conf       # ${DNS_VIP} alone
dig +short example.com                        # an answer, from AdGuard
dig +short example.com @${PI_LAN_IP}          # an answer: rule 1 covers both addresses
dig +short acme-svlive.svlive.serraview.com   # 0.0.0.0: work.txt's names are refused
dig +short <a name AdGuard refuses the LAN>   # an answer: the household's lists stay off
curl -so /dev/null -w '%{http_code}\n' https://example.com   # 200: the internet
sudo dhclient -v -r <iface> && sudo dhclient -v <iface>      # a lease is released and taken again: the router answers DHCP
```

Every one of these must fail, over TCP rather than ping (06-segments.md §4):

```bash
for p in 22 80 443 3128 51821; do nc -vz -w3 ${PI_LAN_IP} $p; done
nc -vz -w3 ${PROXMOX_HOST} 8006
nc -vz -w3 ${DMZ_WEB_HOST} 80
nc -vz -w3 ${STANDBY_LAN_IP} 53               # with failover on: rule 1 names DNS_VIP, not this
nc -vz -w3 <a LAN laptop> 8080                # while `python3 -m http.server 8080` runs on it
nc -vz -w3 192.168.30.2 80                    # the IoT access point's UI, once that network exists
curl -skI -m5 http://<the 802.1Q switch>/     # its UI, from a work port
curl -skI -m5 https://<the 802.1Q switch>/    #   on whichever scheme it serves
curl -skI -m5 https://<the EAP723>/           # its UI, from the work SSID
curl -skI -m5 https://${ROUTER_IP}/           # no login page, on either of the router's
curl -skI -m5 https://192.168.40.1/           #   addresses, unless the firmware cannot hold its UI (§4.1)
```

Then the other directions, with `python3 -m http.server 8080` running on the
personal laptop, still on the work network:

```bash
nc -vz -w3 <that laptop's 192.168.40.x> 8080   # from a LAN machine: fails, rule 3
nc -vz -w3 <that laptop's 192.168.40.x> 8080   # from the IoT SSID: fails, rule 4
curl -skI -m5 https://<the EAP723>/           # from the LAN: its UI answers
```

The listener stands in for a work device, whose own firewall would refuse the
probe and prove nothing about the router. Disable rules 2 to 4 for a minute and
run the failures again. Those that still fail stop at the Pi's own rules (§2's
table). Then enable the rules and run everything once more.

Last, AdGuard's side, on the Pi:

```bash
./scripts/adguard-filters.sh --check          # OK for the work network's rules and client
make smoke                                    # the same, among the rest
```

AdGuard's query log and statistics hold none of the personal laptop's
lookups from the work network. Its lookups on the household SSID are there as
before.

## 11. Decisions for the operator

1. **Where work devices go**: decided, a network of their own. The alternatives
   were the IoT network as an interim and the LAN with `TRUSTED_ADMIN_NARROW=1`
   as a mitigation (§3).
2. **Ethernet**: decided, one 802.1Q switch where the work docks are, shared
   with the IoT access point. It is the Omada managed switch, with both docks on
   it. Its VLANs are set as §6 gives them once the network is built.
3. **Wi-Fi**: decided, a work SSID on the Omada EAP723, beside the household's
   (§5).
4. **DNS**: decided, AdGuard, with no log and none of the household's lists,
   refusing `work.txt`'s names alone (§7). Public resolvers kept the household
   out of the segment's lookups altogether, but cannot refuse a name to one
   network, and SVLive's reports carry the household's Wi-Fi out of the house.
5. **Visitors**: whether the work network may also carry visitors' devices. It
   is internet-only with client isolation, so a visitor on it gains nothing at
   home, and §10 can show that. The decision against guest access rests on no
   guest network here being shown to isolate (docs/decisions.md, No guest
   access). That decision is reopened only if the answer is yes.
6. **The LAN's reach into it**: closed both ways (proposed), or open from the
   LAN as the IoT network is. Nothing in the house needs to start a
   connection to a work device.
7. **The Pi's second layer**: the drop of unnamed routed networks in §8
   (proposed), a rule for the work network alone or nothing beyond the Pi's
   present rules. The drop makes `IOT_SUBNET` required for the IoT network's
   DNS, and needs an accept of its own for the work network's.
8. **Printing**: no exception (proposed), or one allow rule for the
   printer's address on 631 above rule 2.
9. **The household passphrase**: rotated once the work devices have moved
   (proposed).

## 12. Keeping it true

| What must hold | Where | Re-check after |
|---|---|---|
| On the router, VLAN 40 tagged on the switch's uplink port, which keeps VLAN 1 untagged with PVID 1. The same on the EAP723's port once it takes the main Wi-Fi router's place. On the switch, the docks' ports untagged with PVID 40 and out of VLAN 1 | the router's VLAN pages, the switch | a firmware update, an Omada re-adoption, recabling and any new LAN entry |
| The four rules enabled and in order, the DNS permit first | the router's access control | a firmware update |
| The segment's DHCP hands out `${DNS_VIP}` alone | the Work network's DHCP | an adoption: controllers default to the gateway |
| `WORK_SUBNET` the same in the Pi's and the standby's `.env`, and AdGuard's rules and client as `.env` and `work.txt` give them | `make validate` on both hosts, `make smoke` on the Pi | a change to the segment's range, a name added to `work.txt`, a restore of AdGuard |
| IPv6 off on the segment | the Work network | as for the LAN, 05-router.md §10 |
| The EAP723's work SSID on VLAN 40 with SSID isolation on, its household SSID untagged with isolation off, Guest Network off on both, Cloud Access off, and the radio as [11-vr-streaming.md](11-vr-streaming.md) §2 sets it | the Omada controller | each firmware update, re-adoption or restore of the controller: §10's first block, once per SSID |
| The `WORK` labels match the ports | the switch, the docks and both ends of the uplink's cable | any recabling |
| The household passphrase has changed since the last work device left the LAN | the EAP723's household SSID | once, and again if a work device ever goes back |

Export the router's configuration, encrypted, after the change (05-router.md
§11). The controller's own backups hold the EAP723's settings, and the site's
Device Account is in the password manager.

## 13. What this does not do

- **Inspect the devices.** What a work device does on the internet is
  between it and its employer, and nothing here sees it: no AdGuard log, no
  Squid, no CrowdSec.
- **Refuse what `work.txt` does not name.** An agent reaching its server by
  address, through a VPN or by another name passes (§7).
- **Validate the router.** `make validate` cannot see VLAN 40 or its rules.
  §10 is the only proof, and only when re-run.
- **Give the LAN's devices two layers.** As for the IoT network, the
  router's rules are all that stands between a work device and the
  household's phones, laptops and television.
- **Keep a work device off the LAN.** A work laptop given the household
  passphrase, or docked in a household port, is a LAN member again. The
  passphrase rotation and the labels are the controls, and nothing enforces
  either.
- **Protect the employer's data.** The employer's own controls do that. This
  keeps the household out of their way, and them out of the household's.
