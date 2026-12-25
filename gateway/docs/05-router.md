# The edge router: TP-Link ER7206

The router is part of this deployment, not context around it. Three of the
gateway's properties depend on settings that live here and nowhere else: what
the internet can reach, whether LAN clients resolve names through AdGuard and
whether the DMZ is a boundary at all.

This is written for the **ER7206** (1 SFP WAN, 1 RJ45 WAN, 2 changeable WAN/LAN,
2 LAN, 802.1Q throughout). Menu labels move between firmware releases, and
differ again under an Omada controller. So each section states **what must be
true** and how to prove it, with the setting named in the router's own
vocabulary. If a click path has drifted, the verification still holds.

---

## 1. Addressing

| Setting | Value | Why |
|---|---|---|
| LAN interface | `${ROUTER_IP}` on `${LAN_SUBNET}` | the Pi's `12-lan.network` sets this as its gateway |
| DHCP pool | excluding `${PI_LAN_IP}`, `${STANDBY_LAN_IP}`, `${DNS_VIP}`, the servers' fixed addresses `${PROXMOX_HOST}`, `${VM_APPS_HOST}`, `${VM_MEDIA_HOST}`, `${VM_PERSONAL_HOST}` and `${VM_RENOVATE_HOST}`, **and all of `${ADMIN_SUBNET}`** | a lease on any of them breaks DNS, a VM or the admin range (below) |
| Address reservation | reserve `${PI_LAN_IP}` to the Pi's MAC | belt and braces, and it documents the address in the router's own UI |
| Address reservation | reserve `${PROXMOX_HOST}` to the MAC of the host's `vmbr0`, and `${VM_APPS_HOST}`, `${VM_MEDIA_HOST}`, `${VM_PERSONAL_HOST}` and `${VM_RENOVATE_HOST}` to their VMs'. `make proxmox-vm` prints each VM's MAC | the host is static from its installer. Every route and monitor here names these addresses, and the firewall names the VMs' (docs/08-proxmox.md §1) |
| Address reservation | reserve `${STANDBY_LAN_IP}` to the standby's MAC: the Pi Zero 2 W's USB Ethernet adapter | the standby takes its first address from DHCP, until its `firewall-setup.sh` makes that address static. The reservation keeps an SSH session alive through the switch |
| `${DNS_VIP}` | excluded from the pool, and **never** reserved or bound to a MAC | it has no MAC of its own, so a reservation or an IP-MAC binding names one node's and refuses the other's (below) |

Neither the Pi nor the standby uses DHCP once installed. Reserving an address
does not configure it: it stops the router handing that address to something
else.

The pool leaves out every address a lease would break. The Pi and the standby
are statically addressed, and `${DNS_VIP}` is held by whichever of them is
healthy, so a lease on any of the three is a slow-motion outage. Keep
`${STANDBY_LAN_IP}` out even before the standby exists. Once failover is on, the
Pi's firewall and keepalived accept VRRP from that address, so whatever holds it
can bid for `${DNS_VIP}`. A VM's address leased to another device makes that
device the VM to the Pi: `recovery-refused` answers it 418 at the recovery
tools, and `input` drops it from SSH and wg-easy's API. `make smoke` fails a
VM's address that a device other than a Proxmox guest answers ARP for, or that
two devices answer for. `${ADMIN_SUBNET}` is what `chain-admin` enforces, so a
lease inside it hands out administrative reach.

### ARP defences

The ER7206's ARP-spoofing defence and IP-MAC binding, and a managed switch's ARP
inspection or IP source guard (DHCP-snooping features, under Omada: ARP
Detection and IP Source Guard), all assume one address has one MAC. `${DNS_VIP}`
deliberately has two, one at a time. keepalived answers ARP for it with the MAC
of whichever node holds it, and announces every move with gratuitous ARP
(docs/07-standby.md). So:

- **no binding for `${DNS_VIP}`**, ever.
- bind `${PI_LAN_IP}` and `${STANDBY_LAN_IP}` each to its own MAC if you use
  binding at all, and **never** set the defence to permit only packets that
  match a binding: that drops the VIP's ARP from whichever node holds it.
- on a switch doing ARP inspection or DHCP snooping, **trust both nodes' ports**
  or give each a static binding. Both are statically addressed, so snooping
  never sees a lease to learn them from, and a gratuitous ARP for `${DNS_VIP}`
  can come from either.

These are the vendors' mechanisms as described, not as tested: none has been
seen on this unit's firmware. What must be true is that a gratuitous ARP from
either node for `${DNS_VIP}` reaches and updates every client. Drill 5 in
docs/07-standby.md §11 is the test that shows it.

### IPv6: off on the LAN

IPv6 is off end to end (docs/decisions.md, IPv6 is off end to end). Nothing in
this deployment filters or resolves it: AdGuard publishes 53 on IPv4 addresses,
Unbound does not speak IPv6, the host bouncer's IPv6 set is disabled and
`gateway.nft` was written for IPv4. So the router offers the LAN none of it: no
router advertisements, no DHCPv6 and no prefix delegated to the LAN, whatever
the ISP offers on the WAN. A device that is offered IPv6 takes a resolver
AdGuard never sees and a path no rule here was written for, and nothing at home
stops working to say so. Where this unit's firmware keeps the LAN's IPv6 setting
has not been seen here.

The Pi asks. Each `make smoke`, the daily one included, sends one router
solicitation on the LAN, as a device does when it joins, and fails if a router
answers with a way out, a public prefix or a DNS server, naming the router's
MAC. A Thread border router, such as a smart speaker, advertises a private
prefix for its own mesh alone, and is noted. The Pi itself takes no IPv6 address
or route whatever is advertised: from `make dmz` on it ignores the
advertisements (`IPv6AcceptRA=no` in its `12-lan.network`), and its firewall,
which admits no ICMPv6, drops them besides.

From a client, `./scripts/client-check.sh` fails an IPv6 resolver beside the
advertised one, and by hand:

```bash
ip -6 addr show scope global    # nothing: link-local fe80:: addresses are normal
ip -6 route show default        # nothing
```

## 2. DNS: advertise one resolver, and only one

Set the DHCP-advertised DNS server to `${DNS_VIP}` when failover is on, and to
`${PI_LAN_IP}` while it is off, which is while `DNS_VIP` and `STANDBY_LAN_IP`
are empty in `.env`. Leave the secondary **empty** either way. On a standalone
ER7206 that is the LAN entry's DHCP Primary DNS, under **Network > LAN**. Under
a controller, the LAN network's DHCP **DNS Server**, set to *Manual*: *Auto*
advertises the router itself. The labels are TP-Link's guides', as in §4.

Make the change only once AdGuard answers: `make smoke` passes its DNS lines,
or `dig @${PI_LAN_IP} example.com` returns an address. AdGuard serves no DNS
at all until its setup wizard is done (docs/01-install.md, Post-install), so
every device that renews its lease before then is left with none.

`${DNS_VIP}` is not a machine. keepalived keeps it on the Pi while the Pi's
AdGuard, Unbound and clock pass their probes. When they do not, it moves it to
the standby, a Pi Zero 2 W at `${STANDBY_LAN_IP}`. Clients never learn which
node answered, which is the point of it. docs/07-standby.md has the mechanism.

This is the setting most often "improved" into breaking the system. Adding
`1.1.1.1`, or the router itself, as a secondary does not add redundancy: clients
pick between advertised resolvers freely, so roughly half of internal name
lookups bypass AdGuard. Those miss the `*.${DOMAIN} → ${PI_LAN_IP}` rewrite and
fail, since `${DOMAIN}` publishes no records. The symptom is the worst kind:
services work intermittently, per device, with no pattern.

Advertising the two nodes' own addresses, or `${STANDBY_LAN_IP}` beside
`${DNS_VIP}`, fails more quietly and just as surely. Both nodes hold the
rewrite, so names keep resolving. But the standby carries deliberately lean
blocklists, sized for 512 MB. A share of every device's lookups would be
filtered by the smaller set all the time, not only during a takeover. Which
share depends on each client's choice of resolver. How soon a client abandons a
resolver that has stopped answering is its own timeout, different on every
operating system. The failover that one floating address makes identical for
every device becomes per-device again.

`${PI_LAN_IP}` alone still works, without failover: when the Pi's AdGuard stops,
so does DNS on every device. With failover off, that is the arrangement, chosen
knowingly. With it on, `client-check.sh` fails all of these.

**Switching an existing LAN over.** A client learns its DNS server when it
renews its lease, so the change reaches each device on its own schedule.

1. At least one full lease period before the switch, lower the lease time to an
   hour. Every client is then on the short lease when the advertised server
   changes.
2. Switch to `${DNS_VIP}`.
3. Wait an hour, then put the lease time back.

Until a device renews, it keeps `${PI_LAN_IP}`, which still answers, with no
failover.

**Any outbound DNS rule must exempt both nodes**, or the Pi alone while failover
is off. docs/06-segments.md §2.2 discusses such a rule: an ACL here that denies
53 and 853 to everything but the LAN's own resolvers. Whether this unit can
enforce one is unconfirmed (docs/gaps.md, item 12). If you add one, it must
exempt **both `${PI_LAN_IP}` and `${STANDBY_LAN_IP}`** as sources. Each node's
Unbound recurses to the root servers from its own host address. Exempt only the
Pi, and the standby's recursion dies silently. Its keepalived probes are local,
so it keeps its place in the election. The first anyone hears of it is the whole
LAN getting SERVFAIL during the next takeover, unless the standby's daily smoke
test says so first.

Exempting `${DNS_VIP}` does nothing. keepalived adds it as a secondary address,
which is never chosen as a source, so no query to an outside resolver is ever
sent from it.

`make smoke` asks the LAN's DHCP for an offer, from the Pi's own MAC with no
lease taken, and fails one that hands out more or other than that one address.
It fails a second DHCP server too, since a box answering beside the router
hands out its own resolver. What a device does with what it was handed shows
only on the device. Verify from a LAN client:

```bash
nslookup traefik.${DOMAIN}      # Server: ${DNS_VIP} (${PI_LAN_IP} with failover off), answering ${PI_LAN_IP}
./scripts/client-check.sh       # one advertised resolver, and with failover on the standby holds the rewrite
```

## 3. Port forwarding: exactly one thing

Under the router's NAT / Virtual Server configuration, forward to
`${PI_LAN_IP}`:

| External | Protocol | Internal | For |
|---|---|---|---|
| `${WG_PORT}` | UDP | `${WG_PORT}` | WireGuard |

A forward here reaches the Pi only while the router holds the WAN address
itself. `make wan ROUTER_WAN=<the WAN address on the router's status page>`
on the Pi says whether it does, and what to ask of the ISP or its modem when
it does not (docs/02-networking.md, The endpoint from away).

Nothing else, ever. Nothing on the gateway is published to the internet: every
service answers the LAN and WireGuard peers only (docs/decisions.md, Nothing is
public but WireGuard). Certificates come through DNS-01, which needs no open
port. **Delete any forward of 80/tcp, 443/tcp or 443/udp** left from an earlier
design. One put back by mistake publishes nothing by itself: `gateway.nft` drops
callers from outside the LAN on their way to Traefik, and every route carries an
allowlist. But it hands the internet a TLS handshake and a 403 where it now
meets silence.

Two router features must stay **off**:

- **UPnP.** It exists to let any LAN device open a port through the boundary
  without being asked. That is the exact opposite of "nothing is public by
  accident", and it silently undoes the enumeration above.
- **DMZ host** (the router's single-address forward-everything setting). It
  shares a name with this project's DMZ and is its opposite: it removes a
  boundary rather than adding one. See docs/02-networking.md.

Also disable remote/WAN management of the router itself, and let its admin
interface answer `${ADMIN_SUBNET}` alone (§11).

## 4. VLAN 20: the router must switch it, never route it

This is the section that decides whether the DMZ means anything.

```mermaid
flowchart TB
  NET(["Internet"]) --> WAN

  subgraph RTR["TP-Link ER7206"]
    direction TB
    WAN["WAN: routes, NATs and forwards exactly<br/>${WG_PORT}/udp, WireGuard"]
    L3["layer 3: the LAN's default gateway.<br/>Ordinary LAN traffic leaves through here"]
    SW["layer 2 only for VLAN ${DMZ_VLAN_ID}:<br/>port membership, no IP address, no DHCP scope"]
  end

  LANC(["LAN clients"]) --> L3
  L3 --> WAN
  L3 -->|"only ${DMZ_SUBNET}, and only because of the<br/>static route: ${DMZ_SUBNET} via ${PI_LAN_IP}"| ETH0
  WAN -->|"the one forwarded port,<br/>which terminates ON the Pi"| ETH0

  subgraph PI["Raspberry Pi 4, the only layer-3 device on VLAN ${DMZ_VLAN_ID}"]
    direction TB
    ETH0["${LAN_IF}: untagged, ${PI_LAN_IP}"]
    VLIF["${DMZ_IF}: tagged, ${DMZ_PI_IP}<br/>gateway.nft's forward chain runs here"]
  end

  ETH0 --- VLIF
  SW -.->|"tagged frames, switched, never routed"| VLIF
  DMZH(["DMZ hosts: static addresses,<br/>${DMZ_PI_IP} as their gateway"]) --- SW

  SW -.->|"if the router is EVER given an address in<br/>${DMZ_SUBNET} it routes this itself,<br/>and every rule in gateway.nft is bypassed"| L3
```

The division of labour is the whole section: the router **switches** VLAN
`${DMZ_VLAN_ID}` and the Pi **routes** it. Two edges carry the consequences. The
static route is what makes LAN→DMZ work at all (§5). The dashed edge back into
the router's layer 3 is the failure this section exists to prevent (below).

In standalone mode, the ER7206 can carry VLAN 20 between the Pi and the Proxmox
host. It is then the managed switch the design requires, and only ever a **layer
2** participant. It must have no IP address in `${DMZ_SUBNET}` and no DHCP
server on that VLAN. Under an Omada controller it cannot confine the VLAN to two
ports, so a managed switch has to carry it (step 1 below).

**This house's cabling.** The modem is on the router's WAN port. The router's
four LAN-capable ports hold the Pi, the Proxmox host, the main Wi-Fi router and
the uplink of an Omada managed switch. Every other wired device hangs off that
switch:

- the IoT network's access point, the spare Wi-Fi router
- the docks of work laptops 1 and 2
- PC 1, PC 2 and the TV
- an unmanaged gigabit switch for the Steam Machine and the PlayStation 5

The router switches the DMZ here, in standalone mode. Neither the main Wi-Fi
router's port nor the switch's uplink is ever a member of VLAN `${DMZ_VLAN_ID}`.
A member port would put every device behind it one `ip link add` from the DMZ
hosts, past the Pi. The unmanaged gigabit switch has no VLANs at all. It
forwards a tagged frame like any other, so its port on the Omada switch carries
VLAN 1 alone.

```mermaid
flowchart LR
  MODEM(["the modem"]) ---|"WAN"| RTR["TP-Link ER7206<br/>${ROUTER_IP}"]
  RTR ---|"VLAN 1 untagged,<br/>VLAN ${DMZ_VLAN_ID} tagged"| PI["the Raspberry Pi 4<br/>${PI_LAN_IP}"]
  RTR ---|"VLAN 1 untagged,<br/>VLAN ${DMZ_VLAN_ID} tagged"| PVE["the Proxmox host<br/>${PROXMOX_HOST}"]
  RTR ---|"VLAN 1 alone"| WIFI["the main Wi-Fi router,<br/>bridged as an access point"]
  RTR ---|"VLAN 1 untagged,<br/>VLAN 30 and 40 tagged once built,<br/>never VLAN ${DMZ_VLAN_ID}"| OSW

  subgraph OMADA["the Omada managed switch"]
    direction LR
    OSW["its uplink port"]
    OSW ---|"VLAN 30, once set"| IOTAP["the spare Wi-Fi router,<br/>the IoT network's access point"]
    OSW ---|"VLAN 40, once set"| DOCK1["work laptop 1's dock"]
    OSW ---|"VLAN 40, once set"| DOCK2["work laptop 2's dock"]
    OSW ---|"VLAN 1"| PC1["PC 1"]
    OSW ---|"VLAN 1"| PC2["PC 2"]
    OSW ---|"VLAN 1"| TV["the TV"]
    OSW ---|"VLAN 1 alone"| GSW
    subgraph GAMES["the gaming switch, unmanaged"]
      direction LR
      GSW["its uplink"]
      GSW --- STEAM["the Steam Machine"]
      GSW --- PS5["the PlayStation 5"]
    end
  end
```

Until the switch's VLANs are set, every port on it is on VLAN 1.
[09-iot.md](09-iot.md) §6 and [10-work-devices.md](10-work-devices.md) §6 set
the IoT and work networks' ports and the uplink's trunk.

| Port | VLAN 1 (LAN) | VLAN `${DMZ_VLAN_ID}` |
|---|---|---|
| to the Pi | untagged | **tagged** |
| to the Proxmox host | untagged | **tagged** |
| to the main Wi-Fi router | untagged | **not a member** |
| to the Omada switch's uplink, and so to every device behind it | untagged | **not a member** |
| to the standby (Pi Zero 2 W), wherever it is patched in | untagged | **not a member** |
| to a physical DMZ device | not a member | untagged |
| everything else | untagged | not a member |

The standby is named because copying the Pi's port settings for it is the
natural mistake. It has no VLAN interface and nothing to do with the DMZ. A
tagged membership delivers the DMZ's frames to its adapter and leaves it one
`ip link add` away from joining the segment. With the router's ports full, it
would take a port on the Omada switch here. The uplink's row is then its row,
and its own port on the switch is VLAN 1 untagged and a member of nothing
else.

**If the router holds an address in `${DMZ_SUBNET}`, it will route between the
DMZ and the LAN itself, and every rule in `gateway.nft` is bypassed.** The Pi
drops DMZ→LAN. A DMZ host that can use the router as its gateway simply goes
around the Pi. Nothing warns you: the DMZ keeps working and quietly stops
isolating.

So: create VLAN `${DMZ_VLAN_ID}` as port membership only. Do not create a LAN
interface, IP address or DHCP scope for it. DMZ hosts are statically addressed
with `${DMZ_PI_IP}` as their gateway, which is the Pi.

**This prohibition is specific to VLAN 20.** Creating a *network* (a VLAN ID
with its own subnet, gateway address and DHCP scope) is the ordinary way to add
a segment on this router. A segment for a television or for IoT devices requires
one. Same screen, same fields, opposite requirement: for those it is mandatory,
and for VLAN `${DMZ_VLAN_ID}` it silently voids every DMZ rule in `gateway.nft`.
Check which VLAN ID is in the field before saving. The segmentation questions
themselves are worked through in [06-segments.md](06-segments.md), and how to
build the IoT network in [09-iot.md](09-iot.md).

### Step by step

The menu labels are those of TP-Link's guides and FAQs for the ER7206 and for
Omada Controller 5. They were read rather than seen on this unit, and firmware
moves them. What each step has to achieve is stated beside it, and step 8 proves
it.

**1. Decide what switches VLAN `${DMZ_VLAN_ID}`.**

- **The ER7206 in standalone mode**, with the Pi and the Proxmox host on two
  of its LAN ports. Its VLAN page sets membership port by port, so the table
  above can be followed exactly.
- **A managed switch**, with the Pi, the Proxmox host and the router's uplink on
  it. The switch carries VLAN `${DMZ_VLAN_ID}` between the Pi and Proxmox, and
  the router is not a member at all. With only four LAN-capable ports on the
  router, a switch is likely anyway. Under an Omada controller, it is the only
  shape that works. There, TP-Link describes a network of purpose *VLAN* as
  added, tagged, to every LAN port of the gateway, an access point's and the
  standby's uplinks included. A network of purpose *Interface* gives the router
  an address and DHCP in `${DMZ_SUBNET}`. Neither holds the VLAN to two ports.

This house has the first shape (the cabling above), and its Omada controller
manages the EAP723 and the Omada switch alone, never the router
(docs/decisions.md, An Omada controller for the access point and the switch).
Adopted, the router would tag VLAN `${DMZ_VLAN_ID}` on every LAN port, the main
Wi-Fi router's and the Omada switch's uplink included. It would then reach every
device behind them. A change of mind therefore waits for the second shape: a
managed switch beside the router that holds the Pi, the Proxmox host, the main
Wi-Fi router, the Omada switch's uplink and the router's own uplink. The Omada
switch sits beyond the router, not beside it, so it is not that switch.

Adopting the router into a controller replaces its standalone configuration,
so settle the mode first.

**2. The VLAN, as port membership only**, on a standalone ER7206:

1. **Network > VLAN > VLAN**, *Add*. Give it VLAN ID `${DMZ_VLAN_ID}` and a name
   such as `DMZ`, with exactly these member ports:
   - the Pi's port, egress **TAG**.
   - the Proxmox host's port, egress **TAG**.
   - the port of a physical DMZ device, if there is one, egress **UNTAG**.

   Leave every other port out, the main Wi-Fi router's port and the Omada
   switch's uplink above all.
2. **Network > VLAN > Port**: leave the PVID of the Pi's and the Proxmox
   host's ports at 1, because their untagged frames are LAN traffic. A port
   serving a physical DMZ device alone gets PVID `${DMZ_VLAN_ID}`, and comes
   out of VLAN 1 on the VLAN page.
3. **Network > LAN**: add **nothing** for VLAN `${DMZ_VLAN_ID}`. An entry there
   is what gives the router an address and a DHCP scope in a VLAN, and TP-Link
   adds that it tags that VLAN on every LAN port as well. The list keeps its
   one entry, the LAN, on VLAN 1.

**3. The static route** (§5). Standalone: **Transmission > Routing > Static
Route**, *Add*: Destination IP the network address of `${DMZ_SUBNET}`, Subnet
Mask `255.255.255.0`, Next Hop `${PI_LAN_IP}`, Interface the LAN, Metric left
at its default. Under a controller: **Settings > Transmission > Routing >
Static Route**, *Create New Route*, Route Type *Next Hop*, with the same
destination and next hop.

**4. What stays off** (§3): **Transmission > NAT > NAT-DMZ** holds no enabled
entry, and **Services > UPnP** is off. NAT-DMZ is the router's "DMZ host",
which shares nothing with this segment but the name.

**5. On a managed switch**, where one does the switching:

| Port | VLAN 1 | VLAN `${DMZ_VLAN_ID}` | PVID |
|---|---|---|---|
| the Pi | untagged | tagged | 1 |
| the Proxmox host | untagged | tagged | 1 |
| a physical DMZ device | not a member | untagged | `${DMZ_VLAN_ID}` |
| the uplink to the router | untagged | **not a member** | 1 |
| the main Wi-Fi router, the Omada switch's uplink, the standby, an access point, everything else | untagged | not a member | 1 |

With an Omada switch under a controller, the Pi's and Proxmox's ports take a
port profile whose native network is the LAN and whose tagged network is the
DMZ. Keep that network off the gateway where the controller allows it. Where
it does not, connect nothing to the router's LAN ports but the switch's
uplink, so the VLAN it floods there reaches nothing.

**6. Proxmox.** `make proxmox-host` makes `vmbr0` VLAN-aware, as the node's
**VLAN aware** tick does (docs/08-proxmox.md §5). On each DMZ guest,
**Hardware > Network Device** (a container's **Network**): bridge `vmbr0`,
VLAN Tag `${DMZ_VLAN_ID}`. Inside the guest, static addressing, since nothing
serves DHCP on the DMZ:

| Setting | Value |
|---|---|
| address | its own, `${DMZ_WEB_HOST}/24` for the web host |
| gateway | `${DMZ_PI_IP}`, the Pi |
| DNS | `${PI_LAN_IP}`, the only resolver the DMZ may use |

The Proxmox host itself takes no address in VLAN `${DMZ_VLAN_ID}`, no
`vmbr0.${DMZ_VLAN_ID}` interface, for the reason the router takes none. And
every other guest on `vmbr0` takes VLAN Tag 1, never none: with no tag,
Proxmox makes its port a member of VLAN `${DMZ_VLAN_ID}` as well, and root in
it can join the DMZ past the Pi (docs/08-proxmox.md §5).

**7. The Pi.** `make dmz` creates `${DMZ_IF}`, VLAN `${DMZ_VLAN_ID}` on
`${LAN_IF}`, with `${DMZ_PI_IP}/24`. Then it loads the ruleset. Type `keep`
within 120 seconds. On a first run, and whenever `trusted_admin` changes, it
first asks whether a fresh SSH login from another terminal succeeded, inside the
same 120 seconds. The session that applied the ruleset proves nothing about the
next one ("Applying it safely" in [02-networking.md](02-networking.md)). After a
DMZ value in `.env` changes, `make reload` does the same.

**8. Prove it, one link at a time.** Stop at the first check that fails:

```bash
# On the Pi: the VLAN interface exists, holding the DMZ's gateway address
ip -d link show ${DMZ_IF}               # vlan protocol 802.1Q id ${DMZ_VLAN_ID}
ip -4 addr show ${DMZ_IF}               # inet ${DMZ_PI_IP}/24

# On the Pi, while a DMZ host pings ${DMZ_PI_IP}: tagged frames arrive.
# Nothing here means a port on the path is not a tagged member.
sudo tcpdump -eni ${LAN_IF} -c 4 vlan ${DMZ_VLAN_ID}

# From a DMZ host: the Pi is its gateway, and nothing else answers in the
# segment. An address in the sweep that is neither the Pi nor a DMZ host, above
# all one with the router's MAC ('ip neigh show ${ROUTER_IP}' on the Pi), is a
# way around the Pi.
ip route                                # default via ${DMZ_PI_IP}
nmap -sn -n ${DMZ_SUBNET}               # the Pi and the DMZ hosts, nothing else
ping -c1 ${ROUTER_IP}                   # no reply: DMZ->router is dropped

# From a LAN client: the static route, and a transfer that does not stall
ip route get ${DMZ_WEB_HOST}            # via ${ROUTER_IP}, which forwards to the Pi
curl -so /dev/null -w '%{size_download} bytes\n' http://${DMZ_WEB_HOST}/<a large file>

# From a personal Linux laptop on Ethernet alone, once on a VLAN 1 port of
# the Omada switch and once on a LAN port of the main Wi-Fi router: the DMZ
# cannot be joined by tagging. Meanwhile, on the Pi, run
#   sudo tcpdump -eni ${LAN_IF} vlan ${DMZ_VLAN_ID} and ether src <its MAC>
# A frame there means that path's router port is a member.
sudo ip link add link <iface> name dmztest type vlan id ${DMZ_VLAN_ID}
sudo ip addr add <an unused address in ${DMZ_SUBNET}>/24 dev dmztest
sudo ip link set dmztest up
ping -c3 -W1 ${DMZ_PI_IP}               # no reply, and nothing in the capture
sudo ip link del dmztest
```

The LAN client's transfer tests something the rest cannot. Its traffic reaches
the DMZ through the router and the static route, but the replies come back
through the Pi straight to the client. So the router sees one half of every
flow, and how its stateful firewall treats such a flow is not documented. A
connection that opens and then stalls is the sign. Route the DMZ from that
client directly, which takes the router out of the path:

```bash
sudo ip route add ${DMZ_SUBNET} via ${PI_LAN_IP}
```

Then run §9's checklist.

## 5. Static route to the DMZ

The Pi's firewall permits LAN→DMZ. But LAN clients send everything to their
default gateway, the router, which does not know where `${DMZ_SUBNET}` is unless
told. Add one static route:

| Destination | Next hop | Interface |
|---|---|---|
| `${DMZ_SUBNET}` | `${PI_LAN_IP}` | LAN |

Without it, administering DMZ hosts from a LAN machine fails while the same
thing from the Pi succeeds, which reads as a firewall problem and is not one.

**Do not add a route for `${WG_SUBNET}`.** A peer reaches no LAN device:
`gateway.nft` drops `wg0` to every private address. What a peer sends to the
internet, wg-easy source-NATs to `${PI_LAN_IP}` first. A route for the VPN range
is unnecessary. Adding one invites the assumption that LAN hosts can reach the
peers, which they cannot either (docs/02-networking.md).

## 6. WAN, MTU and latency

- **Connection type** as your ISP requires. On **PPPoE, set the WAN MTU to
  1492**. The Pi clamps MSS in its `forward` chain, but only for the traffic it
  forwards: the DMZ's and the VPN's. Ordinary LAN egress goes LAN → router → WAN
  and never touches the Pi, so its MTU is the router's alone.
- **Bandwidth control**, set to roughly 90 to 95% of your measured line rate, is
  the crude bufferbloat control this router offers. If "the internet feels slow"
  under load, this changes more than any cache will: it moves the queue from the
  ISP's buffer, where you cannot manage it, to the router's, where you can.
  Measure first: an incorrectly low cap is indistinguishable from a slow
  connection.
- **Attack Defense / DoS protection** is safe to enable. It acts on packet rates
  at the WAN, before anything reaches the Pi.

Destination NAT preserves the source address, which the geoblock judges on every
new WireGuard handshake (docs/decisions.md, A new WireGuard handshake comes from
`GEO_ALLOW`'s countries alone). Do not put anything between the WAN and the Pi
that rewrites source addresses. A proxy or ALG in that path makes every caller
look like the router, whose private address the geoblock admits.

## 7. Leave the router's VPN alone

The ER7206 terminates IPsec, OpenVPN, L2TP, PPTP and, on current firmware,
WireGuard. This deployment uses none of them. Remote access is wg-easy on the
Pi, and the reason is not preference:

- Peers must keep their `${WG_SUBNET}` addresses. Traefik's `lan-only`
  middleware and CrowdSec's `clientTrustedIPs` are both written against that
  range. The design goes to some trouble to preserve it end to end: host
  networking for wg-easy, and published ports that keep each client's address.
- A router-terminated tunnel lands traffic directly on the LAN, behind nothing.
  It does not traverse `gateway.nft`, the firewall bouncer or any Traefik chain.
  Remote access would then be governed by a second policy that no part of this
  repository describes or validates.

Two remote-access paths mean two policies, one of them unaudited
(docs/decisions.md, Rejected: the router's own VPN). Forward `${WG_PORT}/udp` to
the Pi and leave the router's VPN section empty.

## 8. Omada controller mode

Not used: the household's Omada controller manages the EAP723 and the Omada
switch, never the router (docs/decisions.md, An Omada controller for the access
point and the switch). This section stays for a change of mind.

Everything above holds if the ER7206 is adopted by an Omada controller. Only
the location changes. The settings worth re-checking after adoption, because
controller defaults differ from standalone ones:

- the DMZ VLAN is carried by a managed switch and not by the router. A
  network of purpose *Interface* gives the router an address in it, and one of
  purpose *VLAN* is tagged on every LAN port of the gateway (§4, step 1). This
  house's main Wi-Fi router and Omada switch hang off the router's ports, so
  a switch beside the router, holding them, comes before the adoption.
- the DHCP DNS for the LAN network is still `${DNS_VIP}` alone, or
  `${PI_LAN_IP}` alone with failover off, not "auto": controllers commonly
  default to advertising the gateway itself.
- the pool still excludes every address §1 lists, and no ARP defence the
  controller enables binds `${DNS_VIP}`.
- the controller's own management is now the router's: §11's account,
  HTTPS and `${ADMIN_SUBNET}` rules apply to the controller's UI and its host
  too.

Adopting a router re-pushes its whole configuration. Re-verify §1, §2, §4 and
§5 afterwards rather than assuming the settings survived.

## 9. Checklist

Against a freshly configured router, all of these should hold:

```bash
# From a LAN client
nslookup traefik.${DOMAIN}          # Server: ${DNS_VIP} (${PI_LAN_IP} with failover off) -> ${PI_LAN_IP}
dig +short traefik.${DOMAIN} @${STANDBY_LAN_IP}   # with failover on -> ${PI_LAN_IP}: the standby holds the same rewrite
ip route get ${DMZ_WEB_HOST}        # -> via ${ROUTER_IP}, which forwards to the Pi
curl -so /dev/null -w '%{http_code}\n' https://traefik.${DOMAIN}   # -> 200/302, not a router login page

# From a DMZ host
ip route                            # default via ${DMZ_PI_IP}
dig @${PI_LAN_IP} example.com       # -> answers: DNS is the DMZ's one allowed service
curl -sI https://www.${DOMAIN}      # -> 403 from Traefik: reachable, and it is the DMZ's other service
ping -c1 ${ROUTER_IP}               # -> no reply: DMZ->router is dropped
ping -c1 <any LAN device>           # -> no reply: DMZ->LAN is dropped
nc -vz -w3 ${PI_LAN_IP} 22          # -> times out: dropped, not rejected
nc -vz -w3 ${PI_LAN_IP} 3128        # -> times out: Squid is not offered to the DMZ

# From outside (mobile data), WireGuard off: resolve the NAMES, not a
# remembered address. A record going stale is the failure this catches.
dig +short ${WG_HOST} @1.1.1.1          # must equal the current WAN address
dig +short traefik.${DOMAIN} @1.1.1.1   # nothing: the private zone publishes no records
nc -vz -w3 "$(dig +short ${WG_HOST} @1.1.1.1)" 443   # times out: only WireGuard is forwarded
nc -vz -w3 "$(dig +short ${WG_HOST} @1.1.1.1)" 22    # times out: SSH is never forwarded

# The same phone with WireGuard on
curl -so /dev/null -w '%{http_code}\n' https://media.${DOMAIN}     # -> 200/302: through the tunnel, resolved by AdGuard
curl -so /dev/null -w '%{http_code}\n' https://traefik.${DOMAIN}   # -> 403: the recovery tools answer the LAN alone
nc -vz -w3 ${PI_LAN_IP} 22                                        # -> times out: no peer reaches sshd

# On the Pi, then from a machine in ${ADMIN_SUBNET}
make smoke                  # the router offers the Pi no UPnP, NAT-PMP, SNMP, SSH, Telnet or web UI
curl -skI https://${ROUTER_IP}/     # from the admin range: the login page, so administration still works
```

A Cloudflare anycast address for `${WG_HOST}` rather than your own means the
record is proxied, which breaks WireGuard entirely. Set it DNS-only
(docs/01-install.md, Post-install).

The failures are the DMZ working. The two successes prove it is not merely
unplugged. If a failure turns into a success, the router is routing VLAN
`${DMZ_VLAN_ID}` and §4 has not been applied. If the two successes fail, the
problem is the gateway rather than the router. The DMZ's DNS and Traefik access
is granted in the firewall's `forward` chain, because published container ports
are DNAT'd and never reach `input` (AGENTS.md invariant 11).

**Pinging the Pi itself from the DMZ is not a test.** The `input` chain accepts
`echo-request` on every interface, above the DMZ rules. So the Pi answers on any
of its addresses, `${PI_LAN_IP}` included. That is deliberate, and it is not the
DMZ leaking: those packets terminate on the Pi rather than crossing it. What
must fail is traffic *through* the Pi to another LAN host, which the `forward`
chain drops. Test with a LAN device, not the gateway.

---

## 10. What else the router holds, and when to re-check it

Three of this deployment's properties depend on §2, §4 and §5. Anything you
attach to the LAN adds settings here that nothing in this repository can render
or validate either. Their failure mode is the one §4 describes: it keeps working
and stops enforcing.

| Setting | Where | Re-check after |
|---|---|---|
| Address reservations for the Pi, the standby, the Proxmox host and its VMs, the TV, the main Wi-Fi router, the IoT access point and the Omada switch | DHCP | a firmware update or an Omada re-adoption |
| The DHCP pool still excludes `${ADMIN_SUBNET}` | DHCP | the same: a re-pushed pool is how a television becomes an administrator |
| The DHCP pool still excludes `${PI_LAN_IP}`, `${STANDBY_LAN_IP}` and `${DNS_VIP}` | DHCP | the same: a lease on `${DNS_VIP}` is an ARP fight with whichever node holds it |
| DHCP pool size | DHCP | bridging an access point: every wireless device now takes a lease from here |
| Advertised DNS: still `${DNS_VIP}` alone, or `${PI_LAN_IP}` alone with failover off | DHCP | any adoption. Controllers default to advertising the gateway |
| IPv6 still off on the LAN: no advertisements, no DHCPv6, no delegated prefix | the LAN's IPv6 setting, §1 | a firmware update, an Omada re-adoption or a change of ISP or plan, checked from a client, since the Pi cannot see it (§1) |
| No reservation or IP-MAC binding for `${DNS_VIP}`, and no ARP defence set to permit matching entries only | DHCP, ARP defence | any adoption or newly enabled ARP or anti-spoofing feature (§1) |
| Both nodes' switch ports trusted, or statically bound, wherever ARP inspection or DHCP snooping runs | the switch | any switch configuration change |
| The main Wi-Fi router's port: VLAN 1 untagged with PVID 1, and a member of nothing else. The Omada switch's uplink port: VLAN 1 untagged with PVID 1 and the IoT and work VLANs tagged, **never** VLAN `${DMZ_VLAN_ID}`. Every device behind the switch takes its VLAN from that port and from its own port on the switch | port VLAN membership | recabling or any switch configuration change |
| The IoT network: its VLAN tagged on one router port alone, the Omada switch's uplink. On the switch it is untagged on the access point's port alone, with that PVID. Its DHCP hands out `${DNS_VIP}` alone, and its three rules are enabled and in order (09-iot.md §12) | Network > LAN, Network > VLAN, access control | a firmware update, an Omada re-adoption, a new LAN entry or recabling |
| The standby's port, here on the Omada switch: untagged VLAN 1 and a member of nothing else, behind an uplink that is **not** a member of VLAN `${DMZ_VLAN_ID}` | port VLAN membership | the same |
| VLAN `${DMZ_VLAN_ID}` still has only the Pi's and Proxmox's ports as tagged members, and no LAN entry of its own | Network > VLAN, Network > LAN | a firmware update, an Omada re-adoption, a new port or a new LAN entry (§4) |
| Any outbound DNS ACL exempts `${PI_LAN_IP}`, and `${STANDBY_LAN_IP}` with failover on | ACL | adding or editing one (§2) |
| The NAT / Virtual Server list is still §3's rows and nothing else, UPnP off | NAT | anyone adding a games console: see below |
| Bandwidth Control, if set | §6 | a change of line rate |
| `${WG_HOST}`'s A record still points at the current WAN address and is DNS-only. `${DOMAIN}` still has no address records | the DNS provider, not the router | any WAN address change: `make smoke` notices both |
| The web UI and SSH answer `${ADMIN_SUBNET}` alone. Telnet, SNMP, remote and cloud management off | System Tools > Admin Setup, §11 | a firmware update or an Omada adoption: `make smoke` notices what the Pi can see |
| Block Ping from WAN on, and every unused ALG off | Attack Defense, ALG, §11 | a firmware update |
| Firmware current for the hardware version | System Tools | each TP-Link advisory for the ER7206 |
| Its reboot schedule, Sunday at 04:00 here, as `ROUTER_REBOOT` in `.env` gives it. The Pi's own reboot follows it by 45 minutes (docs/decisions.md, The Pi reboots once a week, after the router) | its reboot schedule | a firmware update, or any change to it: set `ROUTER_REBOOT` to match, and `make validate` keeps the Pi's clear of it |

**Only what you export is backed up.** `backup.sh` archives Podman volumes, the
Authentik dump and `.env`. Of the router, it archives only the newest export you
have put, encrypted, in `${BACKUP_DEST}/router/` (§11). Export after any change,
or this checklist is the only record of what the correct state was.

**The console trap.** A games console on the LAN reports a strict or moderate
NAT type and can degrade party chat. The fix everyone reaches for is turning
UPnP on. That silently undoes §3's enumeration, and is exactly the kind of
decision docs/decisions.md exists to record. The alternative is a scoped static
forward to that console's reserved address, priced against §3's "nothing else,
ever". The house has two consoles, the Steam Machine and the PlayStation 5, on
the LAN behind the Omada switch. Neither has a forward, so both report a strict
or moderate NAT type until the operator decides otherwise.

Consumer devices (the television, a downstream Wi-Fi router and IoT) are worked
through in [06-segments.md](06-segments.md), including what LAN membership
grants and why a segment is not the first control to reach for. How to build the
appliances' own network is in [09-iot.md](09-iot.md).

---

## 11. The router itself

§3 keeps the internet from coming in through the router. This keeps the router
from being the way in. It sees every packet between the house and the internet.
It holds the WAN login and the one forward that is this deployment's whole
public surface. And it is administered through a web page, which is where
devices of its class are most often broken into.

Everything on the Pi reaches the LAN as `${PI_LAN_IP}`: the host, and every
container once it is masqueraded. WireGuard peers leave as that address too, for
the internet alone. So the router must refuse it everything it would let an
administrator do. `gateway.nft` already drops the containers' traffic, and the
peers', to `${ROUTER_IP}` on the Pi's side (docs/decisions.md, Containers never
reach the router itself). The router's own settings are the other half, and the
only one that covers the host's processes. `make smoke` probes them from the Pi
every day, and fails on any of these:

- UPnP or NAT-PMP answers
- SNMP answers the community `public`
- SSH or Telnet accepts a connection
- the web UI accepts one, unless `${PI_LAN_IP}` is inside `${ADMIN_SUBNET}`

| What must hold | Why |
|---|---|
| The admin account is not named `admin`. Its password is long, random, kept in a password manager and used nowhere else | the default name is the first guess, and a password shared with Authentik or `.env` turns one leak into two |
| The web UI, and SSH where the firmware offers it, answer `${ADMIN_SUBNET}` alone. Telnet is off | administrators' machines are reserved into that range (§1), so nothing else needs the router's management. A WireGuard peer arrives as `${PI_LAN_IP}` and is refused as well: administer the router from home, from a machine in the range |
| Remote (WAN) management and cloud access to the unit are off | §3. A cloud account is a second way in, secured by someone else |
| The UI is served over HTTPS, with a session timeout of ten minutes or less | otherwise the password crosses the LAN in the clear, and a forgotten tab is a login that needs none |
| SNMP is off | with the default community it reads out the configuration, and nothing here polls it |
| UPnP is off, and NAT-PMP with it | §3 |
| Attack Defense is on, with Block Ping from WAN | §6 has the flood defences. Nothing here needs the WAN address to answer ping, and one that does is a live target in every sweep. Only echo requests are blocked: the ICMP errors that path MTU discovery needs still pass |
| Every ALG that nothing on the LAN uses is off: SIP, H.323, PPTP, IPsec and FTP | an ALG rewrites the traffic it recognises and opens ports on its behalf. NAT Slipstreaming (2020) had a web page open inbound ports to a LAN device through the SIP and H.323 ALGs. WireGuard needs none |
| The firmware is current for the unit's hardware version, V1 or V2 on its label | TP-Link fixes its web interface in firmware, so read its advisories with each update. An update re-pushes settings, so §10's re-checks follow it |

TP-Link's ER7206 guide puts the account and remote management under **System
Tools > Admin Setup**, and the flood and ping settings on its **Attack Defense**
page. The ALGs sit with its NAT settings. Those labels come from the guide's
contents, not from this unit.

How a given firmware limits its own UI to a subnet has not been seen here. Where
it has no such setting, a rule in the router's access control can do the same:
deny TCP 22, 23, 80 and 443 to the router itself from everything but
`${ADMIN_SUBNET}`. That works only if the firmware applies such rules to traffic
for the router itself. One report, for V1 firmware 1.2.3 in standalone mode,
says it does not. A blocked VLAN still reached the login page, and the answer in
TP-Link's community was a controller (09-iot.md §4.1). Key the rule on the
source, not on `${ROUTER_IP}` as the destination. The router also answers on its
WAN address, which a LAN host reaches through it. The Pi's own drops name
`${ROUTER_IP}` and, for a CGNAT WAN, `100.64.0.0/10`, never a public WAN address
(docs/decisions.md, Containers never reach the router itself). Whichever control
is used, `make smoke` shows whether it holds for `${ROUTER_IP}`.

### Its configuration, backed up encrypted

The export carries the admin credentials and the WAN login, so it is never
kept in the clear.

1. After every change, export the configuration from the router's backup
   page, under System Tools, to a machine in `${ADMIN_SUBNET}`.
2. Encrypt it there to the recipient in `BACKUP_AGE_RECIPIENT`, and delete
   the plaintext:

   ```bash
   age -r "<BACKUP_AGE_RECIPIENT>" -o "er7206-$(date +%F).cfg.age" <exported file> && rm <exported file>
   ```

3. Copy the `.age` file to `${BACKUP_DEST}/router/` on the Pi. Each nightly
   backup takes the newest as `router.age` and names it in its `MANIFEST`. So
   the off-box copy carries it, and the drill checks its checksum. A plaintext
   file there is left out every night, with a warning, until it goes.
   `make smoke` fails it too, and notes a directory with no export or a newest
   export more than 90 days old.

To restore it: `age -d -i <private key> router.age > router.cfg`, then load it
on the same backup page. The private key is kept off the Pi, as for `env.age`.
