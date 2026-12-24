# The work network: open changes

Backlogged on 2026-12-17. Only §2.3's second step is built, on 2026-12-21. The
page holds what a review of the work network found, ready for when the network
itself is built
([gateway/docs/10-work-devices.md](../../gateway/docs/10-work-devices.md),
planned). The devices on it run Netskope, a secure web gateway, and Citrix
Secure Access, a VPN, and several may be connected at once.

Both keep working by design. Five changes close the gaps the review found
(§2). A sixth, a resolver of the work network's own, was built and then
withdrawn (§3). §4 records what is already right, and §5 the order of work.

## 1. How each client uses the house

**Citrix Secure Access** resolves its gateway's public name through the house,
then carries the laptop's traffic to the employer over TLS on TCP 443, with
DTLS or EDT on UDP 443 for its data. In a full tunnel, or with its split DNS
on the employer's resolvers, inside names resolve through the tunnel.

**Netskope's client** steers web traffic to a NewEdge data centre over TLS or
DTLS on 443. It chooses the data centre in three steps, and only the last uses
the house's resolver (Netskope, *Netskope Client Network Configuration*):

1. It asks Netskope's API, `gateway.gslb.goskope.com`, over HTTPS for the data
   centres near the laptop's public address. It measures each one's latency
   with ICMP types 8 and 11 and UDP 33434 to 33498, then picks the lowest.
2. If the API is out of reach, it asks `dns.google` over HTTPS, which places
   the laptop by that request's address.
3. If that fails too, it resolves its gateway through the local resolver,
   which Netskope warns "can result in higher latency connectivity".

Netskope names two causes of a distant data centre. One is the API call
leaving through a VPN, which places the laptop at the VPN's exit. The other is
a public address that geolocation databases place wrongly.

## 2. The changes

### 2.1 Keep work devices apart

The router's rules govern what it routes, and two devices on VLAN 40 never
pass through it. The work SSID's isolation (10-work-devices.md §5) covers the
radio alone. A docked laptop still reaches a wireless one, and two docked
laptops reach each other.

1. Turn on Port Isolation in the switch's `Work` port profile
   ([09-iot.md](../../gateway/docs/09-iot.md) §6).
2. Add an `Access point` profile for the EAP723, with Port Isolation on:
   native network `Default` and `Work` tagged, so VLAN 1 untagged with PVID 1
   and VLAN 40 tagged.
3. Put the EAP723 on an isolated switch port, never the router's. On the
   router's own port, the router's switching joins the docks and the radio,
   and none of its rules sees that traffic. This replaces 10-work-devices.md
   §5's choice of either port.
4. Isolate exactly the two docks' ports and the EAP723's, and never the
   uplink. Under the Omada controller, an isolated port reaches every port that
   is not isolated and none that is (TP-Link, Omada document 116685). An
   isolated uplink cuts every work device off the router. An isolated port of
   PC 1's, PC 2's or the gaming switch's cuts its computer off the Quest
   ([11-vr-streaming.md](../../gateway/docs/11-vr-streaming.md) §3).
5. Add tests to 10-work-devices.md §10 with a second device. Docked to docked,
   docked to wireless and wireless to wireless each fail over TCP, while each
   device still reaches the internet and DNS.

### 2.2 Size the router for several tunnels

Each tunnel is UDP from one address, carrying a laptop's whole traffic. Three
laptops in calls while a fourth downloads put more UDP through the router than
anything else in the house.

- **Flood thresholds.** Set Attack Defense's UDP flood thresholds above the
  line's own packet rate. At full-sized packets, that is the line rate in bits
  a second over 12,000, about 8,300 packets a second at 100 Mb/s. A threshold
  below it drops every tunnel's packets at once. Each client then falls back to
  TCP, so the fault shows as a slow tunnel, not a dead one. The same holds for
  Mullvad's WireGuard to the media VM and for wg-easy's peers. Write this into
  [05-router.md](../../gateway/docs/05-router.md) §6, and add it to §10's
  table, to re-check on a change of line rate or a firmware update.
- **Path MTU.** The line is PPPoE at 1492, and each client finds that from the
  ICMP errors the router passes. Block Ping from WAN stops echo requests alone
  (05-router.md §11), so nothing changes. Write down that no rule may drop
  those errors.

### 2.3 Keep the upload clear

A full upload queues every tunnel behind it. That adds more delay than any
choice of data centre. qBittorrent on the media VM seeds nothing, but uploads
while it downloads, since that is how BitTorrent trades pieces. The router's
Bandwidth Control is optional (05-router.md §6).

1. Make Bandwidth Control required once work devices use the network, at 90 to
   95% of the measured line rate. Unlike step 2, it holds the queue for the
   whole house's traffic, Usenet and Soulseek included.
2. Built: qBittorrent keeps to its alternative speed limits on weekdays from
   08:30 to 19:00, by its own scheduler, 250 KiB/s up and 2500 KiB/s down by
   default. `make downloads` holds them, from `working_hours` in the media VM's
   `downloads.yaml` and `QBITTORRENT_WORK_UP_LIMIT` and
   `QBITTORRENT_WORK_DOWN_LIMIT` in its `.env`
   ([media/docs/03-services.md](../../media/docs/03-services.md), working
   hours). Resize both from the line's measured rate.

### 2.4 Fit the employer's VPN to the house

These settings belong to the employer. The house can only ask for them.

- **Routes.** A split tunnel that claims `${WORK_SUBNET}` or `${LAN_SUBNET}`
  can send the laptop's lookups to `${DNS_VIP}`, or the traffic to its own
  gateway, into the tunnel, where nothing answers. If an employer's ranges
  overlap the house's, renumber the work network, which `WORK_SUBNET` in
  `.env` and the router hold.
- **Netskope through Citrix.** A full Citrix tunnel with no exclusions carries
  Netskope's API call, its `dns.google` step and its own tunnel. Netskope then
  picks a data centre near the employer's exit, and nests its tunnel inside
  Citrix's. Netskope's guidance is for the VPN to exclude Netskope's NewEdge
  ranges, `gateway.gslb.goskope.com` and `dns.google`. Its steering should
  also bypass the VPN's own traffic (Netskope, *Bypass Netskope from your
  VPN*).
- **Tenant settings.** Dedicated egress addresses or localisation zones can
  pin traffic to particular data centres, by the employer's choice.

Put these to the employer's IT as questions, with what §2.5 measures. Add each
to 10-work-devices.md §13, and a row for each symptom to
[failure-modes.md](../../gateway/docs/failure-modes.md). The symptoms are a
distant data centre only while Citrix is up, and a laptop that loses DNS only
with its VPN up.

### 2.5 Check Netskope's data centre

1. Keep every path in §1 open to the work network:
   - TCP and UDP 443
   - ICMP types 8 and 11
   - UDP 33434 to 33498
   - `gateway.gslb.goskope.com` and `dns.google` over HTTPS

   Nothing blocks them today (§4). A later rule against DNS over HTTPS for the
   household must exempt the work network.
2. On a work laptop, open notskope.com, or the client's Configuration panel.
   Each names the data centre in use. Expect Sydney, Melbourne or Brisbane,
   the Australian sites on Netskope's 2026 NewEdge map. Perth was announced but
   is not on it.
3. Repeat with Citrix connected and disconnected. A distant data centre only
   while Citrix is connected is §2.4.
4. A distant data centre with Citrix disconnected points at the house's
   public address. Look the address up in two geolocation databases. If
   either places it far away, ask the ISP to correct its registration, or use
   the database's correction form. Check again after a change of ISP or
   address.
5. Add steps 2 to 4 to 10-work-devices.md §10, and record the first run in
   [records.md](../../gateway/docs/records.md).

## 3. Withdrawn: a resolver of the work network's own

PR #108 first carried this in full, as commit `67b8d4e`. The branch was later
reset to `main`, so the commit is reachable only from that pull request's
timeline. Its design:

- A second Unbound, `unbound-work`, at `172.28.1.54` on `gw_dns` and on the
  standby's `sb_dns`, at the household Unbound's pin. Its configuration
  includes the household's `unbound.conf` whole and changes two settings.
  `private-domain: "."` keeps private answers, and `cache-min-ttl: 0` honours
  short TTLs. It runs one thread with small caches.
- AdGuard's *Work network* client forwards to it, and adguardhome-sync carries
  that client to the standby.
- keepalived tracks it as a fourth probe, `unbound_work`, weighing −60 on both
  nodes.
- `make validate`, `make smoke`, `failover-ctl.sh`, the standby's watch and the
  dashboard cover it.
- It rolls out on the standby first, with `make up` and then `make failover`,
  then `make reload` on the Pi. In the other order, the client's new upstream
  reaches a standby without the container.

It was withdrawn for four reasons:

- **Netskope gains nothing.** Its choice of data centre reaches the house's
  resolver only after both earlier steps fail (§1). Its gateway names answer
  with a 300-second TTL, the household Unbound's own floor, checked through
  `dns.google` on 2026-12-16.
- **Citrix gains in two narrow cases.** If the employer balances its gateway
  across data centres with short TTLs, it fails over up to five minutes
  sooner. Names that an employer publishes in public DNS with inside addresses
  keep their answers. Neither case is known to apply.
- **The standby pays for it.** The Pi 4 carries it easily: about 12 MiB at
  start and under 30 MiB with full caches. The Pi Zero 2 W spends up to 25 MiB
  of AdGuard's budget on it. At the low end of that budget, a list rebuild at
  the projected 380,000 rules no longer fits
  ([standby/docs/decisions.md](../../standby/docs/decisions.md)).
- **It couples the household to the work network.** Its probe takes the Pi from
  priority 150 to 90, below the standby's 100. A fault in the work resolver
  alone would move the whole house's DNS to the standby's lean blocklists.

Revisit it on a symptom: an inside name that answers empty only at home, or a
Citrix gateway that takes minutes to fail over. Then try these in order:

1. Lower the household Unbound's `cache-min-ttl` from 300. No reason for it is
   recorded, and `prefetch` and `serve-expired` already keep answers warm.
2. Exempt that one domain with a `private-domain:` line. It must come from
   `.env`, through a render step on both nodes, so the employer's name stays
   out of the repository.
3. The second Unbound, with a probe that does not move the household's DNS.

## 4. Already right in `main`

Checked on 2026-12-16:

- **AdGuard.** It limits each device's rate by its own address and holds no
  TTL floor and no optimistic cache (`gateway/scripts/adguard-setup.sh`).
  Several work devices never share a limit.
- **Blocklists.** The work network is exempt from every household list
  (10-work-devices.md §7), so `dns.google` and Netskope's names resolve for it.
- **Recursion.** Unbound recurses from the house's own IPv4 address, with no
  forwarder and no VPN, so even Netskope's last step places the house
  correctly. IPv6 is off end to end, so no second address is placed elsewhere.
- **Ports.** Every port out is open to the segment. Neither client needs a port
  forward, an ALG or the IPsec passthrough that the router leaves off.

## 5. Order of work

1. **With the network's build:** §2.1, §2.2 and the checks in §2.5, which
   10-work-devices.md §10's proofs need.
2. **Before work devices move:** §2.4's questions to the employer's IT.
3. **Once work devices use the network:** §2.3's first step.
4. **Only on a symptom:** §3.

Each change follows [AGENTS.md](../../AGENTS.md):

- its decision goes in `gateway/docs/decisions.md`
- its evidence goes in `gateway/docs/records.md`
- gap 42 in `gateway/docs/gaps.md` stays current
- `tests/validate.sh`, `tests/shellcheck.sh` and
  `python3 tools/estate.py check` pass

## 6. Sources

- Netskope, [Netskope Client Network Configuration](https://docs.netskope.com/en/netskope-client-network-configuration)
- Netskope, [Locating Your Netskope NewEdge Data Center](https://docs.netskope.com/en/locating-your-netskope-newedge-data-center)
- Netskope, [Validate Traffic Steering](https://docs.netskope.com/en/validate-traffic-steering)
- Netskope, [Bypass Netskope from your VPN](https://docs.netskope.com/en/bypass-netskope-from-your-vpn)
- Netskope, [NewEdge datasheet, 2026](https://www.netskope.com/jp/wp-content/uploads/2026/03/2026-03-NewEdge-DS-333-12.pdf)
- Netskope Community, [Let's Talk Data Plane Selection](https://community.netskope.com/next-gen-swg-2/let-s-talk-data-plane-selection-884)
- TP-Link, Omada document 116685, on port isolation
