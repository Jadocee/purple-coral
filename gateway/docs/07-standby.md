# The standby resolver

A Raspberry Pi Zero 2 W answers the LAN's DNS whenever this Pi cannot. It runs a
directory of its own, [standby/](../../standby). This page is the runbook for
both hosts. It covers the mechanism and who owns which setting, then building
and maintaining the pair, then the drills that prove it. The standby's README
covers its install order and its make targets. Its own docs hold its decisions,
gaps, records and failure modes, but no runbook, so there is no second copy to
drift.

**It is optional.** With `DNS_VIP` and `STANDBY_LAN_IP` both empty in `.env`,
which is how `.env.example` ships, failover is off. The router then advertises
`${PI_LAN_IP}`, and there is no keepalived, no floating address, none of the
Pi's firewall rules for the standby, no sync, no monitor and no parity check:
this Pi needs nothing of `standby/`, and CI runs it without one. §8 turns it
on, and says how to turn it off again.

Everything below was written against the code in both directories. The pair has
not yet run on hardware. Until the drills in §11 pass there, the failover is a
design that validates, not a proven one.

---

## 1. What it is, and what it is not

**It is DNS and ad-blocking, and nothing else.** The router advertises one
resolver, `${DNS_VIP}`. keepalived keeps that address on this Pi while its
AdGuard, its Unbound and its clock pass their probes, and moves it to the
standby, at `${STANDBY_LAN_IP}`, when they do not. The standby runs the same
AdGuard and Unbound at the same pins. It holds the same `*.${DOMAIN}` rewrite
and the Pi's rules, allowlists and clients, which the Pi pushes to it every 15
minutes. Its blocklists are its own lean set, sized for 512 MB.

**It is not a second gateway.** When this Pi is down, these go down with it
and stay down:

- **Traefik**, and so every `https://*.${DOMAIN}` route. Internal names still
  resolve during a takeover, because the standby's rewrite answers
  `${PI_LAN_IP}`, but the services behind those names are on the Pi. That is
  correct rather than a gap: a public answer would lead to the same dead Pi,
  the long way round.
- **The DMZ.** The Pi is its router. DMZ hosts have no route anywhere.
- **WireGuard.** `wg0` ends on the Pi.
- **Authentik**, **Squid** and **CrowdSec**, both the bouncer and the Traefik
  plugin.

The standby serves no DHCP. It never forwards to the Pi's AdGuard, and it
holds none of the Pi's credentials.

**Who fails over.** Any device that takes its resolver from DHCP and honours
it. That is an *advertised* resolver: a device with a hard-coded resolver or
DNS-over-HTTPS was never using AdGuard and gains nothing here
(docs/02-networking.md).

**Who stays on `${PI_LAN_IP}`, by decision.** Some consumers have their
resolver set by hand, and each of them already depends on the Pi itself. The
standby could only cover the narrow case of a Pi that is up with a broken
AdGuard, and that is not worth an exception in their rules:

| Consumer | Resolver | Why it is not moved |
|---|---|---|
| DMZ hosts | `${PI_LAN_IP}`, **enforced** | `gateway.nft` lets the DMZ resolve only at the Pi's AdGuard and drops DMZ→LAN outright (docs/decisions.md, The DMZ may resolve only through AdGuard). The Pi routes the DMZ, so with the Pi down a resolver elsewhere would serve hosts that reach nothing |
| WireGuard peers | `${PI_LAN_IP}`, written into each `.conf` | `wg0` ends on the Pi, and moving the value would mean every existing peer importing its `.conf` again. `make smoke` asserts the value |
| Squid | `dns_nameservers 172.28.0.12`, AdGuard's own address on `gw_edge` | it runs on the Pi, on AdGuard's bridge (docs/decisions.md, Squid resolves at AdGuard's address on `gw_edge`) |
| The Pi's own resolver | `${PI_LAN_IP}`, then `${STANDBY_LAN_IP}` while failover is on, then `1.1.1.1` | two named resolvers, without depending on keepalived (docs/decisions.md, NTP is configured by address) |
| The Pi's containers | `1.1.1.1`, then `9.9.9.9`, from Podman's settings | none needs the rewrite, and inheriting the Pi's own list made every lookup wait on AdGuard and the standby (docs/decisions.md, The containers resolve through `1.1.1.1`, then `9.9.9.9`) |
| The probes | the address under test | `make smoke`, `client-check.sh` and keepalived each ask a specific node on purpose |

Proxmox and the VMs are configured in their guests, outside this repository.
Set `${DNS_VIP}` there if they should follow a takeover.

---

## 2. The mechanism

```mermaid
flowchart TB
  RTR["ER7206 DHCP"]
  CL(["LAN clients that take DHCP"])
  DMZH(["DMZ hosts"])
  STAT(["WireGuard peers, Squid"])

  RTR -.->|"ADVERTISES ${DNS_VIP} as the only resolver.<br/>A client can ignore it, and nothing here stops that"| CL
  CL -->|"53/udp and 53/tcp to ${DNS_VIP}"| VIP{{"${DNS_VIP}, on ${LAN_IF} of<br/>whichever node is MASTER, found by ARP"}}
  VIP -->|"this Pi, while it outbids the standby"| PAG
  VIP -->|"the standby, otherwise"| SAG
  DMZH -->|"ENFORCED by gateway.nft:<br/>the DMZ resolves here or nowhere"| PAG
  STAT -->|"configured: ${PI_LAN_IP}, never moves"| PAG

  subgraph PI["Pi 4: gateway/, ${PI_LAN_IP}"]
    direction TB
    PKA["keepalived, vrrp_instance DNS, VRID 53<br/>priority 150, preempt_delay 30<br/>adguard −120, unbound −60, clock −60, handover −100"]
    PAG["gw-adguardhome<br/>on ${PI_LAN_IP}:53 and ${DNS_VIP}:53"]
    PUB["gw-unbound<br/>172.28.1.53 on gw_dns"]
    PSY["gateway-standby-sync.timer, at :07/15<br/>standby-sync.sh runs gw-adguardhome-sync"]
    PAG -->|"upstream 172.28.1.53:53"| PUB
  end

  subgraph SB["Pi Zero 2 W: standby/, ${STANDBY_LAN_IP}"]
    direction TB
    SKA["keepalived, vrrp_instance DNS, VRID 53<br/>priority 100, no preempt_delay<br/>adguard −90, unbound −60, clock −60"]
    SAG["sb-adguardhome<br/>on ${STANDBY_LAN_IP}:53, ${DNS_VIP}:53<br/>and HTTPS on ${STANDBY_LAN_IP}:3443"]
    SUB["sb-unbound<br/>172.28.1.53 on sb_dns"]
    SWT["standby-watch.timer, every 5 minutes:<br/>fails while this node holds ${DNS_VIP}"]
    SAG -->|"upstream 172.28.1.53:53"| SUB
  end

  PKA <-->|"ENFORCED: VRRP v2, unicast, protocol 112, TTL 255,<br/>admitted from the peer's own address only, ahead of conntrack,<br/>in table inet gateway and table inet standby"| SKA
  PKA -.->|"adds or removes"| VIP
  SKA -.->|"adds or removes"| VIP
  PSY ==>|"ENFORCED: HTTPS to :3443, pinning ${STANDBY_ADGUARD_CERT}.<br/>This Pi forwards the sync alone there, nothing to :3000"| SAG
  SWT -.->|"OnFailure, through standby-alert@.service,<br/>to the standby's own ntfy topic"| OPS(["the operator"])
```

Three edges carry the design. The router's edge is *advertised*: it is the
reason the whole failover exists, and it is also the reason no rule here can
make a LAN device use it. The VRRP edge is *enforced* at both ends, and it is
the only thing that decides where `${DNS_VIP}` sits. The sync edge is
*enforced* too, by rules at both ends. The port it reaches is an
administrative API, spoken over HTTPS with the standby's own certificate
pinned here, and those rules keep everything off it but the Pi and the sync
(§7).

The two AdGuards never talk to each other at query time. Each serves from its
own Unbound, at the same address on its own host, and neither forwards to the
other.

---

## 3. Priorities, and the order they produce

keepalived runs three probes on each node, all from
`config/static/keepalived/dns-health.sh`. The file is byte-identical in both
directories. It is installed root-owned as `/etc/keepalived/dns-health.sh` and
runs as the `keepalived_script` user. A failing probe **subtracts its weight**
from the node's priority. Nothing here ever puts an instance into FAULT: only a
link going down does. A lone node therefore always holds `${DNS_VIP}`, whatever
its priority, so a misfiring probe cannot take the LAN's DNS away when there is
nowhere to move it.

| Script | What it asks | Every, timeout / fall, rise | Pi | Standby |
|---|---|---|---|---|
| `adguard` | the node's own AdGuard, over TCP: `vrrp-probe.${DOMAIN}` must answer `${PI_LAN_IP}`. That is the rewrite, AdGuard's own answer | 2 s on the Pi and 5 s on the standby, 3 s / 3, 5 | −120 | −90 |
| `unbound` | Unbound directly at `172.28.1.53`: `alive.gw-health` must answer `127.0.0.53`. That is a TTL-0 `local-data` record, never cached and independent of the WAN | 5 s, 3 s / 3, 3 | −60 | −60 |
| `clock` | NTP has set the clock since the boot: timesyncd's `/run/systemd/timesync/synchronized`, or `NTPSynchronized` where a restart of timesyncd has taken that file. It stands in for DNSSEC, which fails against a stale clock | 10 s, 3 s / 3, 3 | −60 | −60 |
| `handover` | `track_file /etc/keepalived/handover`: 1 means handed over | read when it changes | −100 | none |

Every script is `init_fail`. At start each probe counts as failed until it has
risen, so a booting node begins at keepalived's floor and climbs. keepalived
clamps the effective priority to the range 1 to 254.

| State | Pi (base 150) | Standby (base 100) |
|---|---|---|
| healthy | **150** | **100** |
| Unbound or the clock failing | 90 | 40 |
| handed over (`make handover`) | 50 | unchanged |
| AdGuard failing | 30 | 10 |
| Unbound and the clock both failing | 30 | 1 |
| anything worse | 1 | 1 |

The order that follows:

- **A healthy Pi beats any standby**, 150 against at most 100.
- **A Pi whose Unbound or clock fails (90) yields to a healthy standby
  (100).**
- **A handed-over Pi (50) yields only to a healthy standby.** A standby with
  any fault is at 40 or less, so the Pi keeps the address rather than handing
  it to a resolver that cannot serve.
- **A Pi whose AdGuard fails (30) yields to a standby with a failing Unbound or
  clock (40)**, because a resolver that still answers local names and cached
  ones beats one that answers nothing. It does not yield to a standby whose own
  AdGuard fails (10).
- **A fault both nodes share leaves the Pi ahead.** A clock that is stale after
  a power cut, or an Unbound that cannot resolve for any reason, gives 90
  against 40.
- **The WAN is never probed.** An outage fails both nodes alike, and a probe
  of a public name would pass or fail on each node's cache at a different
  moment, moving the VIP to the lean-list standby and back for nothing. The
  clock probe asks whether NTP has set the clock, not whether it still answers,
  as `NTPSynchronized` lapses 32,000 s after each node's own last poll and a day
  without the internet would move the VIP too. `make smoke` reports the WAN, and
  a clock that NTP no longer keeps, instead.

The standby's AdGuard weight is −90 rather than the Pi's −120 for arithmetic,
not policy: 100 − 120 is below the floor and would only be clamped there. At
10, a standby with a failing AdGuard still sits below a Pi with any single
fault, and the table says so without relying on the clamp. The probe runs every
2 s on the Pi, as that is how soon it yields. The standby asks every 5 s, since
it waits for months and the answer only sets what it would bid.

---

## 4. Timings

`advert_int` is 1 s. A BACKUP node takes over when it has heard no acceptable
advert for 3 × `advert_int` plus a skew of (256 − priority)/256 s: about 3.6 s
for the standby at 100, and about 3.4 s for the Pi at 150. A BACKUP that hears
only *lower-priority* adverts discards them once any `preempt_delay` has run
out, and takes over on the same timer.

| Event | Takeover | What clients see |
|---|---|---|
| The Pi loses power, panics or loses its link | about 3.6 s after its last advert | about 4 s of unanswered queries |
| keepalived stops cleanly on the Pi | at once: it sends a priority-0 advert, and the standby takes over after its skew, about 0.6 s | well under a second |
| The Pi's AdGuard dies | 3 failed probes 2 s apart take the Pi to 30, then about 3.6 s | about 10 s of unanswered queries on `${DNS_VIP}` |
| The Pi's Unbound dies | 3 failed probes 5 s apart, then about 3.6 s | up to about 20 s of SERVFAIL for names AdGuard has not cached |
| The Pi's timesyncd dies | 32,000 s after its last poll, 3 failed probes 10 s apart, then about 3.6 s | nothing: the clock has drifted by a few seconds |
| `make handover` | keepalived reads the flag at once, and the standby takes over about 3.6 s later | nothing: both nodes answer throughout |
| The Pi recovers, or `make reclaim` | the probes rise first (AdGuard 10 s, Unbound 15 s, clock 30 s), then `preempt_delay` 30 s, then about 3.4 s | nothing: both answer throughout |
| A booting Pi, with the standby serving | it starts at the floor, hears the standby at 100 and stays BACKUP, then reclaims as for recovery | nothing |
| A booting Pi, with no standby | about 4 s, at whatever priority it has reached | whatever the Pi's AdGuard can answer |
| The standby's takeover alert | the second failed `standby-watch` run, 5 to 10 minutes in, then hourly | nothing |
| Either host's heartbeat, with `HEARTBEAT_URL` set | silence pages 15 minutes after the last ping, at a 5-minute period and a 10-minute grace. A failed probe pages at the second failed run in a row, 5 to 10 minutes in | nothing |

`preempt_delay` is hysteresis, not a readiness wait. AdGuard answers no query
until its filters have loaded, so a passing probe already means a complete
resolver. The delay starts only when the Pi hears a lower-priority advert, so it
never delays a Pi that is alone.

Two MASTERs repair themselves, for example after a cable fault between them
heals. `higher_prio_send_advert` makes the losing node send one more advert,
which prompts the winner to re-announce itself. `garp_master_refresh 60`
re-announces the MASTER every minute regardless, so every client's ARP cache
converges within a minute of adverts flowing again.

The sync runs at :07, :22, :37 and :52, clear of the Pi's 07:30 smoke run.

---

## 5. Who owns which AdGuard setting

One AdGuard is not configured in two places. Every setting has a single owner,
and adguardhome-sync's feature switches in `stacks/dns.yaml` draw the line.

| Setting | Owner | How it gets there |
|---|---|---|
| DNS rewrites, and the rewrite switch | **Pi** | mirrored, and the standby's copies are replaced. A rewrite present only on the standby is deleted |
| Custom filtering rules | **Pi** | mirrored whole |
| Allowlists | **Pi** | mirrored. An allowlist present only on the standby is deleted |
| Persistent clients, blocked services, access lists | **Pi** | mirrored. The blocked services are what the Pi's `ADGUARD_BLOCK` gives, and its topics' lists are not mirrored, so the standby blocks a topic of a list by its services alone. A topic of names is Custom filtering rules, mirrored with the rest |
| DNS server settings: upstream `172.28.1.53:53`, bootstrap, `ratelimit` 1000 and `ratelimit_subnet_len_ipv4` 32, cache size, `cache_ttl_min` 0, `cache_optimistic` and `use_private_ptr_resolvers` off, blocking mode, DNSSEC, protection | **Pi** | mirrored as one object whenever anything in it differs |
| The global filtering switch and the list-update interval | **Pi** | mirrored with the rules. The standby's lean lists refresh at the Pi's interval |
| Parental control, safe browsing, safe search | **Pi** | mirrored, but **not compared** by `standby-sync.sh`, so neither its guard nor its check after a push names a difference |
| Blocklists | **standby** | its own `config/static/adguard/filters.tsv`, through its `adguard-setup.sh`. AdGuard's default filter is switched off there. Never pushed, but the sync records them and refuses while they differ from that record (§6) |
| Query log (6 h) and statistics (24 h), and their ignore lists | **standby** | its `adguard-setup.sh`. The Pi's query log and statistics are the Pi's |
| DHCP | nobody | off on both. Never mirrored |
| TLS | each node | off in the Pi's AdGuard, which Traefik fronts. On the standby, HTTPS on 3443 for the sync, with a certificate its `adguard-setup.sh` makes (§7). Never mirrored: `FEATURES_TLS_CONFIG` is `"false"` |
| Each node's admin account | each node | the Pi's is `ADGUARD_*` in this `.env`. The standby's is `ADGUARD_*` in its own `.env` and `STANDBY_ADGUARD_*` in this one |

For every mirrored row, **the standby is a read-only replica**. The next push
replaces a change made there, and the divergence guard (§6) decides whether
anyone hears of it:

- **Refused, with an alert:** rewrites, the rewrite switch, custom rules,
  allowlists, the filtering switch and interval, client names and IDs,
  blocked-service IDs, access lists and the thirteen DNS settings. The standby's
  own blocklists count too: a list added, removed, enabled or disabled there
  since the last push refuses the next one.
- **Overwritten without warning:** every other mirrored setting. That is a
  client's other settings, the blocked-services schedule, parental control, safe
  browsing, safe search and the remaining DNS settings: fallback DNS, custom
  blocking addresses, the upstream timeout and private PTR upstreams.
- **Compared with nothing:** the standby's query-log and statistics settings.

Edit AdGuard on the Pi, always.

Until the first push, the standby's `adguard-setup.sh` seeds the rewrite and
the mirrored DNS values with the Pi's own. So a new standby answers correctly
before the sync has ever run. It writes them only in the run that completes
AdGuard's setup wizard, or while no `*.${DOMAIN}` rewrite exists. A later run
therefore never undoes a push.

---

## 6. The sync, and why it has its own verification

`gateway-standby-sync.timer` runs `gateway-standby-sync.service` every 15
minutes, and the service runs `scripts/standby-sync.sh`. `schedule.sh` installs
both only when `.env` holds all four credentials: `ADGUARD_USER`,
`ADGUARD_PASSWORD`, `STANDBY_ADGUARD_USER` and `STANDBY_ADGUARD_PASSWORD`. It
removes both when any of them is cleared. `standby-sync.sh` refuses, before it
touches the network, when `STANDBY_ADGUARD_PASSWORD` equals `ADGUARD_PASSWORD`.
`make validate` refuses that too, but the timer never runs it.

**The push comes from the Pi** because of where the credentials live
(docs/decisions.md, The standby's AdGuard is pushed from the Pi). A push needs
the standby's account on the Pi. A pull would need the Pi's admin account on the
Zero, a lesser box that runs the same internet-facing parsers. The Pi's AdGuard
password never leaves the Pi. `standby-sync.sh` writes both passwords from
`.env` to files the sync's container alone reads, never into its environment,
which container inspect would show Dozzle and Vector (docs/decisions.md, Secrets
reach their containers as files).

**The tool cannot report its own failure.** adguardhome-sync exits 0 when it
could not log in to the origin, when the standby was off and when it abandoned
an action half way. At its default API port it never exits at all. So
`stacks/dns.yaml` runs it as a profiled service, `standby-sync`, that `make up`
never starts, with these settings:

- `API_PORT "0"`, `RUN_ON_START "true"` and no `CRON`, so it makes one pass and
  exits.
- `LOG_FORMAT json`, so the wrapper can read its log.
- `REPLICA1_URL` `https://${STANDBY_LAN_IP}:3443`, with `SSL_CERT_FILE` and
  `SSL_CERT_DIR` both on `/etc/standby-adguard`. The file `STANDBY_ADGUARD_CERT`
  names is mounted there read-only, so the tool trusts the standby's own
  certificate and nothing else (§7).
- no other mount but the passwords' directory, and the image's own command. A
  file at `/config/adguardhome-sync.yaml` or a `--replica-insecure-skip-verify`
  flag would switch verification off, so `make validate` fails a `command`, an
  `entrypoint` and any other volume, config or secret.
- no `*_FILE` variable but `SSL_CERT_FILE`, which is Go's, and the two
  passwords'. The tool reads `NAME_FILE`, the content of the file it names, as
  any setting `NAME` it knows. A file holding `1` in `/proc` turned verification
  off that way, so `make validate` fails every other `*_FILE` variable
  (docs/decisions.md, The standby's AdGuard is pushed from the Pi).
- every feature switch set globally, as a literal `"false"`. Any
  `REPLICA1_FEATURES_*` variable, even an empty one, turns every feature back on
  for that replica, the Pi's full blocklists included. The doubled names in the
  tool's README are never read at all.
- a read-only root and no capability. The image holds the binary, its CA bundle
  and zoneinfo alone. The tool writes nothing and needs no capability, and
  `make validate` fails the service if either is missing.

`standby-sync.sh` is what decides whether a run worked. It refuses to start
without a readable `STANDBY_ADGUARD_CERT`, and its own reads of the standby
trust that file alone. Each step can fail the unit:

1. **Preflight.** The push is held if this Pi's AdGuard does not answer
   `vrrp-probe.${DOMAIN}` with `${PI_LAN_IP}`, or if the Pi has no enabled
   `*.${DOMAIN}` → `${PI_LAN_IP}` rewrite. The tool deletes every rewrite the
   standby holds and the Pi lacks, so pushing without it would take the
   standby's split horizon away with the Pi's.
2. **Divergence guard.** The standby's compared sections (§5) are checked
   against `/var/lib/gateway-standby-sync/last.json`, a record of what the last
   push left there. A section that differs from that record **and** from what
   the Pi is about to send was changed on the standby, and the push would erase
   it. The script prints the difference and refuses. A section that differs from
   the record but already matches the Pi costs nothing and passes. The first run
   has no record, and says it has nothing to protect.
   - **A freshly built standby passes.** A rebuilt standby, or one whose AdGuard
     volume was reset, may hold exactly what its `adguard-setup.sh` leaves: the
     `*.${DOMAIN}` → `${PI_LAN_IP}` rewrite, AdGuard's default access lists
     (only `version.bind`, `id.server` and `hostname.bind` refused) and no
     custom rules, allowlists, clients or blocked services. While the record
     held more, the script notes that it looks freshly built and pushes. A
     standby that lost only part of its settings is still refused.
   - **The blocklists are held to the record alone.** Their URLs and enabled
     flags must match it, and any difference refuses. They are never weighed
     against the Pi's, and the freshly built exception does not cover them.
   - **`make standby-sync FORCE=1`** overrides this step alone, and records the
     blocklists as they are.
3. **Whether to push.** Both sides have been read whole by now: every setting
   the tool would read, over one session each. While both are as the last push
   that passed left them, there is nothing for the tool to write, so the script
   says when that push was and goes on to step 6. It pushes all the same once a
   day, with `FORCE=1`, and after a change to `.env`, `stacks/dns.yaml` or the
   script itself. `/var/lib/gateway-standby-sync/pushed` holds a digest of each
   side, and its time is the push's.
4. **The run.** `../tools/stack.sh . run adguardhome-sync`, named
   `gw-adguardhome-sync`, runs under `env -i`, so the credentials reach the
   container through the stacks' own interpolation of `.env`
   (`tools/quadlet.py`). The log fails the run on any line at `ERROR`, `DPANIC`,
   `PANIC` or `FATAL` and on any `Versions do not match`. It also fails when no
   `Sync done` appears at `INFO`.
5. **Record.** The standby is read back straight after the run, before anything
   is judged. Its state, blocklists included, goes to `last.json` at mode 0600,
   written atomically. A push that wrote and then failed a later check is
   recorded as well. Otherwise the record would still describe the push before
   it, and the Pi's next change would read as an edit on the standby, refused
   until `FORCE=1`. Before the run the guard accepted everything the standby
   held, or `FORCE=1` overrode it, so what it holds now is this push's doing. An
   edit made on the standby during those seconds is the exception, and the next
   push overwrites it, a day later at most. When the read-back itself fails, the
   script says so, and the record still describes the push before.
6. **Verify.** Both AdGuards, read back after a push, are compared, whatever the
   tool said: the AdGuard version, and every section the guard compares (§5) but
   the blocklists, which each side owns. Then the standby must answer
   `vrrp-probe.${DOMAIN}` and `alive.gw-health` through its own AdGuard.

The unit sets `TimeoutStartSec=5min`, and `ExecStopPost` removes a run container
that a timeout left behind. It takes the script's own lock first, so it never
removes the container of a `make standby-sync FORCE=1` that is still pushing.
The script itself removes a leftover container as soon as it holds that lock.

With `ALERT_URL` set, `OnFailure=` reports through `gateway-alert@.service` on
the **second** consecutive failure, then at most hourly while the failures last.
One miss is the standby rebooting or a `make restart` here. Two is a mirror that
has stopped. A standby that is off therefore pages about 30 minutes in ("cannot
read the standby's AdGuard"), and hourly after that. A failed delivery is
retried at the next failing run. The first success starts the count again, so
the next outage alerts from its start.

`make validate` feeds `--check-log` canned logs, one clean and three each with a
single defect, and fails unless each defect is caught. That is the check that
proves this verdict can fail. `make smoke` fails if the last run was not a
success or is more than an hour old.

Two costs are worth knowing. AdGuard rebuilds its whole filter engine on every
filtering write. So a push that changes the custom rules, the filtering switch
or the interval makes the standby rebuild within 15 minutes, and its memory
limit is sized for that. A changed DNS-settings object also restarts the
standby's DNS server briefly.

---

## 7. Security decisions

**VRRP is unicast, and checked on TTL and source.** keepalived checks neither on
a unicast advert by default. `unicast_peer { … min_ttl 255 max_ttl 255 }` turns
both checks on. Adverts leave with TTL 255, so anything routed to a node arrives
with 254 or less and fails: VPN peers, containers and DMZ hosts alike. Each
firewall accepts protocol 112 only from the peer's own address on `${LAN_IF}`
and only at TTL 255. That accept sits **above** `ct state established`: below
that line, conntrack would pair the peer's adverts with this node's own and
accept them as replies without either test. Every other VRRP packet is dropped,
and the Pi's `forward` chain drops any it would route (docs/decisions.md, VRRP
is unicast, judged per packet, with no authentication).

On the Pi, the rules for the standby live in `standby.nft`, which renders only
while failover is on. They fill three chains that `gateway.nft` declares empty
and jumps to: `standby_vrrp`, `standby_input` and `standby_forward`. Each holds
only drops and the one accept, so a jump reads exactly as its rules in place.
`make validate` reads it that way. It fails a VRRP drop placed above that
accept, a missing catch-all drop, a catch-all placed below the first other
accept and a jump that is missing or below the rules it must precede. That last
check runs with failover off too, so turning failover on cannot load the
standby's rules somewhere they decide nothing. `failover-setup.sh` refuses to
install unless the first VRRP rule in the loaded `input` chain, jump included,
is that accept.

There is **no VRRP authentication.** v2's `PASS` is eight cleartext bytes, and
it could not stop the attack that matters. Any LAN host can already claim
`${DNS_VIP}` with one gratuitous ARP, without speaking VRRP at all. The residual
risk is a LAN host that forges TTL-255 adverts from a spoofed source, which sits
at exactly the trust level every LAN host already has.

**`${PI_LAN_IP}` as a source is more than the Pi.** The firewall masquerades
every VPN peer to it, and netavark masquerades every container on a non-internal
bridge to it. The standby accepts SSH from `${PI_LAN_IP}` addressed to
`${STANDBY_LAN_IP}` only, and AdGuard's HTTPS on :3443 from `${PI_LAN_IP}`
alone. It admits AdGuard's plain HTTP on :3000 from nothing on the LAN. So the
Pi's `forward` chain drops:

- anything it would route to port 22 at `${STANDBY_LAN_IP}`, or at `${DNS_VIP}`,
  which is the standby's address too while it holds it
- port 3443 at `${STANDBY_LAN_IP}`, from all but the sync
- port 3000 there, from everything

All four drops sit above the `wg0` rules and the bridge accepts, and
`make validate` asserts each of them and its order. Without them, a container
masqueraded to the Pi could reach the standby's shell or its admin API. It could
also lock the sync out indefinitely, since AdGuard blocks an address for 15
minutes after five failed logins. A WireGuard peer is refused the standby either
way (docs/decisions.md, A WireGuard peer reaches AdGuard, Traefik and the
internet alone).

At the standby, `${PI_LAN_IP}` on port 22 therefore means the Pi host itself: an
`ssh -J` hop, or any host-network process on the Pi, wg-easy among them. On port
3443 it means the Pi host or the sync. The rule knows the sync by its address:
of `gw_dns`, it alone takes one from the range Podman gives them out of
(`172.28.1.128/25`, `scripts/host-prep.sh`), and AdGuard's and Unbound's are
fixed below it. So an Unbound taken over, which parses answers from arbitrary
servers on the internet, or an AdGuard, cannot lock the sync out with bad
logins, nor reach the setup wizard during a standby rebuild before
`adguard-setup.sh` does.

**The standby is not an administrator here.** Its address is inside `lan-only`,
and inside `trusted_admin` unless `TRUSTED_ADMIN_NARROW=1`. The Pi's `input`
chain drops it to 22 and 51821 above the `trusted_admin` accepts, and
`make validate` holds that drop there with the switch on as well, judging it as
the switch cleared would load it. The `forward` chain drops it to everything
Traefik publishes, TCP 80 and 443 and UDP 443. Without the second, it would
reach wg-easy's login through `https://vpn.${DOMAIN}`, which `chain-recovery`
admits from the LAN, and that login is root on the Pi's host network namespace
(docs/decisions.md, wg-easy's admin account has its TOTP on). So no `${DOMAIN}`
route answers the standby: `dns.`, `auth.` and `vpn.` alike. The same chain
drops it to every DMZ host, which `lan_nets` would admit it to. Its DNS at
`${PI_LAN_IP}:53` and Squid on :3128 are unaffected. One consequence: the
standby's `ALERT_URL` must not be a service published through this Pi's Traefik.
Use ntfy.sh or another outside service. Its containers' egress is internet-only,
plus the router's :53, so a compromised AdGuard or Unbound on the Zero cannot
reach the Pi or any LAN host from an address the Pi trusts.

**The admin API is HTTPS, and the sync trusts the standby's own certificate
alone.** The sync authenticates with HTTP Basic on every request, so the
channel is all that protects `STANDBY_ADGUARD_PASSWORD` and the push itself:

- **The certificate is made on the Zero.** The standby's `adguard-setup.sh`
  makes an ECDSA key and a self-signed certificate valid for two years, whose
  only name is `IP:${STANDBY_LAN_IP}`. It gives both to AdGuard through
  `/control/tls/configure`, with DNS-over-TLS, DNS-over-QUIC and DNSCrypt at 0,
  no `server_name` and no forced redirect. HTTPS listens on 3443, because
  AdGuard refuses it on its web port. The key stays inside the standby's
  AdGuard. Only the certificate, the standby's `tls/adguard.crt`, comes to this
  Pi, by hand (§8), and this Pi's wildcard key never goes to the Zero.
- **It is pinned here twice.** In `gw-adguardhome-sync`, `SSL_CERT_FILE` and
  `SSL_CERT_DIR` both point at the one mounted file, because with
  `SSL_CERT_FILE` alone Go still trusts every public root in the image's
  `/etc/ssl/certs`. `standby-sync.sh`'s own reads trust the same file and
  nothing else. A certificate that does not verify fails the run.
- **Plain HTTP never carries it.** `make validate` fails a sync URL that is not
  `https://${STANDBY_LAN_IP}:3443`, a missing `SSL_CERT_DIR` and anything that
  skips verification or follows redirects. This Pi's `standby_forward` drops
  whatever it would forward to the standby's :3000, and the standby's firewall
  admits :3000 from nothing on the LAN. A forced redirect would not help:
  AdGuard checks the credentials, and counts a failed login, before it
  redirects, so the password would already have crossed.
- **It is a dedicated password** that opens only the standby's AdGuard, and the
  standby holds it. `make validate` fails if it equals `ADGUARD_PASSWORD`, and
  so does every sync (§6). `make validate` also refuses a `$` in any AdGuard
  credential, because the stacks would interpolate it and the scripts would not.
- Its blast radius is the resolver the LAN uses during a takeover. What becomes
  of a change made with it is in §5, setting by setting.

What it costs is a certificate's lifecycle (§9.6). It also changes one thing a
client can see: with HTTPS on, the standby's AdGuard answers a DDR query,
`_dns.resolver.arpa`, with DNS-over-HTTPS on 3443, where the Pi's answers
nothing. A client that tries it during a takeover meets the standby's
firewall, and the certificate names `${STANDBY_LAN_IP}`, never `${DNS_VIP}`,
so it cannot verify it either. How each client then falls back to port 53 has
not been observed.

**People never use that port.** The standby's AdGuard UI is not offered to
the LAN. Reach it through SSH (§9.5).

**The standby's setup wizard is never exposed.** AdGuard's first-run wizard
hands the resolver to whoever completes it, and it needs no login. The standby's
`setup.sh` therefore loads the firewall before it starts the stack, the reverse
of the Pi's order. Its `adguard-setup.sh` then completes the wizard from the
host itself. Its `make up`, `make restart`, `make update` and `setup.sh`'s stack
step refuse unless `table inet standby` is loaded, so a stack started by hand
cannot open the window either. Run as a user, the make targets check through
`sudo -n`, so run `sudo -v` first. `FORCE=1` overrides them. If
`adguard-setup.sh` finds the wizard already claimed, it says how to recover:
take the stack down, recreate both `sb_adguard_*` volumes, load the firewall
with `make firewall` and resume with `./scripts/setup.sh --from stack`.

---

## 8. Building the standby

The order lives in the standby's own `scripts/setup.sh`
(`./scripts/setup.sh --list`), and its [README](../../standby#readme) walks
through it. What surrounds it:

1. **This Pi first.** `make setup` has run with failover off, and the router
   advertises `${PI_LAN_IP}`. Choose the two addresses: both on `${LAN_SUBNET}`,
   outside `${ADMIN_SUBNET}` and outside the router's DHCP pool. Set `DNS_VIP`
   and `STANDBY_LAN_IP` in this `.env`, then run, in this order:

   ```bash
   make validate                  # both addresses, or neither
   make up                        # AdGuard publishes DNS_VIP beside PI_LAN_IP
   make dmz                       # loads the standby's rules, standby.nft, then type keep
   make failover                  # keepalived, and this Pi takes DNS_VIP
   ```

   `make reload` runs the same four in the same order, with the install's other
   steps. Among them is the resolver list `host-prep.sh` writes, which names the
   standby once failover is on. `make failover` needs the VRRP accept that
   `make dmz` loads. The router still advertises `${PI_LAN_IP}`, so nothing on
   the LAN changes yet. Until a standby answers, this Pi holds `${DNS_VIP}`
   alone and `make smoke` says "no standby". Built the other way round, the
   standby would take `${DNS_VIP}` at its own install and page until this Pi
   joined.
2. **The router.** Reserve `${STANDBY_LAN_IP}` to the MAC of the Zero's USB
   Ethernet adapter, which the router's client list shows once the Zero has
   booted. Reboot the Zero afterwards, so it takes the reserved address before
   its firewall step makes that address static. The router's ports are full, so
   the Zero takes a port on the Omada switch: untagged VLAN 1 and a member of
   nothing else. The switch's uplink is not a member of VLAN 20 either
   (docs/05-router.md §1 and §4).
3. **The Zero.** Install 64-bit Raspberry Pi OS Lite, then follow the standby's
   [README](../../standby#readme). Its `setup.sh` installs the packages and
   stops once it has created `.env`. In that `.env`:
   - `DOMAIN`, `LAN_SUBNET`, `ROUTER_IP`, `PI_LAN_IP`, `STANDBY_LAN_IP`,
     `DNS_VIP`, `ADMIN_SUBNET`, `IOT_SUBNET` and `WORK_SUBNET` match this Pi's
     exactly. `IOT_SUBNET` stays empty while this Pi has no IoT network, and
     `WORK_SUBNET` while it has no work network. Copy `TZ` too.
   - `LAN_IF` is the Zero's USB adapter (`ip -br link`). `ADGUARD_USER` and
     `ADGUARD_PASSWORD` are the account `setup.sh` generated, never this Pi's.
   - `ALERT_URL` is the standby's own ntfy topic, never a service published
     through this Pi's Traefik, which drops the standby's traffic (§7), so
     never this Pi's own ntfy either. The standby's `make validate` fails a
     URL under `DOMAIN` or on `LAN_SUBNET`.
   - `HEARTBEAT_URL` is optional: a healthchecks check of the Zero's own, never
     this Pi's, since a check pinged by both stays up while either lives. A
     read-write key of the project in `HEALTHCHECKS_API_KEY` has the Zero's
     heartbeat step make the check `standby heartbeat` and store its URL, as
     the Pi's does
     ([01-install.md](01-install.md#being-told-when-the-pi-goes-quiet)). Made
     by hand, it takes a 5-minute period and a 10-minute grace. The Zero pings
     it at a minute past every fifth minute while its AdGuard answers the
     rewrite on `${STANDBY_LAN_IP}`, its Unbound answers behind it, NTP has set
     its clock and keepalived is active. Holding `${DNS_VIP}` is not a failure
     there: the watch reports that. Its `make validate` refuses a URL under
     `DOMAIN` or on `LAN_SUBNET`. The standby has no `make reload`, so either
     one set later takes a step on the Zero:
     `./scripts/setup.sh --from heartbeat` for the key, which makes the check,
     installs the timer and runs the smoke test, or `make schedule` for a URL,
     which installs `standby-heartbeat.timer`.

   The firewall step asks for `keep` within 120 s. Over SSH to any address but
   `${STANDBY_LAN_IP}`, run setup inside tmux, or the step refuses, since the
   switch cuts that login off. `host-prep.sh` stops the run once for a reboot,
   because the memory controller that enforces AdGuard's limit and the radios
   switched off both take effect only at boot. Resume with
   `./scripts/setup.sh --from firewall`.
4. **Back on this Pi.** Copy the standby's `ADGUARD_USER` and
   `ADGUARD_PASSWORD` into this `.env` as `STANDBY_ADGUARD_USER` and
   `STANDBY_ADGUARD_PASSWORD`. Copy its certificate, never a key, over SSH,
   which checks both hosts' keys, from a machine that reaches both:

   ```bash
   ssh <standby> cat /opt/selfhost/standby/tls/adguard.crt |
     ssh <pi> 'cat > /opt/selfhost/gateway/standby-adguard.crt && chmod 644 /opt/selfhost/gateway/standby-adguard.crt'
   ```

   Set `STANDBY_ADGUARD_CERT=/opt/selfhost/gateway/standby-adguard.crt`. The
   file is public and must stay readable by all: the sync's container reads it
   as uid 1001. `make validate` prints its SHA-256 fingerprint, which must match
   the one the standby's `adguard-setup.sh` printed. Nothing else tells a
   certificate the standby has since replaced from the one it serves. Then run:

   ```bash
   sudo ./scripts/schedule.sh     # installs gateway-standby-sync.timer
   make standby-sync              # the first push, verified
   make failover-status           # this Pi holds DNS_VIP, and the standby passes both probes
   make smoke
   ```

5. **Parity.** Run `make validate` in a full clone, where `standby/` sits beside
   this directory: the Pi's (`/opt/selfhost`) or a workstation's. `validate.sh`
   looks for it at `../standby`, and `STANDBY_REPO` overrides the path. It
   compares:
   - the AdGuard and Unbound pins
   - `config/static/unbound/unbound.conf` here with `gateway.conf` there
   - `dns-health.sh`, `lib.sh` and `render.sh`
   - keepalived's shared parameters (`vrrp_version`, VRID, `advert_int`, VIP and
     scripts) and the priority order §3 sets out
   - the port the sync pushes to, which the standby must publish, admit from
     `${PI_LAN_IP}` and serve HTTPS on

   A keepalived parameter that differs raises no error at run time. It makes two
   MASTERs. Without the sibling directory, as in a sparse clone, `make validate`
   reports "standby parity NOT checked", not a pass. With failover off it
   compares nothing and says the comparison is not needed, which is why step 1's
   `make validate` comes after both addresses are set.

   It reads the standby's checkout, never its `.env`. Of the values the two
   share, only `IOT_SUBNET` and `WORK_SUBNET` break nothing when they differ
   until a takeover leaves that network with no DNS. The standby's `make smoke`
   fails once the sync has brought it a rule for an address it does not answer:
   the work network's, the vacuum's or the television's.
6. **Switch the LAN over.** Lower the DHCP lease time at least one lease
   period ahead, then advertise `${DNS_VIP}` alone (docs/05-router.md §2).
   Run `client-check.sh` from a wired and a wireless client.
7. **Run the drills in §11.**

Power the Zero from a different circuit from the Pi's, or a UPS, if you can. A
power cut that takes both is the one outage this pair cannot cover, and neither
can report it. Only the heartbeat checks, outside the house, page for it, on
each host whose `HEARTBEAT_URL` is set (docs/decisions.md, An off-box heartbeat
on healthchecks.io). Step 3 sets the Zero's, and
[01-install.md](01-install.md#being-told-when-the-pi-goes-quiet) the Pi's.

**Turning it off again** runs the same steps backwards, and the router goes
first: clients keep asking `${DNS_VIP}` until their leases renew, and once the
Pi stops answering there they have no DNS at all.

1. Advertise `${PI_LAN_IP}` alone, and wait out at least one lease period.
2. Shut the standby down. Once this Pi stops advertising, the standby takes
   `${DNS_VIP}` and pages for as long as it holds it.
3. Empty `DNS_VIP` and `STANDBY_LAN_IP` in this `.env`, and
   `STANDBY_ADGUARD_USER` and `STANDBY_ADGUARD_PASSWORD` with them.
4. Run `make reload`, or by hand
   `make validate && make up && make dmz && make failover`, then
   `sudo ./scripts/schedule.sh`. `make failover` stops keepalived and removes
   what it installed. `schedule.sh` removes the sync timer.

---

## 9. Maintenance

### 9.1 Handover and reclaim

```bash
make failover-status   # keepalived's state, who holds DNS_VIP, the flag, both nodes' probes
make handover          # move DNS_VIP to the standby for planned work
make reclaim           # give it back
```

`make handover` first asks the standby both probe questions from this Pi: the
rewrite through its AdGuard, and `alive.gw-health` through the same AdGuard to
its Unbound. It refuses unless both pass. `FORCE=1` overrides that check, with
a banner. It then writes 1 to `/etc/keepalived/handover` and waits up to
15 s for `${DNS_VIP}` to leave this Pi. If the address does not leave, it
writes 0 back and fails, because a flag left at 1 would hand over to whatever
appeared next.

`make reclaim` writes 0. The Pi takes the address back once its probes pass
and `preempt_delay` has run.

The flag resets to 0 whenever keepalived starts. A reboot in the middle of
maintenance therefore reclaims by itself, and so does a keepalived package
upgrade, which restarts it. A reload keeps the flag. `failover-setup.sh`
reloads for a changed configuration, and also when nothing changed, so that
keepalived re-checks its track scripts and logs the result again. It restarts
only when keepalived was stopped or its systemd drop-in changed.

The handover never stops keepalived. With no healthy standby the Pi stays at 50.
It is then the only node advertising, so it keeps `${DNS_VIP}`. Stopping
keepalived instead would release the address whether or not anything could take
it.

A handover that lasts more than five to ten minutes pages you from the
standby. That is expected, and it is the same alert a real outage sends.

### 9.2 Restart, update, restore, reboot

- **`make restart` and `make update` wrap it.** They hand over, run the stack's
  units and reclaim. The reclaim is an `EXIT` trap in the shell that runs them,
  so it runs when a unit fails, on a Ctrl-C and when the SSH session drops.
  `failover-ctl.sh` puts the flag back itself if it is interrupted during its
  15 s wait. The Pi is left demoted only if the reclaim's `sudo` cannot run, and
  then the command says to run `make reclaim`. A refused handover is printed,
  and the command carries on with the old gap: the LAN has no DNS while AdGuard
  is recreated.
- **`make stop` hands over too, and then stops keepalived** with the rest of
  the gateway, once the standby holds the address. It refuses before
  stopping anything when the standby does not take it, unless `FORCE=1`
  (docs/01-install.md, Stopping everything). `make start` brings keepalived
  back through the failover step, whose start resets the flag, then
  reclaims. `make reinstall` stops the same way, and the standby answers the
  LAN until the reinstalled AdGuard answers again.
- **`restore.sh` hands over before it stops the stack, and refuses** if the
  standby does not take the address. `--no-standby` accepts the outage instead:

  ```bash
  sudo ./scripts/restore.sh --from /srv/backup/gateway/20260101-030000 --no-standby
  ```

  If the restore fails part way, DNS stays with the standby and the exit message
  says to run `make reclaim` once the Pi is sound. On a Pi where keepalived is
  not running, which includes a rebuild before `make failover`, there is nothing
  to hand over. The handover says so and exits 0, and the restore goes ahead
  with the LAN's DNS down. With failover off the restore says the same and goes
  ahead as with `--no-standby`. `make restart` and `make update` then carry on
  with the old gap. A restore onto a new card brings back `.env` but not the
  certificate `STANDBY_ADGUARD_CERT` names, which the backup does not hold. Copy
  it from the standby again (§8 step 4) before `make standby-sync`.
- **`make down` is not wrapped.** Stopping AdGuard fails the Pi's probe, and
  the standby takes over about 10 s later. Run `make handover` first if the
  gap matters.
- **Rebooting the Pi.** `make handover && sudo reboot`. The Pi reclaims by
  itself once it is healthy. `gateway-reboot.timer` does the same each week,
  once nothing holds it (docs/decisions.md, The Pi reboots once a week, after
  the router). A takeover that spans two of the standby's watch runs, five
  minutes apart, pages from the standby.
- **The standby.** While the Pi holds `${DNS_VIP}`, the standby can be
  restarted, updated or rebooted freely. The only cost is having no failover
  while it is away. Its `make restart`, `make update`, `make down`,
  `make purge` and `make reinstall` refuse while it holds `${DNS_VIP}`, unless
  `FORCE=1`, because at that point it is the LAN's only resolver. Its `make up`,
  `make restart` and `make update` also refuse while `table inet standby` is not
  loaded (§7).

### 9.3 Editing AdGuard

**Always on the Pi**, at `https://dns.${DOMAIN}`. The next sync carries the
change within 15 minutes, or at once with:

```bash
make standby-sync
```

**Never on the standby** for anything in §5's mirrored rows. The one exception
is an emergency during a Pi outage, when the standby is the only resolver. Once
the Pi is back, make the same change there at once. For a section the guard
compares (§5), the syncs refuse and alert until you do. The next one then finds
the standby already holding what the Pi sends, and pushes. Any other emergency
change is overwritten by the first sync after the Pi returns, with no refusal
and no alert. To discard the standby's change instead:

```bash
make standby-sync FORCE=1
```

`FORCE=1` overrides the divergence guard and nothing else, and the push then
records the standby's blocklists as they are. The preflight and the read-back
still apply.

The standby's own settings (its blocklists, query log and statistics) are
changed in its directory. To add a list, add it to
`config/static/adguard/filters.tsv` there and run `make adguard`. To remove one,
comment it out in that file and delete or disable it in the standby's UI (§9.5),
because the script only ever adds. Either way, then run
`make standby-sync FORCE=1` on this Pi: the sync compares the standby's
blocklists with the last push, and refuses every run until `FORCE=1` records the
new set. The standby's `make smoke` fails on a list its `filters.tsv` names and
AdGuard does not hold, on an enabled one it does not name, on AdGuard's default
filter switched back on and on more than 380,000 rules.

If an AdGuard account's password ever changes, change the `.env` that names it
too. Until then the sync fails at its first login, loudly and on purpose.

### 9.4 Moving a pin

AdGuard and Unbound carry **identical pins on both nodes**. `make validate`
compares them, and a sync between an old standby and a new Pi fails its log
and its version check. So a bump moves **the standby first, then the Pi, in
the same sitting**:

1. On this Pi, `make failover-status`: the Pi is healthy and holds
   `${DNS_VIP}`.
2. One commit moves the tag and the digest in `standby/compose.yaml` and
   `stacks/dns.yaml` together, as Renovate's pull request does. Podman goes by
   the digest, so a changed tag alone moves nothing. Once it is merged, run
   `git pull` and `make update` on the Zero. Only the standby's availability
   as a fallback is spent.
3. On the Pi, `git pull`, then `make validate`, which holds the two pins to
   each other. Then `make update` hands `${DNS_VIP}` to the already-updated standby,
   recreates AdGuard and Unbound and reclaims.
4. `make standby-sync`. The versions now match.

Every sync between steps 2 and 3 fails on the version difference, and the second
consecutive failure alerts about 30 minutes in, then hourly. That is the reason
for one sitting. A move can also trip the divergence guard first, when the new
version reports a setting differently from the value the last push recorded.
Leave it and move the Pi: the next sync passes, because the standby then holds
what the Pi sends. `FORCE=1` in between would push the old version's value,
which the new one may refuse. The same order holds for everything else the
parity check compares (§8, step 5): `git pull` and `make setup` on the Zero,
which installs a changed probe, keepalived's configuration and the firewall, and
restarts `sb-unbound` once `gateway.conf` has changed, then `make reload` here.

adguardhome-sync's own pin exists only here. `make pull` fetches it, through
the profile.

### 9.5 Reaching the standby

- **A shell.** SSH from `${ADMIN_SUBNET}` directly. From anywhere else on the
  LAN, jump through the Pi: `ssh -J <pi> <standby>`, where the standby is
  `${STANDBY_LAN_IP}`, never `${DNS_VIP}`: its firewall admits the Pi's SSH to
  its own address only. The Pi drops what it would forward to port 22 at
  `${STANDBY_LAN_IP}`, and at `${DNS_VIP}` while the standby holds it. A
  WireGuard peer reaches neither the standby nor the Pi's sshd, so from away
  the standby waits for home.
- **AdGuard's UI.** Through a tunnel, never across the LAN:

  ```bash
  ssh -L 8300:${STANDBY_LAN_IP}:3000 <standby>       # add -J <pi> from outside the admin range
  # then browse http://localhost:8300
  ```

  The tunnel's far end is the standby itself, which reaches its own published
  port without passing its `forward` chain. Use the UI to read the query log
  and the lists. For anything mirrored, edit the Pi instead (§9.3). Leave its
  encryption settings alone: the standby's `adguard-setup.sh` owns them.

### 9.6 The standby's certificate

The certificate the sync pins is valid for two years. From 30 days before it
expires, `make smoke` fails on both hosts, daily. Renew it on the standby
while this Pi holds `${DNS_VIP}`, because applying it restarts the standby's
DNS server briefly:

```bash
make adguard              # on the standby: a new certificate, in its last 30 days
make adguard RENEW=1      # on the standby: a new one at any time
```

Then copy it here as in §8 step 4, and run `make validate` and
`make standby-sync`. Until the copy, every sync fails at "cannot read the
standby's AdGuard": `standby-sync.sh` reads the standby itself before the tool
runs, and that read says `CERTIFICATE_VERIFY_FAILED` with
`self-signed certificate`, or past expiry `certificate has expired`. Either
failure alerts through the unit, and nothing falls back to plain HTTP.
`make validate` passes a replaced certificate that is still valid and names
`${STANDBY_LAN_IP}`. Only its fingerprint, against the standby's, tells them
apart. A standby rebuilt on a new card makes a new certificate too, and so does
a changed `${STANDBY_LAN_IP}`. `make reinstall` there keeps the one it has.

An expired certificate is only a note in `make validate`, never a failure. So it
never holds up `make up`, `make restart` or `make update` here, before a renewal
or while the standby is dead and cannot renew. One of them may be what brings
this Pi's AdGuard back, and `${DNS_VIP}` with it.

---

## 10. Failure modes

Each host's page holds its own symptoms, causes and fixes: this Pi's in
[failure-modes.md](failure-modes.md#dns-failover-and-the-standby), and the
standby's in [its failure-modes.md](../../standby/docs/failure-modes.md). Start
with `make failover-status` on this Pi and `make status` on the standby, which
between them say who holds `${DNS_VIP}` and why. A failed sync names its step in
`journalctl -u gateway-standby-sync.service -n 60` (§6).

---

## 11. Acceptance drills

Each drill is judged from **both nodes' transition logs**, not from where the
address sits afterwards. A dual MASTER that has already healed leaves no trace
in `ip addr`. Keep both clocks synchronised so the timestamps compare, and
read the logs like this:

```bash
journalctl -u keepalived --since "30 min ago" -o short-precise | grep -E 'Entering [A-Z]+ STATE|effective priority'
```

A LAN client running a query loop gives the client's side of the picture. It
prints nothing while every answer is right:

```bash
while :; do
  r="$(dig +short +time=1 +tries=1 media.${DOMAIN} @${DNS_VIP})"
  [ "$r" = "${PI_LAN_IP}" ] || echo "FAIL $(date +%T) ${r:-no answer}"
  sleep 0.2
done
```

**Record on first bring-up, on both hosts:** `podman version`,
`sudo podman info --format '{{.Host.NetworkBackend}}'` (it must say
`netavark`), `sudo nft list tables` (it must name `inet netavark`) and
`keepalived -v`.

1. **AdGuard, then Unbound, dies on the Pi.** Run
   `sudo systemctl stop gw-adguardhome`. *Pass:* within about 10 s the standby
   logs `Entering MASTER STATE` and the Pi logs `Entering BACKUP STATE`, each
   once. `nslookup traefik.${DOMAIN} ${DNS_VIP}` answers `${PI_LAN_IP}`, and a
   domain on the standby's lean list is blocked. Then run
   `sudo systemctl start gw-adguardhome`. *Pass:* the Pi reclaims once, about
   45 s after its AdGuard answers again (rise 10 s, then `preempt_delay`).
   Repeat with `sudo systemctl stop gw-unbound`. *Pass:* a single takeover
   within about 20 s. Until then, `alive.gw-health` through `${DNS_VIP}` fails,
   because it is TTL 0 and never cached (§3). From the takeover on it answers
   `127.0.0.53` without a break, through the reclaim after
   `sudo systemctl start gw-unbound`. The standby's watch, if it runs in
   between, blames the Pi's Unbound rather than a split-brain.
2. **The Pi reboots while the standby is MASTER.** Run `make handover`, then
   `sudo reboot`. *Pass:* the Pi's log for the new boot shows BACKUP until it
   reclaims, at least 30 s after its probes pass. At no instant do both
   journals put their node in MASTER together.
3. **The Pi loses power.** Pull the Pi's supply, not the Zero's. *Pass:* the
   standby logs MASTER within about 4 s, the query loop's failures span no more
   than about 4 s, and the takeover alert arrives within about 10 minutes. With
   the Pi's `HEARTBEAT_URL` set, its check pages within about 15 minutes, and
   the standby's stays up.
4. **The WAN is unplugged for 15 minutes.** *Pass:* **zero** transitions on
   either node. `media.${DOMAIN}` and `alive.gw-health` keep answering on
   `${DNS_VIP}`. Public names that are not cached fail, and `make smoke` says
   so. With both `HEARTBEAT_URL`s set, both checks page within about 15 minutes
   and recover at the first pings after.
5. **Handover and reclaim under load.** Run the query loop on a wired and a
   wireless client. Then run `make handover`, wait, then run `make reclaim`.
   *Pass:* no `FAIL` line on either client. `ip neigh show ${DNS_VIP}` on each
   shows the standby's MAC after the handover and the Pi's after the reclaim.
6. **The network stack reconfigures under the holder.** On the node holding
   `${DNS_VIP}`, run `sudo systemctl restart systemd-networkd`, then
   `sudo networkctl reconfigure <its LAN_IF>`. Do it on the Pi, then on the
   standby after a `make handover`. The Zero's interface name comes from its own
   `.env`. *Pass:* no `Entering BACKUP STATE` for either event, and the address
   stays on the interface throughout. A sub-second BACKUP/MASTER pair means
   `KeepConfiguration=static` or the NetworkManager exclusion is missing (§10).
7. **From the clients.** Run `./scripts/client-check.sh` from a wired and a
   wireless laptop (docs/01-install.md). *Pass:* it reports that the only
   advertised resolver is `${DNS_VIP}`, and that the standby holds the rewrite.
8. **The standby rebuilds its filters while serving.** Run `make handover`. On
   the standby, watch `grep MemAvailable /proc/meminfo` and
   `systemctl show -p NRestarts --value sb-adguardhome` every second. Then force
   a refresh:

   ```bash
   # the standby's ADGUARD_USER and ADGUARD_PASSWORD, and printf is a shell
   # builtin, so neither reaches a command line
   read -r -p 'AdGuard user: ' U; read -rs -p 'password: ' P; echo
   printf 'user = "%s:%s"\n' "$U" "$P" | curl -sS -K - -X POST -H 'Content-Type: application/json' \
     -d '{"whitelist":false,"force":true}' "http://${STANDBY_LAN_IP}:3000/control/filtering/refresh"
   ```

   *Pass:* MemAvailable stays above 50 MiB and `NRestarts` does not move. The
   query loop shows no failure. Record the lowest MemAvailable, then
   `make reclaim`.
9. **The sync fails when it should.** Set a wrong `STANDBY_ADGUARD_PASSWORD` in
   this `.env` and run `make standby-sync`. *Pass:* the unit fails, and
   `systemctl show -p Result gateway-standby-sync.service` is not `success`.
   Restore the value. Do this once or twice at most: after five refused logins
   AdGuard blocks the Pi's address for 15 minutes. Repeat with the standby
   powered off. Then make another certificate for the same address:

   ```bash
   openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
     -keyout /dev/null -out /tmp/other.crt -subj /CN=x \
     -addext subjectAltName=IP:${STANDBY_LAN_IP} \
     -addext basicConstraints=critical,CA:FALSE
   chmod 644 /tmp/other.crt
   ```

   Point `STANDBY_ADGUARD_CERT` at it, and run `make standby-sync` while
   `sudo tcpdump -ni ${LAN_IF} host ${STANDBY_LAN_IP} and tcp port 3000` runs.
   *Pass:* the unit fails at "cannot read the standby's AdGuard", on
   `CERTIFICATE_VERIFY_FAILED` and `self-signed certificate`. tcpdump shows
   nothing. That read is `standby-sync.sh`'s own. To see the published image's
   pinning refuse the same certificate, run the tool alone, from
   `/opt/selfhost/gateway`, with the other certificate still named:

   ```bash
   ../tools/stack.sh . run adguardhome-sync
   ```

   *Pass:* `Error getting replica status` with
   `x509: certificate signed by unknown authority`, and `Sync done` at `ERROR`.
   Then, with everything restored, `make standby-sync` must pass. Its journal
   shows the tool's `Disabled features` line naming exactly `DHCP.ServerConfig`,
   `DHCP.StaticLeases`, `QueryLogConfig`, `StatsConfig`, `Filters.Blacklist` and
   `TLSConfig`. `Connected to replica` names port 3443.

Drills 2, 3 and 5 are the ones that need a person watching. The rest can be
repeated after any change to either directory's keepalived, firewall or sync.
