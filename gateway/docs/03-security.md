# Detection, filtering and authentication

## CrowdSec

Two signal sources feed one agent:

| Source | Acquisition | Detects |
|---|---|---|
| Traefik access log | file, JSON | scanning, brute force, crawling, CVE probes |
| AppSec (WAF) | in-band, port 7422 | probes for known CVEs (the hub's `vpatch-*` virtual patches) and a few generic rules, from callers outside `clientTrustedIPs`. No CRS, so generic SQL injection, XSS and command injection pass. `lan-only` refuses every caller it sees, so it yields bans, not a filter in front of a backend |

Two that look like sources are not, by decision. The Authentik server log is not
read: the hub's one parser for it is a third-party author's (`firix/authentik`),
and no source outside the whitelist reaches Authentik (a DMZ host meets
`lan-only` at Traefik first), so it could ban no one (docs/decisions.md, No
third-party CrowdSec parser for Authentik). Failed logins against the IdP
produce no decision, and the second factor is the control. The host's `auth.log`
is not read either: only `@trusted_admin` reaches sshd, and every address in it
is whitelisted, so SSH brute force could ban no one, and making those ranges
bannable would let a mistyped password cut the operator off DNS and the recovery
tools. CrowdSec therefore mounts no host log (docs/decisions.md, No host log is
mounted into CrowdSec).

Traefik writes its access log to `/var/log/traefik/access.log` rather than
stdout, in JSON on a shared volume, with header capture reduced to `User-Agent`:
enough for the parsers, without cookies or authorisation headers. Query strings
are kept, because CrowdSec's scenarios read them. What Traefik answers itself is
logged too (`addInternals`): the 418s of `homarr-refused` and
`recovery-refused`, and the dashboard.

Some traffic writes no line at all, by `observability.accessLogs: false`. Two
are entry points. `ping` is what Traefik's own health check, Homepage's status
and Uptime Kuma's monitor ask. `web`, on port 80, answers every address with a
redirect to HTTPS, where the address is asked again and logged as its own router
says, so its line would hold what a router below keeps out (docs/decisions.md,
Traefik logs what it answers itself). The others are the routers `searxng`,
`actual`, `ghostfolio`, `inbox-zero`, `nametag`, `opennutrition`, `dawarich`,
`dawarich-key`, `dawarich-api`, `dawarich-refused`, `bills`, `bills-refused`,
`aurral-subsonic`, `audiobookshelf-token` and `ntfy-token`. A search is in its
URL, each sign-in to Actual or Ghostfolio ends at a URL that carries a session,
Inbox Zero's paths name the couple's correspondents, Nametag's searches the
people they know, openNutrition's paths what they eat and Dawarich's where they
were (docs/decisions.md, Actual's, Ghostfolio's and Inbox Zero's routers write
no access log). A phone may send Dawarich its key in the address
(docs/04-services.md, The one API that passes the sign-in). The bills'
calendar's path is its secret address, which its refusal's paths hold mistyped
(personal/docs/decisions.md, The bills: Actual's own schedules, told once and
served as a calendar by address). Every call to Aurral's Subsonic API carries
its player's password or a hash of it (docs/decisions.md, Aurral is at
`music.${DOMAIN}` on `chain-internal`, with its onboarding refused), and every
request `audiobookshelf-token` takes carries a token that signs in as its
account (docs/decisions.md, Audiobookshelf's tokens in a query write no access
log), as `ntfy-token`'s do for the account that reads every alert. CrowdSec
loses little by that: every caller those routes admit is inside `lan-only`,
which CrowdSec's whitelist holds, and a DMZ host refused there is still logged
on every other route it tries.

The bouncer is `github.com/maxlerebourg/crowdsec-bouncer-traefik-plugin`,
built into `gw-traefik`'s image, loaded via `experimental.localPlugins` and
mounted into `chain-authenticated`,
`chain-identity` and `chain-identity-admin` as the **first** middleware, so a
banned address is dropped before Authentik, rate limiting or any backend is
touched. Nothing is published, so every household caller sits in
`clientTrustedIPs` and passes uninspected. The plugin inspects only callers
from outside the trusted ranges. There are two kinds: a DMZ host, which
`gateway.nft` lets reach Traefik, and the Pi's own containers, whose
connections arrive from a `${DOCKER_SUBNET}` bridge address (Uptime Kuma's
certificate monitor asks `auth.${DOMAIN}` every two minutes, and the engine's
whitelist spares it). A caller from the internet through a forward put back
on the router is dropped by `gateway.nft` before it reaches Traefik. CrowdSec
can ban a DMZ host, and `lan-only` refuses both kinds in any case, so AppSec
protects no backend here: it yields alerts and decisions.

```mermaid
flowchart TB
  REQ(["an HTTP request reaches Traefik"]) --> CH{"what chain does this router carry?"}
  CH -->|"chain-internal,<br/>chain-internal-sameorigin,<br/>chain-recovery, chain-admin,<br/>chain-admin-sameorigin,<br/>chain-status, chain-household,<br/>chain-household-sameorigin,<br/>chain-personal,<br/>chain-personal-map,<br/>chain-proxmox-host or<br/>chain-personal-vm:<br/>no crowdsec middleware at all"| ALLOW(["lan-only, home-only or<br/>admin-only decides, then<br/>authentik on each of them<br/>but chain-internal, its<br/>variant and chain-recovery"])
  CH -->|"chain-authenticated,<br/>chain-identity or<br/>chain-identity-admin"| TRUST

  TRUST{"is the source in clientTrustedIPs?<br/>${LAN_SUBNET}, ${WG_SUBNET}"}
  TRUST -->|"yes: ServeHTTP returns at isTrusted,<br/>ahead of the AppSec branch:<br/>not exempted, never inspected"| BACK(["the rest of the chain decides:<br/>lan-only, and on<br/>chain-authenticated,<br/>rate-limit and authentik"])
  TRUST -->|"no: a DMZ host, or the Pi's own<br/>containers from a bridge address"| DEC

  DEC{"does the streamed decision cache<br/>hold this exact address? Ip-scoped<br/>decisions only"}
  DEC -->|"yes"| B403(["403"])
  DEC -->|"no, or LAPI unreachable,<br/>which updateMaxFailure -1<br/>makes a non-event"| WAF

  WAF{"AppSec verdict"}
  WAF -->|"blocked, or an unreadable body"| B403
  WAF -->|"500: fail CLOSED"| B403
  WAF -->|"401, its key check timed out<br/>with nothing cached: fail CLOSED"| B403
  WAF -->|"unreachable: fail OPEN"| LANO
  WAF -->|"clean"| LANO{"lan-only, next in the chain"}
  LANO -->|"always, for a source outside the trusted ranges"| B403
```

Two branches in that picture are easy to misread as exemptions and are not.
`clientTrustedIPs` returns *before* the AppSec branch, so a LAN or VPN client is
not merely un-bannable, it is never inspected by the WAF at all. And the two
AppSec failure edges are deliberately different postures, set by
`crowdsecAppsecUnreachableBlock: "false"` and
`crowdsecAppsecFailureBlock: "true"`: an engine that is **unreachable** has
inspected nothing through no fault of the request, so the request passes. An
engine that is **up and answering 500** has also inspected nothing, but
something is wrong that the operator should see, so the request is refused.

The module path is worth checking if you ever edit it. The plugin's source is
in Traefik's image, fetched once by `images/traefik/Dockerfile` against a
sha256, so a start fetches nothing ([decisions.md](decisions.md), The CrowdSec
plugin is built into Traefik's image). `traefik.yaml` sets
`abortOnPluginFailure: true`, so a plugin Traefik cannot find or build stops it
([failure-modes.md](failure-modes.md)). At Traefik's default, `false`, Traefik
would log "Plugins are disabled" and keep running, and every router whose chain
names `crowdsec` would fail to build and answer 404 (`cmd/traefik/traefik.go` at
the pinned release). The routes would break rather than serve without the
bouncer. `chain-internal`, its variant for Jellyfin and
`chain-recovery` deliberately omit it: LAN and VPN sources are already
constrained by `ipAllowList`, and banning yourself from the Traefik dashboard is
an unpleasant way to learn about `crowdsecMode`.

`clientTrustedIPs` whitelists the LAN and VPN ranges at the bouncer so
internal traffic is never evaluated against decisions.

**Mode: `stream`, not `live`.** The bouncer holds a local copy of the decision
list and refreshes it every 15 seconds, so a request never blocks on a LAPI
round trip. It is also the only mode that can keep serving when the LAPI cannot
be reached: `live` answers a failed lookup with a ban, and `stream` does the
same after `updateMaxFailure` failed polls, unless that is `-1`, as it is here.
Traefik therefore depends on CrowdSec only with `service_started`. That is a
side picked, not a trade-off avoided: during an outage availability holds and
protection decays. Bans already held are enforced until they expire, and no new
ones arrive. AppSec inspects nothing
(`crowdsecAppsecUnreachableBlock: "false"`), and a Traefik restarted before
CrowdSec is back starts with no bans at all. The comment in `crowdsec.yaml.tmpl`
gives the reasons (docs/decisions.md, Both halves of the CrowdSec middleware
fail open).

Internal sources are whitelisted twice over: at the bouncer via
`clientTrustedIPs`, and in the engine via a `s02-enrich` parser whitelist, so a
misbehaving LAN device generates no decision at all rather than one that is
merely ignored. The engine's list is `whitelists.yaml.tmpl` alone:
`DISABLE_PARSERS` removes the image's `crowdsecurity/whitelists`, which spares
every RFC 1918 address. The DMZ is in neither list, on purpose. It is the
segment trusted least, so a DMZ host that probes Traefik earns a decision like
any outside caller, and the host bouncer then cuts it off from everything
through the Pi, its own routes included, for four hours unless the decision is
deleted sooner (docs/decisions.md, CrowdSec's remediation is the image's own
`profiles.yaml`).

### Operating it

```bash
../tools/stack.sh . exec crowdsec cscli metrics
../tools/stack.sh . exec crowdsec cscli decisions list
../tools/stack.sh . exec crowdsec cscli alerts list
../tools/stack.sh . exec crowdsec cscli decisions delete --ip 203.0.113.10
../tools/stack.sh . exec crowdsec cscli decisions add --ip 203.0.113.10 --duration 24h
../tools/stack.sh . exec crowdsec cscli bouncers list
../tools/stack.sh . exec crowdsec cscli hub list
```

`BOUNCER_KEY_traefik` registers the bouncer on start from
`CROWDSEC_BOUNCER_KEY`. The same value is rendered to
`/etc/traefik/crowdsec-lapi-key`, mode 0600 and outside the `dynamic/` directory
Traefik's file provider reads, and the plugin reads it through
`crowdsecLapiKeyFile`. It is never inlined into the middleware: `api@internal`
publishes plugin options to every LAN and WireGuard client (docs/decisions.md,
The bouncer key is read from a file), and `make validate` fails a rendered
`dynamic/` that carries it. The registration happens only under a name CrowdSec
does not already hold, so a database kept from an earlier install, or a key
changed in `.env` since, leaves the old key registered. The plugin is then
refused on every poll, and AppSec's 401 becomes a 403 for every public request
from outside the trusted ranges, which nobody at home sees. `bouncer-setup.sh`
registers both keys again whenever the LAPI refuses one, and `make smoke` fails
a bouncer that has not pulled decisions in the last two minutes.

**What the environment cannot declare** is kept by `scripts/crowdsec-setup.sh`:
the install's `crowdsec` step and every `make reload` run it, as does
`make crowdsec` on demand. `gateway-crowdsec-hub.timer` runs it each morning
with `--hub`. `make smoke` runs its `--check` and fails on anything it would
change. It holds four things, and reloads CrowdSec, with no restart's gap, only
when one of the first two changed or a console accepted the Pi since CrowdSec
last started:

- **Registered with the Central API.** Without a console account the agent is
  still online. `DISABLE_ONLINE_API: "false"` registers the instance with
  CrowdSec's Central API on its first start, and from then on it sends the
  alerts its hub scenarios raise (scenario, source address, decision) and
  usage metrics, and pulls the community blocklist every two hours. The
  list's size follows how much the instance contributes, not enrolment. A
  first start that reached the hub but not the Central API leaves
  `online_api_credentials.yaml` empty and the Central API off for good, with
  CrowdSec otherwise running and nothing saying so. The script finds the
  credentials empty and registers again (`cscli capi register`). The daily run
  fails, which alerts, for as long as the Central API does not answer.
- **Neither alert context nor bans by hand sent out.** An enrolment turns both
  on unless told not to (`cliconsole/console.go` at the pinned release). Context
  sends each alert's requests to the console, their paths and query strings,
  tokens included. `manual` sends every decision added by hand to the Central
  API and the console as the household's own report (`shouldShareAlert`,
  `apic.go`), and `make smoke` adds one every morning. The script turns either
  off again.
- **The LAPI allowlist `gateway`**: the engine whitelist's ranges, as rendered,
  and those `CROWDSEC_ALLOWLIST` adds in `.env`. The whitelist only filters what
  the agent reads. The allowlist also refuses a ban by hand
  (`cscli decisions add` answers that the address "is allowlisted by item
  192.168.0.0/24 from gateway"). It drops what the console and the community
  blocklist send for its ranges and deletes a decision already held for one.
  AppSec inspects none of its sources, reading the allowlists every 60 s
  (`pkg/appsec/allowlists/allowlists.go` at the pinned release). A value added
  by hand to the list `gateway` is removed at the next run, so an address that
  must never be banned goes in `CROWDSEC_ALLOWLIST`. `make validate` refuses one
  that is not an address or a range, one broader than a /8 and one in
  `DMZ_SUBNET`.
- **Enrolled in the household's console**, where `.env` sets
  `CROWDSEC_ENROL_KEY`: the enrolment sent, and CrowdSec reloaded once the
  console accepts it (The console, below).

With `--hub` it also moves the hub's index and every item installed to the hub's
newest, which the entrypoint does only at a start whose index is a day old
(docs/decisions.md, CrowdSec's hub content floats), so new virtual patches
arrive between restarts too. It prints what moved and reloads. The two items the
estate taints, `crowdsecurity/linux` and `whitelist-good-actors`, stay as they
are.

**A start without the internet** brings CrowdSec up from what it holds: the
LAPI, AppSec, every decision it held and the hub items it installed. The image
alone would not start. Each `cscli` install its entrypoint runs asks
`version.crowdsec.net` which hub branch to use and fails without an answer, and
the LAPI does not start when its login to the Central API fails, unless the
token it saved is still valid. So CrowdSec starts through
`config/static/crowdsec/start.sh`, which tries both first, each for 30 seconds
at most, and then runs the image's entrypoint. Where either fails, it writes
`config.yaml.local`, which CrowdSec and cscli read over `config.yaml`: the hub
branch cscli last chose, and the Central API's credentials read from
`/dev/null`. CrowdSec then runs without the Central API, sending and pulling
nothing, and the community blocklist's entries it holds last until each
expires. Every five minutes the script tries again, takes out each part that
succeeds and reloads CrowdSec once the login does. Its lines in CrowdSec's log
start `start.sh:` and give cscli's error, and `make smoke` fails while CrowdSec
runs without the Central API (docs/decisions.md, CrowdSec starts without the
internet). A first start still needs the internet, to install the hub's items
and register.

**The console.** Enrolling attaches the instance to a CrowdSec console account,
which adds the console, the blocklists subscribed there and, on a paid plan, the
console's power to add and delete decisions on this LAPI (docs/decisions.md,
CrowdSec enrols by a key from `.env`, never on a command line). The allowlist
above bounds that power: a console's ban of a household range is dropped. Give
the console's account a second factor first. Then make an enrolment key in the
console, once, and put it in `.env` as `CROWDSEC_ENROL_KEY`. The crowdsec step,
at the install or the next `make reload`, sends the enrolment, named after the
Pi's host name and tagged `raspberry-pi`, `gateway` and `traefik`, and waits a
minute for the console to accept it. The console holds a new engine until it is
accepted on its **Security Engines** page, unless the account's Auto-enroll is
on. The next `make reload`, or the morning's upkeep, then reloads CrowdSec to
take it up, and `make smoke` fails until it has. To enrol at once, under another
name if you like:

```bash
make crowdsec-enrol NAME=pi-gateway
```

It waits up to sixteen minutes. Without a key it enrols by a link instead:
`cscli console enroll --quick` gives one, valid for fifteen minutes, that you
open while signed in to the console. Either way the script makes sure neither
option above was turned on. The key reaches no command line, where every local
account could read it while cscli ran, and not CrowdSec's environment: the
image's entrypoint would enrol again at every start, under `set -e`, with
context sharing on, and a key the console refuses, or a console error, would
then stop CrowdSec before its Local API and AppSec start.

**A ban the agent makes itself is told to `ALERT_URL`**, when it is set, by
`gateway-crowdsec-summary.timer` within two minutes: the kind of source, a DMZ
host or one of the Pi's containers, the scenario and how long, never the
address, as `alert.sh` sends none to a notification service. Nothing outside
the house reaches Traefik, so such a ban is a DMZ host cut off from
everything through the Pi until it ends, which the household should hear of.
`make decisions` on the Pi names the address, and `make unban IP=` lifts it.

### Beyond HTTP: the host bouncer

The plugin only sees traffic that traverses Traefik. WireGuard (UDP 51820), DNS
(53), SSH (22) and Squid (3128) do not, so on its own a decision would mean
"banned from the website" and nothing more. `crowdsec-firewall-bouncer-nftables`
closes that gap: it runs on the host, because a container cannot sensibly own
the Pi's ruleset, and drops banned sources before any gateway rule sees them.

Three properties of that drop are easy to miss:

- **It works both ways.** The bouncer matches the source address alone, in
  `input` and `forward`, with no exemption for established connections
  (`nftables_context.go` at the pinned release), so nothing on the Pi, in its
  containers or in the DMZ can reach a banned address either: a connection
  opens, its replies are dropped and it times out. That covers Squid's fetches,
  Unbound's recursion and a DMZ host's egress.
- **It enforces the community blocklist on every port.** With the online API on,
  the Central API's 3,000 to 15,000 addresses are dropped here like local bans,
  WireGuard's port included, so a roaming peer whose public address there is on
  the list cannot connect from that network. `whitelists.yaml` cannot spare it:
  it is a parser whitelist, which filters the logs CrowdSec reads and never a
  decision pulled from the Central API, added by `cscli` or sent by the console
  (`ApplyApicWhitelists` and `CreateAlert` at the pinned release). Only a LAPI
  allowlist does: put the network's address or range in `CROWDSEC_ALLOWLIST` and
  run `make crowdsec` ([Operating it](#operating-it)). `cscli decisions list`
  hides the community blocklist. `-a` shows it.
- **It enforces addresses, not ranges.** A `Range` decision
  (`cscli decisions add --range`, a console blocklist or the image's
  `default_range_remediation` profile) is cut at its `/` into its first address
  (`normalizedDecisions` in `nftables.go`, into a set with no interval flag).
  The Traefik plugin looks a request up by its exact address (`bouncer.go` at
  the pinned release). So neither bouncer enforces the rest of the range. Ban
  the addresses that matter one by one, or refuse a range in `gateway.nft`.

```mermaid
flowchart LR
  LAPI[("CrowdSec LAPI<br/>127.0.0.1:808, loopback only")]
  WL["whitelists.yaml: ${LAN_SUBNET}, ${WG_SUBNET},<br/>${DOCKER_SUBNET} and loopback, not ${DMZ_SUBNET}"]
  BNC["crowdsec-firewall-bouncer-nftables<br/>a host package, not a container"]
  TBL["table crowdsec, priority -20<br/>one base chain per hook: a base chain has<br/>exactly one, so input and forward are two"]
  DROP(["DROP, an Ip-scoped ban: the source loses HTTP,<br/>DNS, WireGuard, SSH and Squid at once,<br/>and nothing here can reach it either"])

  WL -.->|"the engine's detections never ban these, and the LAPI<br/>allowlist gateway, holding the same ranges, refuses a<br/>cscli, console or Central API decision for them. The<br/>bouncer has no trusted-IP concept of its own"| LAPI
  LAPI --> BNC --> TBL --> DROP
```

The two enforcement points do not fail alike, and that asymmetry is deliberate.
When CrowdSec is unreachable the plugin keeps serving (`updateMaxFailure: "-1"`)
while the host bouncer goes on enforcing the set it already holds, because a
loaded nftables set needs nothing running to keep working. An outage therefore
loosens the HTTP layer and leaves the kernel layer as it was, each ban ending at
its decision's own expiry, unless the bouncer restarts during it. Stopping it
removes its table. The new process builds an empty one and its first pull fails,
so it removes that too and exits. Then systemd starts it again every 10 s until
the LAPI answers. A reboot, a package upgrade (its `prerm` stops the unit) and a
crash are such restarts, and after one the kernel holds no ban until CrowdSec
answers. Do not restart the bouncer while CrowdSec is down, and never run
`crowdsec-firewall-bouncer -t` on the live host: the configuration test builds
the same table and deletes it on exit, and the running bouncer does not make it
again.

```bash
sudo ./scripts/bouncer-setup.sh
```

The script offers to add the CrowdSec repository if the package is not already
available, and on Debian 13 prints the steps to add it by hand instead, since
upstream's installer writes a source whose index is empty there. It renders
`/etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml` at
mode 0600 from `config/templates/bouncer/`, enables the service and prints the
LAPI's view of its own bouncers. Re-run it after changing the key or upgrading
the package. Three things make it work:

- **LAPI on loopback.** `stacks/security.yaml` publishes `127.0.0.1:808:8080`.
  The bouncer is not a container and cannot use `gw_security`. Loopback keeps
  the decision API off every real interface, which matters because that API can
  add and delete bans. The port is below 1024 because the bouncer, as root,
  enforces whatever answers there: while CrowdSec is down only root can take
  it, and the script sends no key unless `ss` says Podman's conmon holds it.
- **Its own key.** `CROWDSEC_FIREWALL_BOUNCER_KEY` is separate from the Traefik
  plugin's, registered from `BOUNCER_KEY_firewall`, so revoking one bouncer
  does not disarm the other. `bouncer-setup.sh` checks the key with the LAPI
  before starting the bouncer, which otherwise exits on `access forbidden`.
- **Its own table, hooked first.** The bouncer owns `table crowdsec` at priority
  −20. The gateway's own chains sit at 0 (input) and −10 (forward). A ban is
  therefore the first verdict, though it would hold at any priority: an accept
  hands a packet on to the next base chain, and a drop is final. The corollary
  is invariant 9: **never `nft flush ruleset`** to reload policy, or every
  active ban is gone until the bouncer restarts, because it builds its table
  only when it starts. `gateway.nft` deletes and recreates only its
  own tables, `dmz-setup.sh`'s revert snapshots and restores those two alone,
  and `nftables.service`, whose Debian unit stops with a full flush on every
  package upgrade, stops through a drop-in that deletes only them. `make smoke`
  fails while the unit still flushes.

Verify enforcement rather than assuming it: a bouncer that registered but is
not banning looks identical to one that works. `sudo ./scripts/smoke.sh` does
it, and so does the daily run under `gateway-smoke.timer`, which runs as root.
`make smoke`, run unprivileged, tries `sudo -n` and otherwise reports the
check skipped. A sudoers grant of `python3`, which forges the datagram below,
is a grant of root, however narrow it looks. It adds a two-minute decision for
`203.0.113.250`, an RFC 5737 address no client can hold, and waits up to three
of the bouncer's pulls for it to reach a set in `table ip crowdsec`. A rule in
the bouncer's `input` chain and one in its `forward` chain must drop every
packet from that set, with only counters and other drops ahead of either. Then
it forges a datagram from that address to `127.0.0.1`, which must die on the
input rule, its counter rising, while the same datagram from `203.0.113.251`
arrives. The decision is deleted when the run ends or is interrupted, and
expires two minutes after it was added if the run is killed outright. Its
alert stays in `cscli alerts list`. The forward chain is read, not exercised,
and nothing forged crosses a wire. The same by hand:

```bash
../tools/stack.sh . exec crowdsec cscli bouncers list
../tools/stack.sh . exec crowdsec cscli decisions add --ip 203.0.113.250 --duration 2m

# Not the `inet` family the gateway's own table uses: the bouncer makes one
# table per address family, and a set and a rule per decision origin, so a
# decision added here lands in crowdsec-blacklists-cscli.
sudo nft list tables                 # expect a 'crowdsec' table alongside 'gateway'
sudo nft list table ip crowdsec      # the address in the set, and a drop on it in
                                     # crowdsec-chain-input and crowdsec-chain-forward

../tools/stack.sh . exec crowdsec cscli decisions delete --ip 203.0.113.250
```

If `nft list tables` shows no `crowdsec` table at all, the bouncer is not
enforcing regardless of what `cscli bouncers list` reports: registration and
enforcement are different things.

The repository fixes the bouncer's version as well as its name:
`../tools/host-packages.txt` pins `crowdsec-firewall-bouncer-nftables`, and
`bouncer-setup.sh` installs that release from CrowdSec's distribution-neutral
source, which the packages step writes under the key committed in
`../tools/apt-keys/`, and holds it there, so no `apt upgrade` moves it. Renovate
proposes each new release from packagecloud's arm64 index. Its option names and
its first pull are read against the template before the pin moves, and
`make smoke` fails any other release installed, or one not held. The same list
holds the host's other packages, Debian's, Podman, nftables, keepalived,
logrotate, sshd and the rest, at their floors, the archive's newest builds when
last raised, newer as unattended-upgrades brings them. The dashboard's Host
packages tile names each floor the archive has passed (below). The estate's
[docs/facts.md](../../docs/facts.md) lists every one.

## Geoblocking WireGuard

The router forwards one port to the Pi, `WG_PORT`/udp, and nothing else from the
internet reaches the house. `GEO_ALLOW` names the countries a new WireGuard
handshake may come from: `AU` by default, or a list such as `AU,NZ`. Empty, it
lets the port take a handshake from anywhere.

**What it buys.** Less than a geoblock in front of a web server would.
WireGuard answers nothing but a valid handshake from a key it holds, so a
scanner meets silence from every country either way, and there is nothing the
geoblock hides that was visible. What it narrows is where a stolen peer key,
copied from a lost phone or an exported configuration, can be used from, and
where a flaw in WireGuard's handshake handling could be reached from: an
Australian address, rather than any. That stops the opportunist and not the
determined, for whom a virtual server in Sydney costs little. It never
replaces disabling a lost peer in wg-easy.

**What it costs.**

- **Travel.** A phone on hotel Wi-Fi abroad, or on a travel eSIM that leaves
  the network there, has a foreign address and is refused. An Australian SIM
  roaming abroad usually returns through its home network and keeps an
  Australian address, but that is the carrier's choice, not a promise. Before
  travelling, add the country (`GEO_ALLOW=AU,JP`) and run `make geo`. From
  abroad without it there is no way in: refusing that handshake is the
  geoblock working, and nothing here can tell the operator's from a thief's.
- **Accuracy.** The list places each address where it is used, at country level.
  It is sometimes wrong, about a new allocation above all. An Australian address
  placed elsewhere is refused until a later list corrects it, and `GEO_ALLOW`
  naming that country as well is the only remedy until then.
- **Nothing else.** A tunnel already up passes `ct state established` before
  the geoblock is reached, so a list that changes, or a refused country, never
  cuts one. The LAN's own handshakes, through the router's NAT loopback to
  `WG_HOST` or straight to the Pi, come from private ranges, which are always
  admitted.

**How it works.** With `GEO_ALLOW` set, `make dmz` loads `geo.nft` with the rest
of the ruleset: a set, `geo_allow`, and one chain, `geo_input`, jumped to just
above WireGuard's accept. It drops a new handshake from an IPv4 address outside
the set and the private ranges, and every handshake over IPv6, which the list
places nowhere and which is off end to end (docs/decisions.md, IPv6 is off end
to end). `scripts/geo-allow.sh` fills the set from DB-IP's IP to Country Lite
list: the named countries' IPv4 ranges, merged into prefixes and loaded in one
transaction, so the set is never part-loaded.

The set is declared holding every address, so it **fails open**. Each load of
the ruleset, at boot, on an nftables restart or reload and in `make dmz`, admits
every country until the list is put back, by `gateway-geo-restore.service` after
`nftables.service` and by `dmz-setup.sh` after `keep`. A list that cannot be
fetched leaves the last good one loaded, and before any has loaded, every
country is admitted. The trade is deliberate: a DB-IP outage or a broken
download costs the geoblock for a while but never the household's VPN, and
WireGuard still authenticates every handshake meanwhile. A list is refused, and
the last one kept, when it names no address for one of the countries, when its
format has changed, when it would admit the whole internet or when it holds
under half the addresses of the last one for the same countries, which is
likelier a broken file than a shrunken country. `make geo FORCE=1` loads that
one regardless.

`gateway-geo.timer`, which `make schedule` installs, runs it on Mondays at
04:40. DB-IP publishes monthly, so most weeks find the month's list loaded
and download nothing. Each run reports success to Uptime Kuma's "WireGuard
geoblock list" push monitor, so a timer that stopped is missed within eight
days. A run fails, and alerts through `ALERT_URL`, when there is no list to
fall back on, or the newest it can load is DB-IP's for a month that began
more than 45 days ago, so a month's list still missing in its second half.
`make geo FILE=dbip-country-lite-YYYY-MM.csv.gz` builds from a list fetched
elsewhere, for a Pi that cannot reach `download.db-ip.com`.

`make validate` walks the input chain as rendered: before a list loads, every
country reaches the port. With one, a stand-in for it, a new handshake from
anywhere else stops while the country's and the private ranges' pass. It fails
the jump moved below WireGuard's accept, the IPv6 drop missing and `geo.nft`
rendering without `GEO_ALLOW`. `make smoke` compares the set as loaded with the
list `geo-allow.sh` last built, and fails a set that still admits every country,
a list built for other countries, one more than 45 days old and a missing timer
or restore unit. It reports how many handshakes the geoblock has dropped since
the ruleset loaded.

**Turning it off.** Empty `GEO_ALLOW` and run `make geo`, which admits every
country at once, then `make reload`, which removes `geo.nft`, the timer and
the restore unit.

**The router's own filter.** Omada's controller offers a country filter for the
gateway on some firmware. It was not verified here. It is not under version
control, nothing here can check it and it would refuse the same travellers. If
used, it is a layer in front of this one and not a substitute.

The list is IP geolocation by DB-IP (<https://db-ip.com>), used under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).

## security.txt

`https://www.${DOMAIN}/.well-known/security.txt` answers with an
[RFC 9116](https://www.rfc-editor.org/rfc/rfc9116) file: where to report a
vulnerability, and until when that holds. The router takes the same path on
`${DOMAIN}` itself, but nothing gives that name an address: the private zone
is AdGuard's `*.<domain>` rewrite, which does not match the apex, and the
public zone has no address records. So from the LAN and from a peer, `www` is
where it answers.

```
Contact: ${SECURITY_CONTACT}
Expires: ${SECURITY_EXPIRES}
Preferred-Languages: en
```

Both values live in `.env`, not in the repository, and `config-render` renders
the file from `config/templates/security-txt/` into
`config/rendered/security-txt/`. `security-txt` serves that directory with
busybox's `httpd`, run as `nobody` on a read-only root with no capabilities and
no port of its own. It serves the file as `text/plain; charset=utf-8`, which the
RFC requires. It reads the file at each request, so a changed value is served as
soon as `make reload` has rendered it, with nothing restarted. A mount of the
file alone would have kept the old one, since the render replaces it by
renaming. Its router sits on `chain-internal`, as the site at `www.${DOMAIN}`
does, and takes that one path on those two names and nothing else.

**The apex and `www` alone**, because they are where a reader asks, and because
a path on every host would also answer on the admin routes' hosts from a looser
chain, an exemption `make validate` refuses (docs/decisions.md, security.txt on
`${DOMAIN}` and `www.${DOMAIN}` alone): only Authentik's own outpost prefix
answers every host. The apex answers only once something gives it an address, a
rewrite of `<domain>` itself beside the wildcard. None is set here, since the
standby seeds and checks the wildcard alone.

**No `Canonical`, and no signature.** RFC 9116 tells a reader to distrust a
file fetched from anywhere its `Canonical` lines do not name, so naming this
host would spoil the copy that matters most (below). A signature needs an
OpenPGP key this repository does not hold. Either can be added to the
template when there is a published location to name and a key to sign with.

**Expires is the maintenance.** A reader takes the file as stale once it
passes, which is the RFC's guard against a contact nobody reads any more, and
it advises a date under a year ahead. `make validate` fails one already
passed and notes one inside 30 days or beyond a year. `make smoke`, daily,
fails one inside 14 days, so the renewal reaches `ALERT_URL` while there is
time. Renewing is a new date in `SECURITY_EXPIRES` and `make reload`.

**A contact that receives mail.** A `mailto:` contact is only as good as the
mailbox behind it, and one at a domain with no MX record bounces every report.
With the email aliases on and the contact at `EMAIL_ALIAS_DOMAIN`, `make email`
gives it a rule of its own that forwards to `EMAIL_FORWARD_TO`, and
`make alias-burn` refuses to burn it. `make smoke` fails it burnt, or missing
while no catch-all forwards its mail
([01-install.md](01-install.md#email-aliases)).

**Who can read it.** Like every route here, the LAN and the peers: nothing on
this gateway is public, so as deployed the file reaches no outside reader.
The RFC's audience is outside, so publish the same text where the domain is
public:

- **A public site of the domain's own**, wherever it is hosted: the file at
  `/.well-known/security.txt` there, copied from
  `config/rendered/security-txt/security.txt`. `make smoke` checks the copy
  here, not that one.
- **Cloudflare, which already holds the public zone.** Its Security Center can
  serve a `security.txt` for a zone itself, set in the dashboard or through
  its API, with these fields. It can answer only a request that reaches
  Cloudflare, so only on a proxied hostname, never `WG_HOST`, which must stay
  DNS-only. That would be the zone's first proxied record, a choice of its
  own. Not verified here: Cloudflare's documentation could not be reached from
  where this was written.

`make validate` checks the file as rendered, the contact's form and the date. It
checks that the router takes `/.well-known/security.txt` on both names from a
LAN address, and no other path on `www`. It also checks that `config-render`
renders the tree, read-only, into the directory the server mounts. `make smoke`
asks the server itself and fails a file that differs from the render, one that
no longer carries `.env`'s values, the wrong media type and an expiry inside 14
days. Uptime Kuma's "security.txt" monitor asks it every two minutes.

## A second factor for every login

Authentik's default authentication flow runs an MFA stage that, as shipped,
waves through any account that has no device: the second factor is optional per
user, and an account created without one never meets it.
`config/static/authentik/blueprints/require-mfa.yaml` changes that one stage.
Mounted into the worker at `/blueprints/custom`, it sets
`default-authentication-mfa-validation` to **force enrolment**: an account with
no device must set one up, as a **Passkey** or an **Authenticator app**, before
its login completes. Every login after presents one. Recovery codes count as a
device, and are added from each user's own settings.

It reaches everything that signs in through Authentik. That is forward auth on
`chain-admin`, `chain-authenticated`, `chain-household` and `chain-personal` and
their variants, then the OpenID clients (Jellyfin's SSO plugin, Homarr, qui,
Aurral, Audiobookshelf and the personal VM's apps but openNutrition). It also
reaches the invitation flow, which runs the same stage before a new account's
first session begins. It does not reach a phone that sends Dawarich where it is,
whose key was shown to someone who had signed in (docs/04-services.md, The one
API that passes the sign-in).

The stage only asks where it runs, so the check reads that too: the brand
answering for `auth.${DOMAIN}` must sign people in through
`default-authentication-flow`, which must run the stage before it logs anyone
in, and every policy on that flow or its stages must be the one Authentik's
own blueprint binds there, code and all. A binding deleted, a policy edited to
`return False` or the brand pointed at another flow each left every login
without a second factor while the old check passed. Each is now named, and an
apply restores all but an added policy, which is removed by hand.

### A forgotten password, by email

While `EMAIL_SEND_FROM` is set, the sign-in page offers **Forgot username or
password?**, and `recovery.yaml` declares the flow it leads to
(docs/01-install.md, Password recovery by email). The link Authentik mails
replaces the password and nothing else, so it is held to the rest:

- **The second factor still decides.** After the link, the flow asks for a
  passkey, the authenticator app or a recovery code the account already has,
  every time. An account with none is turned away, never asked to enrol one,
  since the mailbox would then be all an intruder needed.
- **It signs nobody in.** The member then signs in as on any day, through the
  page's reputation check and its second factor. A deactivated account stays
  deactivated, where Authentik's email stage would otherwise activate it.
- **It tells no one which names have accounts.** A name that matches no one is
  answered as one that does, and no mail is sent.
- **It cannot be used to flood an inbox.** Three mails an hour for one address,
  where upstream allows five in five minutes.
- **The link is spent once, and only by a person.** It lasts 30 minutes and
  opens on the LAN or over WireGuard alone. It opens on a page that asks to
  continue, and only continuing spends it, so a mail scanner that opens links
  spends nothing.
- **The new password meets the same policy** as joining and a change from a
  member's own settings: strength, and no breach Have I Been Pwned knows.

It applies to every account with a second factor, akadmin among them, whose
address is `ACME_EMAIL`. Cloudflare keeps no copy of the messages:
`make email` turns its activity log's copies off, and `make smoke` fails them
on. The token Authentik's worker holds can send mail and do nothing else
(docs/secrets.md).

### Passkeys

A passkey is a WebAuthn credential kept on a phone, a computer or a security
key, unlocked by its PIN or biometric.

**Offered by default, so no one goes looking in their settings.** At enrolment
the second-factor stage offers **Passkey** first, then **Authenticator app**:
stages of the gateway's own, `gateway-passkey-setup`, which asks the device for
a passkey it keeps and for its PIN or biometric, and `gateway-app-setup`, a
six-digit TOTP. Upstream's own setup stages keep their names for each user's
settings: renamed, upstream's blueprints put the names back at a start
(docs/records.md, under Passkeys).

After any sign-in by password and code, an account with no passkey is asked
**Sign in with a passkey next time?** It has three answers. **Yes, set one up
now** runs the passkey's setup there and then. **Not now, ask me next time**
asks again at the next sign-in. **No, and do not ask again** is kept in the
account's attributes as `gateway_passkey_offer`. The question never follows a
passkey sign-in, and an account with a passkey is never asked. A user who said
no can still add one from their settings, and an administrator clears the
attribute to have them asked again. Three stages on the brand's sign-in flow do
this, after the second factor and before the login. Each runs only where its
policy passes at that point in the flow. `scripts/authentik-blueprints.sh`
compares the stages and their policies, and checks that each is judged in the
flow, never when the plan is made. It fails a setup stage that asks for less.
The sandbox ran it with a software authenticator, nineteen expectations and four
planted faults (docs/records.md, under Passkeys).

Enrolled, a passkey can also sign in alone: the sign-in page offers the
browser's saved passkeys in its username field's autofill. The browser asks for
the PIN, face or fingerprint, and the account is signed in with no password and
no second prompt. Upstream's default flow skips both after a passkey, and that
counts as two factors only because the device proved its user as well as itself,
so `require-mfa.yaml` gives the page a stage of its own,
`gateway-passkey-sign-in`, that refuses an assertion without user verification.
`scripts/authentik-blueprints.sh` holds it there, whatever the blueprints say.
It fails a page that takes passkeys through any other stage or without user
verification, and one that links a passwordless flow no blueprint declares. In
the sandbox, with a software authenticator, a passkey enrolled at the
second-factor stage signed in alone with user verification and was refused
without it, "Assertion failed" (docs/records.md, under Passkeys). A passkey
without discoverable storage, or a security key with no PIN, still serves as the
second factor after a password.

Two consequences to plan for:

- **The worker applies the blueprint when its file changes, not otherwise.**
  An edit to the stage in the admin UI stands until then. `make smoke` reads
  the live stage every day, and `make reload`, or
  `./scripts/authentik-blueprints.sh` alone, applies it again.
- **A lost device locks its owner out, the administrator included.** Keep
  recovery codes, and know the way back in that bypasses every flow:
  `../tools/stack.sh . exec authentik-worker ak create_recovery_key 15 akadmin`
  prints a login link valid for 15 minutes (the number is minutes). Once
  `akadmin` is deactivated, name your own administrator instead: a deactivated
  account cannot sign in. Jellyfin keeps one local administrator of its own for
  the same reason (the media VM's docs/04-security.md).

The media VM's LDAP outpost, whose binds could not enrol a device, is
retired: Jellyfin signs in through its SSO plugin, and devices by Quick
Connect. What an install made for it in Authentik is deleted by hand
(docs/01-install.md, Post-install, step 4).

### Authentik's look

Authentik wears PurpleCoral in its own brand's place. `look.yaml` gives the
default brand, the one that answers for `auth.<domain>`, the household's name,
logo, icon and reef, the user interface's settings and `look.css`. It gives the
sign-in flow the heading "Sign in" where upstream's blueprint names Authentik,
and the signing-out flow "Signing out" where upstream's trails an ellipsis. It
also gives each flow the household meets a reef of its own. The logo is drawn in
the page's theme, ink on light and lavender on dark, and the icon is the one the
status page wears. Every page a flow draws, the sign-in and join pages, the
second factor and the rest, sets a translucent, blurred card over its reef,
PurpleCoral's corals at several depths on a field of navy or lavender, ringed by
a turning iris, its fields in wells, its buttons glass pills and its title inked
in the palette, light or dark as each visitor's system asks. Authentik's credit
under the card is hidden. The user interface's library sets each application on
a glass tile over a reef of its own, its icon inked in the mark's colours, two
groups across where the screen allows, and its settings sit on glass cards, with
the palette's violet where Authentik's blue would be. The drawer of API requests
and editing an application from the library are switched off, since
`access.yaml` declares every application.

**A reef for each page.** Every reef is drawn from the mark, in 16 to 19 kB of
vector. The sign-in keeps the brand's swaying reef, which a flow `look.yaml`
does not name wears too. A member joining sees a young coral with bubbles rising
from it, and one returning by Apple, Google or GitHub a low sun across a ridge
of corals. Setting a second factor or a password, two tall corals stand guard
over six lights, as the six figures of a code. Opening an application, currents
run onward past leaning corals. Signing out, the reef lies small and far below.
The library has a reef garden, its corals kept to the corners under the tiles,
and the settings a tide pool. Each flow the household meets names its reef in
`look.yaml`, the sign-in too, rather than leaving it to the brand. The challenge
a flow's page fetches names Authentik's photograph of 1 MB for a flow that names
none (`Flow.background_url` in `flows/models.py`, asked without a request), and
the page puts that in the reef's place whenever its theme changes while it is
open, as when the system turns dark at dusk (`FlowExecutor.ts`). `look.css`
draws the reef from the page's root, which the page's head sets and that change
leaves alone, so a flow added later without one keeps the brand's. The user
interface takes one background for every page it shows, so its setting names
both of its reefs, and `look.css` gives the settings page the tide pool.

**Served by Authentik itself.** The logo, icon and reefs are files in
`config/static/authentik/brand`, which `stacks/identity.yaml` mounts read-only
into the server at `web/dist/assets/purplecoral`, so `look.yaml` names each by
its address under `/static/dist/`. The pages' content security policy takes
images from Authentik and `data:` alone (Hardening, below), and Authentik's file
fields take no `data:` address, so the files must be Authentik's own. Authentik
serves them with no stated lifetime and with a validator, so a browser asks
again once its own estimate of their freshness runs out, and a changed file
needs neither a new name nor a restart. A flow's page names its background in
its head as the address stands, unlike the logo, so each reef is one file for
both themes. `make validate` refuses a file there that `look.yaml` does not
name, a reef it names that the directory does not hold, an SVG holding anything
but shapes, gradients and blurs, since a script in one opened at its own
address would run as Authentik, and an icon other than the status page's.
`make smoke` fetches each file from the server as a browser would and compares
it with the tree, since without the mount every page shows a broken logo and
no reef while the brand's fields read as declared.

**Held to the files.** The worker applies `look.yaml` again only when it
changes, and upstream's blueprints give the two flows their old headings back
whenever they are applied. The signing-out flow's comes back on an upgrade that
changes its blueprint. The sign-in flow's comes back on such an upgrade and each
time `require-mfa.yaml` is applied, since that applies upstream's first. Because
`enrollment.yaml` and `sources.yaml` both apply `require-mfa.yaml`, it comes
back when either is applied too. So `authentik-blueprints.sh` compares the
brand's name, files, settings and styles, the styles by SHA-256, the sign-in
flow's heading and layout, the signing-out flow's heading and each flow's reef
with the files. It applies `look.yaml` when any differ, and after any of those
three whenever it applies one. It first waits until every apply the worker began
itself has ended, as the worker begins one for each blueprint changed on disk.
Run beside each other, those can put the sign-in's heading back after
`look.yaml`, or fail `look.yaml` on a deadlock in Postgres, and a comparison
made sooner misses both (docs/records.md, under PurpleCoral's look). A change
made in Authentik's admin interface, or to `look.css` alone, is put right at
`make reload`, and `make smoke` reports it until then.

**Scoped to a flow's pages and the user interface.** Authentik gives a brand's
styles to every page it draws, the admin interface too: in the page's head, and
again in every component's shadow root (`web/src/elements/Base.ts`). So every
rule names a flow's own elements or the user interface's, those that set the
palette's custom properties aside. A flow's are reached by the flow executor's
shadow root, the stage it draws or the form a second factor's stage draws inside
it. The user interface's are reached by its root element or a shadow root no
other interface draws. A flow card's title, which the user settings share, is
restyled only through properties a flow's stage sets. `make validate` fails a
rule that does none of these. Signed in, with the styles and without them, the
admin interface's flows, applications, brands, system settings and a user's
consents drew the same pixel for pixel, light and dark. Its overview, its list
of users, a user's own page and that user's sessions differed only in live
times, events and counts (docs/records.md, under PurpleCoral's look).

**PatternFly's blue, in the palette's violet.** PatternFly takes its blue from
colours a page's root declares and every component inherits, so the flow
executor and the user interface's root element declare the palette's in their
place, the dark theme's lighter accents too. On a flow's page that colours the
spinner that turns while the page loads, the one its HTML holds until the
scripts arrive and the executor's own, which no other rule reaches.
`make validate` fails `look.css` without the flow executor's or the user
interface's primary colour, light or dark.

**The second factor's forms.** The second factor's stage draws the form for the
device chosen as an element of its own inside the stage,
`ak-stage-authenticator-validate-code` for a code from an app or a recovery code
and `ak-stage-authenticator-validate-webauthn` for a passkey
(`web/src/flow/stages/authenticator_validate`), and neither carries the stage's
part. Rules scoped to the stage alone left both in Authentik's own drawing on
the glass card, white fields and square blue buttons. So each rule for the
stage's fields, labels, buttons, links and forms names the two forms beside it.
`make validate` reads every blueprint for the factors a second factor's stage
offers. It fails a rule for the stage that leaves out one's form, and a factor
whose form it does not know. Duo, offered, would fail it until `look.css`
dressed `ak-stage-authenticator-validate-duo` too (docs/records.md, under
PurpleCoral's look).

**Nothing more to fetch, nothing to break.** The head's copy is escaped as a
script's JSON is (`brands/utils.py`), which breaks a rule holding an angle
bracket or an ampersand, so `make validate` fails one anywhere in the file,
comments too. It also fails an address, by `url()`, `image()`, `image-set()`,
`src()` or `@import` in any case. So does a backslash escape outside a string,
which could spell one. Only the logo's own two files may be named, by `url()`
exactly as `look.yaml` names the logo, and each theme's `--lg-logo` must name
that theme's, which its pages fetch already. So the styles ask the browser for
nothing beyond the brand's own files. A session opened by a recovery link is
drawn without the styles (`recovery/views.py`), so a broken rule cannot keep an
administrator from the page that would mend it. A `look.css` the worker cannot
read fails the apply, which the `authentik` step reports. The pages keep the
styles they had.

**The name beyond the pages.** The brand's title is also the issuer an
authenticator app shows beside a code and the name a passkey is saved under.
Each set up before the brand was named PurpleCoral keeps the name it was saved
with, and still works. A password reset, the one mail Authentik sends here, says
authentik where the pages say PurpleCoral, with Authentik's logo above it: both
are in its templates (`stages/email/templates/email/`), which no brand setting
reaches.

A browser asking for less transparency gets opaque cards. One asking for more
contrast gets firmer edges and plain titles and icons, and one asking for less
motion a still reef. In forced colours, as Windows's contrast themes draw, the
system drops every shadow, and every edge here is one. So the cards, fields,
tiles and the settings' cards take a border in the system's colour on its
ground, without the glass. Focus takes the system's outline, and the library's
names lose the ring Authentik draws in each tile's colour, which the system
would paint in the name's own and smear. Each was drawn in Chromium, forced
colours in its white and its black contrast themes (docs/records.md, under
PurpleCoral's look). Firefox before 128 cannot animate the iris, which stands
still there, and a browser without `:has()` keeps Authentik's own drawing of the
reef behind the card, still and without the glow.

**What a screen reader and the keyboard meet.** Authentik names the flow card's
logo "authentik Logo" for a screen reader, in text no brand setting reaches
(`FlowExecutor.ts`). `look.css` draws the logo again from its theme's file,
which the page has fetched already, and gives it the brand's title as its
alternative text, as CSS's `content` can for an image it replaces. It draws the
same pixel for pixel, light or dark, wide or phone-sized. A screen reader reads
PurpleCoral, as it does the user interface's logo. A browser that cannot replace
an image so keeps Authentik's name. The flow inspector's drawer stays in the
page while closed, with no width until the inspector first opens and slid out of
sight once it closes. Chromium stopped the keyboard there, unseen and unnamed:
on the empty panel, which it treats as a box that scrolls, and later on the
inspector's close button. `look.css` hides the panel while the drawer is closed,
so the keyboard passes it and the accessibility tree leaves it out, and the
inspector opens as before. Three fields Authentik adds to the sign-in for
password managers, in a form of their own far off the page, stay as it builds
them. Tab reaches the first, which sends focus back to the name field, and
hidden from the keyboard they would be hidden from the managers that fill them
(docs/gaps.md, item 51, and docs/records.md, under PurpleCoral's look).

### Hardening, by Authentik's own guide

Authentik's security hardening guide lists what an install should change from
its defaults. The gateway takes what fits a household that signs in from its own
devices, and `make validate` fails a change that undoes any of it. Each was run
from empty on the pinned image (docs/records.md, under Hardened by Authentik's
own guide).

**A device whose sign-ins keep failing is turned away.** Authentik scores each
name a device gives: -1 for a wrong password, and -2 for a wrong code or for a
name that matches no one. A sign-in that succeeds clears that name's failures on
the device and no other's. When a device's scores sum to -5, as five wrong
passwords make them, the sign-in page answers that device **Too many sign-ins
from this device have failed. It can try again within the hour.** before it asks
for a name: its first stage, `gateway-sign-in-turned-away`, runs only where the
reputation policy `gateway-sign-in-reputation` passes (`require-mfa.yaml`). The
policy judges the address alone, since a guesser who typed a member's name would
otherwise turn that member away on every device. Authentik keeps one plan of the
sign-in for every visitor not yet signed in (`flows/planner.py`), so the stage
is judged as each device reaches it, never in the plan, where it would turn away
all of them or none. A sign-in already at its password page ends there with the
fifth failure, or with its own next one, so a script that opens many pages first
has one password judged on each, and still meets the second factor.
`authentik-blueprints.sh` keeps every score between -1000 and 0, two of
Authentik's own settings, whose defaults let a device guess on after one early
failure or one good sign-in (docs/decisions.md, Five failed sign-ins within the
hour turn a device away). A name's score on a device lasts an hour from its
first failure or sign-in there, where Authentik keeps it a day
(`AUTHENTIK_REPUTATION__EXPIRY` in `stacks/identity.yaml`), so a member's own
mistyping costs an hour at most. Each LAN device and WireGuard peer keeps an
address of its own as far as Authentik is concerned, since only Traefik may name
the client (`AUTHENTIK_LISTEN__TRUSTED_PROXY_CIDRS`). An administrator lets a
device back in sooner by deleting its address's scores, under **Customization >
Reputation scores** in Authentik's admin interface.

**The sign-in page tells no one which names have accounts.** Upstream's page
shows the account a name matched, its username and avatar, beside the password,
and repeats what was typed for a name it did not match. Here it repeats what was
typed for every name, never an account's own. A name that matches no one goes on
to a password like any other, which then fails as a wrong one does.
`require-mfa.yaml` and `sources.yaml` both declare the stage, so both say so.
`authentik-blueprints.sh` refuses to run while the two differ. The page still
takes an email address or a username, as members have signed in by both, and the
turning away above bounds how many guesses either lets a device make.

**A password found in a breach is refused.** Every password a member chooses, at
joining or at a change, is held to `default-password-change-password-policy`,
which also asks Have I Been Pwned (`enrollment.yaml`). Authentik sends the first
five hex digits of the password's SHA-1 to `api.pwnedpasswords.com` and compares
the rest itself, so the password never leaves the Pi. One found there is refused
with **Password exists on N online lists.** When the service cannot be reached,
the check fails, and so does the password. A join through Apple, Google or
GitHub sets no password and is unaffected. The guide asks fifteen characters
where the second factor is optional, and eight where it is not, which it never
is here, so upstream's eight stand, with its strength check.

**gateway-admins hear of trouble.** `alerts.yaml` puts in front of every member
of `gateway-admins`, in the bell on Authentik's pages, a failed sign-in, a
suspicious request such as a revoked token used again, a configuration error or
warning and an expression that raised in a policy or a property mapping.
Upstream's own rules for errors name their group by `group`, a field Authentik
has since renamed `destination_group`, so they tell no one (observed at
2026.11.0). Nothing is mailed: Cloudflare's relay is for password resets alone,
and the names and addresses these carry are no business of its, nor of
`ALERT_URL`'s service.

**No administrator acts as another member.** Impersonation is off, and would ask
a reason were it turned back on. These are Authentik's own settings, under
**System**, **Settings**, which no blueprint can reach. So
`authentik-blueprints.sh` sets them itself, and `make smoke` reports a change.

**Avatars are drawn from initials.** Upstream asks Gravatar first: the server
sends Gravatar a SHA-256 of each member's address and points the browser at
Gravatar's picture where one exists (`lib/avatars.py`), so Gravatar learns which
addresses the household's Authentik holds. Here each avatar is the member's
initials, an image made on the Pi. It is another of Authentik's own settings,
which `authentik-blueprints.sh` sets beside impersonation (docs/records.md,
under Hardened by Authentik's own guide). `make smoke` reports a change.

**What runs code inside Authentik is changed on disk alone.** That is expression
policies, property mappings, permission checks, prompts (whose values can be
expressions), blueprints (whose apply can make any of these), CAPTCHA stages
(which name a script for the sign-in page) and redirect stages (whose target can
be a script's address). Traefik answers every write to their part of Authentik's
API with 418 before Authentik sees it, from a superuser too (`authentik-refused`
in `config/templates/traefik/dynamic/authentik.yaml.tmpl`). It reads the path as
Authentik will: Traefik routes an encoded slash still encoded, and Django
decodes it into a slash, so the rule takes one wherever a slash can stand
(docs/records.md, under Hardened by Authentik's own guide). Reads stay, so the
admin interface lists them as before. Its forms for them fail, as do its
**Apply** and **Import** for blueprints. Change the file under
`config/static/authentik/blueprints` and run `make reload`, which applies
through `ak shell` in the worker, never the API. A stolen administrator's
session cannot make Authentik run code of its own, or put a script on the
sign-in page that runs by itself.

**Two settings that would undo that are held.** Under **System**, **Settings**,
the flag that lets permission checks run stays off and the footer carries no
link, since a link there may be a script's address, run by whoever follows it.
The form stays open to an administrator, for the settings beside them, so
`authentik-blueprints.sh` puts both back at every `make reload`. `make smoke`
names either, any permission check stored all the same and any flow that runs a
redirect stage, as nothing here makes one.

**A content security policy on Authentik's pages.** Authentik sets none on its
own pages and leaves one to the proxy. `authentik-csp`, on `chain-identity`, is
the guide's minimum, narrowed. Frames come from nowhere, where the guide allows
the page's own, since `security-headers` sends `X-Frame-Options: DENY` there and
nothing here frames them. Connections go to Authentik alone, its WebSocket
named. Images come from Authentik and `data:` alone, where the guide allows any
HTTPS host, since an image's address carries whatever an injected page puts in
it, so an application's icon must be uploaded, not linked (docs/decisions.md,
Authentik's pages carry a content security policy). Script comes from Authentik
and from the one file of Apple's that its sign-in loads. Inline script stays,
which Authentik's pages need, so the policy bounds what an injected page could
load and send, not whether it runs.

Script built from a string stays out everywhere, as in the guide. The admin
interface's documentation panels, the Applications page's guide beside the
list, a user's or a group's notes, a blueprint's description and a provider's
instructions, are drawn by a Markdown parser that runs none of their text as
script (`ak-mdx`). The admin interface's page, `/if/admin/`, has a route of its
own, `authentik-admin` on `chain-identity-admin`, and a policy of its own,
`authentik-csp-admin`: `authentik-csp` less Apple's file, which no admin page
loads. A browser holds a page to the policy its own response carried, whatever
its later requests bring back, so the page's route alone needs it, and the API,
the static files, the sign-in, every other flow and the user interface keep
`authentik-csp`.

Authentik's uploads keep the stricter policy Authentik gives them, a sandbox
with no script at all, through a route of their own (`authentik-files`), since
Traefik sets its header over any Authentik sent. In Chromium a member signed in
from name to library, and every page drew with nothing refused, the admin and
user interfaces included (docs/records.md, under Hardened by Authentik's own
guide and PurpleCoral's look).

**Not taken, and why.**

- A CAPTCHA, alone or on reputation: it would put Google's or Cloudflare's
  script on the sign-in page and send them every visitor. The turning away does
  reputation's work without one.
- A GeoIP policy, or a session bound to its network or place: nothing outside
  the LAN and WireGuard reaches the page. Authentik has no GeoIP or ASN database
  here, and a phone moving between Wi-Fi and WireGuard changes address
  mid-session.
- The second factor narrowed to WebAuthn, or to WebAuthn that verifies its user:
  the authenticator app stays for members without a passkey, which every sign-in
  by password offers them, and a security key without a PIN still serves after a
  password. A passkey that signs in alone must verify its user (Passkeys,
  above).
- Device type restrictions: the household's phones and computers are of many
  makes.
- **Terminate other sessions**: a member signing in on the television would sign
  out their phone.
- **Remember device**, a cookie the login stage sets for 30 days: it signs no
  one in, and Authentik reads it only to mark a sign-in from a known device in
  its log (`stages/user_login/stage.py`).
- Roles in place of superuser membership: each administrator runs the whole
  gateway. `make smoke` names any account that can sign in as a superuser
  outside `gateway-admins` (docs/01-install.md), and any role someone holds.
- Rules on `model_created`, `model_updated` and `model_deleted`: every apply of
  the blueprints writes models, and their alerts would bury the rest.
- Event retention and GDPR deletion keep Authentik's defaults: events are kept a
  year, and a member's go with the member.
- TLS to PostgreSQL: the database is on `gw_identity`, an internal bridge that
  Authentik's containers alone share, so its traffic never leaves the Pi.
- The embedded outpost stays on: forward auth runs on it.
- Tokens and app passwords, which skip the second factor, are named rather than
  refused (below). No blueprint makes one, and forward auth never sends the
  outpost an `Authorization` header (docs/decisions.md, The outpost is never
  sent `Authorization`).

In place before the guide was read: the secret key from a file, the trusted
proxies narrowed to Traefik, the log at `info` and error reporting off. The
other two calls Authentik makes to its maker are off as well, a daily check for
a new version and a page view with a hash of the install's ID at each start of
the server. `make validate` fails a stack that turns any of the three back on.
`security-headers` already sent HSTS, a referrer policy and `nosniff`.

**`make smoke` names each token or app password that is a superuser's or never
expires.** A working gateway holds one token, the embedded outpost's own, which
Authentik manages. Any other was made by someone, under **Directory > Tokens and
App passwords** in the admin interface or in a member's own settings. Delete one
no one can account for there, and make any that must stay again for an account
that is no superuser, with an expiry.

## Who reaches what

Forward auth answers two questions, and Authentik holds both answers. Which
provider a request belongs to is decided by its host: each route that carries
forward auth has a provider of its own, in *forward auth (single application)*
mode, so each session cookie is the host's alone and never reaches another name
in `${DOMAIN}`, the DMZ's `www` included. Who that provider admits is decided by
its application's bindings, and an application with none admits anyone who can
sign in. That is the hole an invitation would open on its own. A household
member signed in for Jellyfin is inside `admin-only`'s range too whenever they
are at home inside `${ADMIN_SUBNET}` or on a peer inside `WG_ADMIN_SUBNET`. They
would then reach Sonarr, Proxmox and Dozzle.

```mermaid
flowchart LR
  REQ(["a request to a route<br/>with forward auth"]) --> P{"does the embedded outpost<br/>have a provider for its host?"}
  P -->|"no"| NF(["404"])
  P -->|"yes"| S{"a session<br/>for this host?"}
  S -->|"no"| IN["sign in at auth.${DOMAIN}:<br/>password, then a second factor"] --> B
  S -->|"yes"| B{"the application's bindings"}
  B -->|"gateway-admins or personal,<br/>and a member"| OK(["the route"])
  B -->|"gateway-admins or personal,<br/>and not a member"| NO(["access denied"])
  B -->|"none: api.${DOMAIN}, mediahub.${DOMAIN}<br/>and the apps VM's seven hosts"| ANY(["anyone who signed in"])

  INV(["make invite"]) --> FLOW["household-enrollment:<br/>a password, or Apple, Google or GitHub,<br/>then the invitation taken,<br/>the account, a second factor"] --> JU["the groups the link names:<br/>jellyfin-users by default"] --> JF(["Jellyfin, api.${DOMAIN}, mediahub.${DOMAIN}<br/>and the apps VM's hosts"])
  HAND(["an administrator, by hand:<br/>Directory, Groups"]) --> PER["personal"] --> PERA(["the personal VM's hosts<br/>and its OpenID clients"])
```

`config/static/authentik/blueprints/access.yaml` therefore binds every
`chain-admin` application to `gateway-admins` and every `chain-personal`
application to `personal`. It leaves unbound only those whose chains,
`chain-authenticated` and `chain-household`, mean anyone who can sign in:
`api.${DOMAIN}`, `mediahub.${DOMAIN}` (where Homarr's own sign-in then decides
who gets a board) and the apps VM's `search`, `pdf`, `tools`, `chef`, `paste`,
`convert` and `watch`. `personal` is the couple, given by hand under Directory,
Groups, never by an invitation. It holds no administrator unless one is added
the same way: administering the network is no reason to read the budget. The
personal VM's OpenID clients admit `personal` alone as well, so either gate
holds should the other be loosened.

`make validate` fails a `chain-admin` router whose application admits anyone
else, a `chain-personal` or `chain-personal-map` router whose application admits
anything but `personal`, a router on another chain but `chain-admin` that
forwards to `${VM_PERSONAL_HOST}`, but the three it holds to what they are for
(AGENTS.md invariant 14), a router with forward auth and no provider (which
answers 404 rather than opening, observed) and a provider with no router. It
also fails a route on a looser chain that shares a host with a `chain-admin`
route, since both share that host's provider and bindings. The one route exempt
is `authentik-outpost`, which answers `/outpost.goauthentik.io/` on every host
on `chain-identity`, so to the whole LAN. It carries no forward auth and needs
no binding. There a forward-auth provider answers its sign-in, callback and
sign-out endpoints, leaving the forward-auth ones to the host's own router. It
answers 404 for anything else and passes nothing on to the application
(`src/outpost/proxy/application/mod.rs` at the pinned release). A session it
issues is used only through the host's own route, behind `admin-only`.

`make validate` also fails a household group placed under `gateway-admins`: a
group binding admits the members of every group below the bound one, and with
`jellyfin-users` under `gateway-admins` a `jellyfin-users` member was admitted
to Proxmox, Sonarr and Dozzle (observed). For the same reason it fails
`personal` under any group and any group under `personal`. It also fails a group
an invitation may put people in that is `gateway-admins`, `jellyfin-admins` or
`personal`, or sits beneath one of them or beneath a superuser group, which the
flow refuses as well (below). `make smoke` compares Authentik's live bindings
and group parents with the files, so a binding or a parent added in the UI is
named. An apply adds them and never removes one, so such a binding or parent is
removed by hand.

Every provider also has `intercept_header_auth` off, as upstream advises where
the application reads `Authorization` itself, which the \*arrs' and Proxmox's
own logins do. That setting does not decide who signs in. The outpost takes an
`Authorization` header as credentials either way, and a Basic app password there
signs in with no second factor (`src/outpost/proxy/auth.rs` at the pinned
release, observed with the setting off). So Traefik never sends the outpost one.
The `authentik` middleware passes it the session cookie, `User-Agent` and
Traefik's own `X-Forwarded-*` headers alone, and the outpost's router leaves the
forward-auth endpoints under `/outpost.goauthentik.io/auth/` to each host's own
router, where a client's header would otherwise reach them directly. The
application still receives the header. `make validate` fails either undone. And
every provider states no unauthenticated paths, no cookie domain and no sign-in
flow of its own: a path in `skip_path_regex` is answered with no session at all,
a cookie domain hands one host's session to every name under it, and a
provider's own flow replaces the brand's. `make smoke` fails any of the three,
whoever set it.

That compares settings. `make smoke` also asks the outpost itself, at
`authentik-server:9000` with the forwarded headers the `authentik` middleware
sends, for every forward-auth host the blueprints declare: with no session, with
the session cookie it issued but its signature altered and with that cookie as
issued, whose session never signed in. Each must be sent to sign in at
`auth.${DOMAIN}`, and each answer carries the session cookie again. The altered
one must come back with a new session id, since the outpost keeps an id only
when the cookie's signature verifies. The issued one must come back with its own
id, without which the first proves nothing. A 200 is a route open to anyone who
reaches it, and a 404 a host the outpost has no provider for. Both fail. It asks
the outpost rather than the route because from the Pi a request through Traefik
meets `lan-only` or `admin-only` first. `client-check.sh` sees the redirect
through Traefik from inside `${ADMIN_SUBNET}`. Run against the blueprints, the
check sent every forward-auth host to sign in all three ways (docs/records.md,
under From empty, and upgraded in place).

**Invitations are the only way in.** `make invite` creates a single-use,
expiring link to `household-enrollment`, a flow that refuses anyone without one.
A new account chooses its password under Authentik's password policy, or joins
by Apple, Google or GitHub where `.env` sets them up (below). It then enrols a
second factor and joins the groups the link names. That is `jellyfin-users`,
which Jellyfin and Homarr admit, unless `make invite` was given others. Like
every account, it also passes forward auth on `api.${DOMAIN}`,
`mediahub.${DOMAIN}` and the apps VM's seven hosts, which are bound to no group,
and `make invite` names them. A link names only groups the blueprints or an
administrator mark `gateway_invitable`, and never `gateway-admins`,
`jellyfin-admins`, `personal`, a superuser group or a group beneath any of them,
whatever its mark. One policy judges that, `household-enrollment-invited` in
`enrollment.yaml`. It runs when `make invite` makes the link, which it deletes
again if refused, as the link is opened and again as the account is about to be
written. A group unmarked or moved in between stops the join before anything is
written. So the account never joins `personal`, which the couple's apps admit
alone and an administrator gives by hand, and no link, leaked or forwarded,
reaches the finances or an administrator's rights. An invitation made in
Authentik's own pages names no group and gets `jellyfin-users`.

Its username is lower-case and unlike any other ignoring case, and Jellyfin
knows it as `sso-<username>`: the SSO plugin signs a name in as whichever
Jellyfin account bears it, ignoring case, so a bare name could land on another
member's account or on Jellyfin's local administrator. The flow refused a join
without an invitation, with an expired one and with one already used, Apple and
Google offered or not, and refused a weak password at the prompt
(docs/records.md, under Sign in with Apple, Google and GitHub).

The flow checks the invitation as it starts and takes it only once the person
has sent their details, just before the account is written, so opening the link
spends nothing: a preview that fetched it, even one that ran the page's script,
would leave it whole. A provider's round trip leaves the flow and starts it
again, and an invitation taken at the start would be gone by its return. No one
outside the house can resolve the link's name anyway.

**Sign in with Apple, Google or GitHub** is optional, each provider on while
`.env` holds all of its values (docs/01-install.md, Sign in with Apple, Google
or GitHub). It opens no other door. Joining by any of them still takes an
invitation: the provider's sign-in arrives as a new start of
`household-enrollment`, which the policy on the flow refuses without a valid
invitation, before anything is shown or written. `sources.yaml`'s mapping
carries the invitation through the round trip from the page the person left.
Once joined, an account is linked to the provider by the provider's own
identifier for the person (`user_matching_mode: identifier`), never by e-mail
address: matching by address would let whoever holds a member's address at the
provider, a recycled one among them, sign in as that member. GitHub's identifier
is the account's number, which never changes, not its login, which its holder
can change and another account can then take. A returning member's provider
sign-in runs `household-source-authentication`: the same second factor as every
sign-in, then the session. Opened directly, without a provider's sign-in behind
it, that flow refuses. `make smoke` names any stage or policy of it that differs
from `sources.yaml`. Authentik checks Google's and GitHub's answers by
exchanging their code for the person's profile, with GitHub's code bound by PKCE
to the sign-in that asked for it. It checks Apple's by the signature on its
identity token, against the keys it fetched from Apple when it saved the source.
GitHub's source also fetches GitHub Actions' published keys, which would let a
workflow's token stand for a member at any provider that names the source for
federation. None does, and `scripts/authentik-blueprints.sh`, which `make smoke`
runs, fails one that does. With stand-ins for Apple and Google, someone holding
a member's address at the provider, with no invitation and then with a spent
one, was refused and given no session (docs/records.md, under Sign in with
Apple, Google and GitHub).

## SSH on every host

Each host's `host` step sets up its SSH server through
`../tools/host-baseline.sh`, and each `make reload` holds it there. OpenSSH is
10.6 or later on every host, from Debian's backports, which the `packages` step
adds and pins to OpenSSH alone (`../tools/host-packages.txt`), for its
post-quantum host key
([../../docs/decisions.md](../../docs/decisions.md#openssh-from-debians-backports-pinned-to-it-alone-2026-12-07)).
A host without a server gets one, with the policy written before the package
is unpacked, so the server never runs on Debian's defaults. The policy,
`/etc/ssh/sshd_config.d/00-selfhost.conf`, first of the files sshd reads:

| Part | What it holds |
|---|---|
| Keys alone | no passwords, no keyboard-interactive logins and no root. It takes ML-DSA-44 with Ed25519, which is post-quantum, Ed25519 or ECDSA keys in a file or on a FIDO key and RSA keys of 3072 bits or more, read from `~/.ssh/authorized_keys` alone |
| Who | the groups `sudo` and `ssh-users` (`AllowGroups`). An account in neither is refused whatever key it holds. `renovate-status`, the dashboard's reader on Renovate's VM, is in `ssh-users` |
| Key exchange | post-quantum alone: ML-KEM with X25519 (OpenSSH's default since 10.0) and sntrup761 with X25519 (which OpenSSH 9.0 and PuTTY 0.78 speak). A session recorded today is not opened by a quantum computer later |
| Ciphers | AES-GCM alone, which the Terrapin attack (CVE-2023-48795) does not reach whatever the client. ChaCha20-Poly1305 is out, as clients before OpenSSH 9.6 lack the strict key exchange that guards it |
| Host keys | ML-DSA-44 with Ed25519 first, post-quantum, then Ed25519 and an RSA one of 3072 bits or more where the host has it already, which its clients may know it by. ECDSA is never offered. A host new to SSH has the first two alone, as Debian's package makes only the keys the policy names. Under OpenSSH before 10.6, which refuses the first by name, the policy leaves it out and `make smoke` fails until the `packages` step has run |
| Compression | none, whatever the client asks: OpenSSH 10.6 names a side channel through the compression one session's channels share |
| Forwarding | local alone: `ssh -L` and `ssh -J` work, the standby's AdGuard UI and the jump through the Pi among them. Remote forwarding (`ssh -R`), agent forwarding (`ssh -A`), X11, Unix sockets and tunnels are refused |
| Limits | three tries a connection, 30 seconds to log in, a client that stops answering dropped after six minutes and each login's key in the journal (`LogLevel VERBOSE`) |

A client older than OpenSSH 9.0 or PuTTY 0.78 is refused with
`no matching key exchange method found`. Windows 10's own OpenSSH, 8.1, is one:
install a newer OpenSSH for Windows, or use WSL's. A client of OpenSSH 10.6 or
later still asks for the Ed25519 host key before the post-quantum one, and
other clients know Ed25519 alone. To hold a client to a host's post-quantum
key:

1. Add the key `--keys` prints, below, to `known_hosts`. In the other order,
   ssh takes a host it knows by Ed25519 alone to have changed its key.
2. Under the host's `Host` line in `~/.ssh/config`, add
   `HostKeyAlgorithms ssh-mldsa44-ed25519`, with nothing before the name. A
   `^` only puts the key first, so the client still takes Ed25519 from a host
   that offers nothing else.

From the Pi, `make proxmox-host` does both for the Proxmox host
([08-proxmox.md](08-proxmox.md) §6). `ssh-keygen -t mldsa44-ed25519` makes a
post-quantum login key, which `ADMIN_SSH_KEYS` takes.

The step never locks its operator out. It writes the policy only while an
account that can sudo holds a key the policy takes, in an `authorized_keys` only
it can write, or while no SSH server runs, when there is no login to lock out.
With no key in `ADMIN_SSH_KEYS` and none in place, on a terminal, it asks for
one to paste. It adds that key to the account that ran it, never to `.env`. It
adds that account to `ssh-users` when it is in neither group. `sshd -t` must
take the result, or the earlier policy goes back. Run from an SSH session on a
terminal, a changed policy waits 120 seconds for a fresh login from another
terminal: anything but `y`, or a hang-up, puts the earlier policy back. The
session it runs in survives a reload whatever the policy says, so only a fresh
login proves the next.

`make smoke` reads `sshd -T`, the configuration in force, setting by setting
against the policy. It fails on any that differ, naming them and how to find
what set them. It also fails a server that is not running and a host nobody can
log in to. A masked `ssh.service` is a choice it notes and leaves off.
`../tools/host-baseline.sh <dir> --keys`, as any account, prints the host keys
as a computer's `known_hosts` takes them, so a first login need not take the
host on trust. The Proxmox host gets the same key exchange, ciphers and host
keys through `scripts/proxmox-host.sh` ([08-proxmox.md](08-proxmox.md) §6). A
LAN VM made by `scripts/proxmox-vm.sh` has OpenSSH at its floor and no password
logins from its first boot, before setup writes the policy. The script prints
its host keys too, read through the guest agent rather than over the network
([08-proxmox.md](08-proxmox.md) §10).

## The kernel on every host

The same `host` step writes the estate's kernel settings,
`../tools/kernel-hardening.conf`, as `/etc/sysctl.d/zz-selfhost-hardening.conf`
and applies them at once. A boot applies the file again, after every other by
its name. They hold to root what a compromised service's own account could
otherwise reach: kernel addresses and the kernel's log, ptrace of its
neighbours, BPF, perf events, kexec, userfaultfd and keystrokes pushed into a
terminal. They protect files and FIFOs in shared directories such as `/tmp`, and
take and send no ICMP redirect. Only errors and worse reach the host's console,
and the journal keeps every line (`journalctl -k`). Why each is set, and the
Kernel Self Protection Project's settings left out, is in
[../../docs/decisions.md](../../docs/decisions.md#the-kernel-hardened-on-every-host-2026-12-11).

`make smoke` reads each value back and fails one that differs. A setting the
kernel lacks, as Raspberry Pi's build may, is noted and passed over. A value
changed by hand, in the kernel or in the file, is put right by the next
`make reload`. One that another file would have the next boot set otherwise
fails too, naming the file to take the line out of. Once applied, the BPF and
kexec settings cannot be turned back until the next boot. The Proxmox host gets
the same file through `scripts/proxmox-host.sh`
([08-proxmox.md](08-proxmox.md) §6).

## Capabilities

Every container runs with `no-new-privileges`, and none holds `NET_RAW`, the
capability that crafts packets on every network a container shares. Podman's
default set leaves it out besides.

Every service drops every capability and adds back what a run of its start
showed it needs. Traefik and AdGuard Home keep `NET_BIND_SERVICE` alone.
Unbound keeps it with `SETGID` and `SETUID`, to become its own user. Authentik's
Postgres keeps the five its entrypoint uses to give the cluster to `postgres`,
and `config-render` keeps `DAC_OVERRIDE`, to write into the operator's checkout.
wg-easy keeps `NET_ADMIN` alone, for `wg0` in the host's namespace, as its hooks
run no iptables (docs/decisions.md, wg-easy drops every capability but
`NET_ADMIN`). CrowdSec and Vector run as root with none, and Authentik and Squid
run unprivileged. `make validate` holds each service to its set
(docs/decisions.md, Every service drops every capability). The runs are in
docs/records.md, under Capabilities at each root start.

Every service has a read-only root too, with a tmpfs where it writes, but
AdGuard Home, Unbound, CrowdSec, Squid, wg-easy and Authentik's three, which
have not been run on one. `make validate` fails any other with a writable root.

Raspberry Pi builds its kernels with AppArmor off, so no container here has an
AppArmor profile. On a kernel started with it on, each would run under Podman's
own, and the host step would turn off Debian's profile for crun, as on the
media VM (the estate's docs/decisions.md, Root's containers under Podman's
AppArmor profile alone).

Every container also has a PID limit of 2048, its processes and threads
together. A fork bomb or a thread leak in one stops there, rather than at the
Pi's own limit, where sshd, systemd and DNS could start nothing more.
`make validate` holds it on every service, and `gateway-health.timer` names any
container past `HEALTH_PIDS_PCT`, 75 per cent, of its limit (docs/decisions.md,
Every service has a PID limit of 2048).

## Authenticating services on the Proxmox host

Yes: forward auth works across machines, because it does not run where the
service runs. The route to the Proxmox host, `pve`, carries `chain-admin`
(`config/templates/traefik/dynamic/proxmox.yaml.tmpl`), so Traefik on the Pi
first admits the source only from `${ADMIN_SUBNET}` or `WG_ADMIN_SUBNET`. It
then asks Authentik locally and proxies onward on any 2xx answer
(`pkg/middlewares/auth/forward.go` at the pinned release). The outpost sends
one, a bare 200, only for a request carrying a valid session for that host's
provider, and `access.yaml` lets only `gateway-admins` obtain one for that
application. Anything else gets a redirect to sign in, a 401 or an error. The
same holds on every VM's routes, with the chain and the binding each VM's routes
take. An \*arr UI on `chain-admin` is protected identically to Dozzle on the Pi.
A personal app on `chain-personal` admits the group `personal` alone, and an
apps VM utility on `chain-household` admits anyone who can sign in. The VM never
sees an unauthenticated request and needs no Authentik awareness of its own.

Two conditions make that true rather than merely intended:

1. **The VM must not be directly reachable.** If `${VM_APPS_HOST}:8080` answers
   anyone on the LAN, the authentication is decorative: anybody simply skips
   Traefik. Each VM's own firewall holds its published ports to `${PI_LAN_IP}`
   alone: the media VM's `config/templates/nftables/media.nft.tmpl`, the apps
   VM's `apps.nft.tmpl` and the personal VM's `personal.nft.tmpl`. Proxmox's
   firewall surrounds each VM besides.

   The chain they use matters. The media VM runs its stack as root, so every
   published port belongs to a container, the \*arrs and Jellyfin alike. Its
   traffic is DNAT'd and **forwarded**, never reaching `input`, so filtering it
   in `input` looks right and enforces nothing. The media VM's ruleset therefore
   drops non-Pi traffic to a published port in `forward`, hooked ahead of
   netavark's own chain. It uses `input` only for the host services (SSH) that
   genuinely terminate there. The apps and personal VMs run their stacks
   rootless, where each published port is the account's own relay on the VM.
   That relay does terminate in `input`, so there `input` admits the Pi to those
   ports alone, and nothing is forwarded at all.

   WireGuard peers are the case the VM cannot judge. Masqueraded, they arrive as
   `${PI_LAN_IP}`, so `gateway.nft` stops them on the Pi instead: at every
   private address, every VM included, on every port, SSH among them
   (docs/02-networking.md). A VM you proxy needs nothing more on the Pi for
   peers. Give it the VM-side rules, then verify both from a LAN host that is
   not the Pi and from a WireGuard peer, rather than assuming it.
2. **Trust the proxy, not the client.** Authentik passes identity in
   `X-authentik-*` headers. Those are only meaningful because Traefik is the
   sole path in. A VM that also accepts direct traffic can be handed forged
   headers. Condition 1 is what makes condition 2 safe.

   Being the sole path in is necessary and not sufficient. ForwardAuth
   overwrites only the dashed form of each `X-authentik-*` header. Go treats
   `X_authentik_username` and `X.authentik.username` as different headers, and a
   Django, PHP or CGI backend reads all three as `HTTP_X_AUTHENTIK_USERNAME`. At
   Traefik's default, a client sending `X_authentik_username: admin` has it
   delivered beside the real header (observed, with a stand-in auth server
   asserting `alice`). So every entry point sets `aliasHeadersStrategy: delete`,
   which strips any request header whose name holds a character other than a
   letter, digit or dash before routing. With it, only `alice` arrives.
   `validate.sh` fails an entry point without it (docs/decisions.md, Traefik is
   pinned exactly, with alias headers deleted).

What passes between Traefik and a VM is plain HTTP on the LAN, but for Omada's
controller, whose certificate is taken unchecked. A device on the LAN that
answers for a VM's address therefore reads it, session cookies included.
`make smoke` fails an address that two devices hold. Root's password passes to
the Proxmox host's own web UI, so Traefik holds that certificate to the host's
CA (docs/decisions.md, Traefik holds the Proxmox host to its own CA).

### Where forward auth does not fit

Forward auth intercepts at the proxy, so it works for anything a browser drives
and breaks anything a non-browser client drives. An API call, a mobile app or a
TV client cannot follow an interactive OIDC redirect: it receives a login page
where it expected JSON, and fails without a useful error.

For a media server this is the normal case rather than an edge case. Three
workable answers, in order of preference:

- **Native OIDC in the application.** Jellyfin's SSO plugin, and most modern
  apps, authenticate against Authentik directly as an OIDC provider. Traefik
  then applies `chain-internal` only, or for Jellyfin its variant framed by its
  own origin, and the application enforces identity for every client type. This
  is the correct answer where it is available, and it is this build's answer for
  Jellyfin. The media VM installs the plugin, and a browser signs in through
  Authentik with its second factor. A television or phone app signs in by Quick
  Connect, approved from that session. Homarr, used only in a browser, has both:
  its own sign-in through Authentik, and forward auth on `chain-household` in
  front of it.
- **Reach it over WireGuard.** Clients on the VPN hold a key on the device,
  which is why nothing here is published at all. The tunnel is the way in to
  the routes, and nothing more. It does not replace the login.
- **Split the router by path**: API and streaming prefixes on one chain, the
  web UI on another. Rejected in this build: every exempted prefix is a prefix
  trusted to the application, and the list drifts as the application is updated.
  Dawarich's phones are the one exception, by a list of exact paths and never a
  prefix, since a tracker that cannot reach its server records nothing
  (docs/04-services.md, The one API that passes the sign-in).

The personal VM's Actual, Ghostfolio, Wallos, linkding, Nametag, openGym, Inbox
Zero and Dawarich take the first answer and keep forward auth too, as Homarr
does: each signs its partner in through an OpenID client of its own, and forward
auth, bound to `personal` like the client, keeps what each leaves open to a
first visitor out of the household's reach. The cost is the one above, accepted
rather than carved out but for Dawarich. Every other one of those apps' APIs
gets a sign-in page from anything but a browser, as do linkding's browser
extension and phone apps (docs/decisions.md, One route alone is carved out of
forward auth for a client that is not a browser).
openNutrition has no OpenID sign-in, so behind forward auth each partner keeps
an account of its own there. Its pairing redeem and summary are served to
openGym's web app on `chain-internal`, each answering openNutrition's own code
or token alone (docs/decisions.md, openNutrition's routes for openGym's web app
skip forward auth).

### Reaching the media stack from outside

Yes, over WireGuard, and the path is worth stating explicitly because several
things have to line up:

1. Peer connects to the Pi on UDP `${WG_PORT}`. `wg0` lives in the host
   namespace, so the peer keeps its `10.8.0.x` address.
2. Peer DNS is AdGuard, which rewrites `*.${DOMAIN}` to `${PI_LAN_IP}`, so
   `media.${DOMAIN}` resolves to the Pi rather than to a public address.
3. Traefik's `lan-only` allowlist sees the real `10.8.0.x` source and admits it.
4. Traefik proxies to `${VM_MEDIA_HOST}`, whose firewall accepts those ports
   only from `${PI_LAN_IP}`.

Each of those is the only way through. The Pi drops a peer to `${VM_MEDIA_HOST}`
itself, SSH included, so `media.${DOMAIN}` is the one door. The admin apps
behind `chain-admin` open from away only on an administrator's own device,
inside `WG_ADMIN_SUBNET`, after Authentik (docs/02-networking.md, Administering
from away).

Step 3 is the fragile one, and it is deterministic. Root's Podman publishes each
port by netavark's DNAT, and nothing relays it, so a VPN peer reaches Traefik as
its own `10.8.0.x` (the estate's docs/podman.md). A relay in the path rewrites
the source of traffic entering a published port. Docker's userland proxy is one,
and the `rootlessport` a rootless Podman puts in front of each port is another.
With either, every VPN peer looks like one address, so `lan-only` denies the
request and CrowdSec cannot tell one client from another. So the Pi runs its
stacks as root, and `make smoke` fails a `rootlessport` running here.

MSS clamping (`tcp option maxseg size set rt mtu`) is applied in the forward
chain. Without it, a PPPoE or otherwise reduced-MTU uplink combined with the
1420-byte tunnel MTU produces exactly the symptom people misdiagnose for hours:
web pages load and small requests succeed, but video playback stalls.

### Streaming through the Pi

`responseForwarding.flushInterval: 100ms` is set on the media service so
progressive playback is not buffered by the proxy. Bear in mind that every byte
crosses the Pi's single gigabit interface twice: inbound from the VM, outbound
to the client. Direct-play to two or three clients is comfortable. A household
of remote transcodes is not, and in that case give Jellyfin its own path rather
than proxying it.


## Dozzle

Live container logs at `logs.${DOMAIN}`, behind `chain-admin`: the admin range
or an administrator's peer, *and* an Authentik session. Logs contain request
paths, hostnames, error traces and occasionally tokens. The panel is treated as
an admin surface, not a convenience.

It reads Podman's API through a proxy of its own, `dozzle-socket-proxy`, which
serves the reads it makes and refuses every write.
`DOZZLE_ENABLE_ACTIONS: "false"` holds as well, so the viewer cannot start, stop
or restart anything. It sits on a network only Traefik and Uptime Kuma share
("Dozzle's network", below).

The container runs `read_only`, with a tmpfs for `/tmp` and one for `/data`,
where Dozzle keeps UI preferences. Without it, every settings change would fail
with EROFS at ERROR level, which Vector would then archive. That directory can
also hold a session secret, a user reference, `dozzle.yml`, `users.yml`, an
auto-update marker and an agent certificate pair. None is written here. The
first two belong to the `simple` auth provider, which this deployment does not
use, and the rest are written only by the setup wizard or by auto-update. One
file is there before Dozzle starts: `dozzle.yml`, mounted read-only from
`config/static/dozzle/`, holding comments alone.

The setup wizard is the part that needs deciding. A start whose `/data` is empty
opens a 15-minute window. In it, anyone who reaches Dozzle may write
`dozzle.yml` and `users.yml` through `/api/setup`, to create an account, switch
the auth provider or turn on the shell, and ask Dozzle to restart itself. Two
more steps are locked by no variable. One attaches a remote agent, which has
Dozzle dial whatever address it is given and keep it. The other mints an agent
certificate with its private key. Anyone who reaches Dozzle means the callers
Traefik admits past `chain-admin` and Uptime Kuma, and no process on the Pi but
root's ("Dozzle's network", below). Upstream's guarantee that "a reboot or an
image update can't open it" assumes `/data` is a volume. Here it is a tmpfs, so
every start would be a fresh install.

So `/data` is never empty. `config/static/dozzle/dozzle.yml`, comments alone, is
mounted read-only at `/data/dozzle.yml`. Dozzle takes a `/data` holding any file
but a dotfile for an earlier install's, and opens no window for it. Every write
to `dozzle.yml` is the wizard's, so the read-only file costs nothing. Without
the file the window opens at every start, and with it every setup route refuses
a write with 403 (docs/records.md, under Dozzle).

The window is not the only way in. The auto-update and clean-up schedules stay
writable after it closes, with no login, while actions are on. The clean-up
schedule's `autoPrune` removes unused images, stopped containers and build cache
on every host. Actions are off here, so the update schedule, the update policy
and the clean-up schedule each answer 403, and the clean-up scheduler does not
start.

Six of the settings the wizard writes are locked by environment as well, and the
wizard answers 409 for each: `DOZZLE_AUTH_PROVIDER`, `DOZZLE_ENABLE_ACTIONS`,
`DOZZLE_ENABLE_SHELL`, `DOZZLE_AUTO_UPDATE`, `DOZZLE_UPDATE_CONTAINERS` and
`DOZZLE_AUTO_CLEANUP`. Their values restate the defaults, except
`UPDATE_CONTAINERS`'s `off`, which changes nothing while actions are off.
`validate.sh` asserts the mount, the file and all six, and `make smoke` asks the
running Dozzle whether its window is shut (docs/decisions.md, Dozzle's pin, with
its checks off and its wizard shut).

`DOZZLE_DISABLE_SETUP_WIZARD` is not set: it hides the wizard's page and locks
nothing. What the `none` provider still leaves to anyone past `chain-admin` is
Dozzle Cloud linking, and Dozzle's own bridge reaches no internet to link
through.

Two things it would do on its own are off. The first is the image-update check,
which `DOZZLE_ENABLE_ACTIONS` does not gate. Its first API call is
`GET /images/{id}/json`, which its proxy refuses (`dozzle.cfg` allows no image
path), so at its default it fails on every container view.
`DOZZLE_IMAGE_CHECK_MODE: "off"` removes the endpoint and the UI affordances.
Allowing images in `dozzle.cfg` is not the repair. It would widen the proxy and
have an admin container send HEAD requests to public registries.

The second is the release check. At its default, the container fetches Dozzle's
own GitHub releases from the Pi every hour. `make check-tags` does that on
demand for every pin, so `DOZZLE_RELEASE_CHECK_MODE` is `manual`, as Authentik's
`AUTHENTIK_DISABLE_UPDATE_CHECK` is set. `manual` fetches only when someone
clicks the announcements button. `off` is not a value the option accepts:
Dozzle's `main.go` exits on anything but `automatic` or `manual`, which would
turn a disabled feature into a crash loop.

Three more calls the proxy refuses need nothing done, and allowing any would
widen it as images would. `ServiceList`, from the container list, returns early
unless the host is a swarm manager, so it never fires here. It would log at
Debug, never reaching the archive. `GET /api/setup` inspects Dozzle's own image
for the auto-update panel, and Dozzle discards the refusal without logging it.
`GET /system/df`, for volume sizes, comes at most every 20 minutes while a page
is open. Dozzle logs that refusal at Debug and shows no reclaimable space.

Dozzle needs `INFO=1`, which it uses to label the host, and a container's stats.
Its own proxy serves both. The shared proxy opens neither, nor the network list.
Vector, its one reader, calls `events`, the container list and a container's
`json` and `logs`, read from source and observed at a stand-in for the API
(docs/decisions.md, Dozzle is kept apart).

On the shared proxy, `CONTAINERS=1` is the larger grant. Upstream's rule allows
every `GET` under `/containers`, where Podman's API serves `archive` and
`export`, which reach any file in any container, volumes and bind mounts
included. It serves `changes` and `top` there too, each answered unconfined
(observed). The proxy runs upstream's own template with one block added. It
refuses everything under `/containers` but the list and a container's `json` and
`logs`, which is all Vector calls. `make validate` holds the rest of the
template to upstream's, and `make smoke` asks the running proxy
(docs/decisions.md, docker-socket-proxy's pin, IPv4 alone, confined by a
template). Inspect still returns each container's environment. So a secret
passed as an environment variable is readable by Vector, and by Dozzle through
its own proxy. Traefik, which every client's request reaches, reads neither: its
routes come from files (docs/decisions.md, Traefik's routes come from files
alone).

### Dozzle's network

Dozzle asks no one to sign in (`none`): Traefik's `chain-admin` is its whole
authentication, and anyone who reaches its port directly passes it. Whoever does
reads every container's logs, here and through its agents. They push
notification rules its agents run and could link a Dozzle Cloud account. So it
shares a network with nothing but what must reach it:

- **`gw_logs`**, `internal`, holds Dozzle, Traefik and Uptime Kuma. Traefik's
  route reaches Dozzle there, and so does Kuma's monitor. An internal network is
  nobody's way out and nobody's default route, so Traefik's and Kuma's traffic
  leaves by `gw_edge` as before.
- **`gw_dozzle`** holds Dozzle alone, for dialling its agents and remote hosts.
  `gateway.nft` lets it reach the VMs' addresses on two ports alone: 7007 (an
  agent's) and 2375 (a remote engine API's). It has no internet, so no Dozzle
  Cloud and no notification leaves the house. It reaches no other LAN host and
  no DNS, since every address it dials is a VM's, written out. `make validate`
  fails an agent or remote host anywhere else.
- **`dozzle-socket-proxy`**, with no network, answers it on a Unix socket on
  `gw_dozzle_socket`, which the two of them alone mount. It serves the container
  list, a container's `json`, `logs` and `stats`, the event stream and the API's
  ping, version and info. It answers 403 for everything else
  (`config/static/socket-proxy/dozzle.cfg`). So Dozzle is off `gw_socket`, where
  Traefik, Vector and the shared proxy are, and that proxy serves it nothing. It
  holds 4000 connections, upstream's number. Dozzle keeps one per running
  container for six hours after a page asked for stats, and one per container
  for each host or stack page open. At 64, three pages filled it and failed
  Dozzle's health check (observed).
- **This host's own traffic** to Dozzle's port on either bridge is dropped in
  `gateway.nft`'s output chain. wg-easy, in the host's namespace, and any local
  account would otherwise open it at Dozzle's address: the drops between
  bridges cover forwarded traffic alone. Root still reaches it through
  Podman.

`make validate` fails any other service on either network, Dozzle on any other
network and `gw_logs` made without `internal`. It fails every departure from the
proxy's shape and policy, and walks `gateway.nft` for `gw-dozzle` as it does for
`gw-ddns`. It also fails an Uptime Kuma monitor or a Homepage status that asks a
container on no network it shares. That is why Homepage's Dozzle tile shows no
status, and its tile in Containers shows its health. `make smoke` asks the
running bridges: throwaway containers on `gw_edge` and `gw_socket` must reach
Dozzle neither by name nor at its address. The proxy's socket must answer each
read and refuse each write (docs/decisions.md, Dozzle is kept apart).

### Dozzle's agents

Dozzle shows another host's containers through an agent there: Dozzle's own
binary, run as `agent`, serving the container list, each container's logs,
stats, events and inspect over gRPC on 7007. The media VM runs one, with its
`logs` profile on (media/docs/04-security.md). Two things make
that safe, and neither is the agent's doing.

**A pair nobody else holds.** Hub and agent authenticate each other with one
certificate pair: each presents it and trusts its certificate alone, so the pair
is the credential. Without one configured, Dozzle presents the pair built into
every copy of its image, which anyone holds. `scripts/dozzle-pair.sh` makes this
deployment's own into `.env`, as `DOZZLE_AGENT_CERT` and `DOZZLE_AGENT_KEY`. It
is an Ed25519 key and a self-signed certificate for five years, as Dozzle's
`generate-certs` makes, but valid from the moment it is made, where Dozzle's
starts an hour back. Setup's env step runs it, and `make dozzle-pair` does for
an older `.env`. The same two lines go into each agent VM's `.env`: one pair
serves every agent, so whoever holds one agent VM's `.env`, or is root there,
reads every other agent's containers as well. `host-prep.sh` writes them out as
root's files in `/etc/selfhost-gateway/dozzle-pair/`, the key 0600, which Dozzle
binds read-only: never its environment, where Vector would read the key
through container inspect. A new pair changes Dozzle's
`selfhost.dozzle-pair` label, so the next `make reload` recreates it on the new
files. `make dozzle-pair RENEW=1` makes one, and every agent refuses this Pi
until its VM's `.env` has the new pair and its `make reload` has run.

**An agent that can only read.** The agent does whatever a hub holding the pair
asks. Start, stop, remove, update, exec, attach and prune are each one call,
carried out as asked. Each is logged as an `agent audit` line with the caller's
address and certificate hash, and still allowed. Dozzle's actions and shell
switches live in the hub. So the agent reaches Podman's API through a socket
proxy whose own policy allows the reads it makes and refuses everything else. A
hub with actions on, holding the pair, was refused a stop, a restart, a remove
and an update on the media VM. That VM's firewall admits only `${PI_LAN_IP}` to
7007 and drops what the agent's network sends out of the VM. So the Cloud link a
hub hands its agents reaches nothing from there. A notification webhook, which
Dozzle sends to any private address, reaches only Homarr and Jellystat on that
network, whose ports the Pi's containers reach already.

`DOZZLE_REMOTE_AGENTS` names each agent, as `address:7007` and an optional
`|name`, for the media VM `${VM_MEDIA_HOST}:7007|media` written out. With the
media directory beside this one, `make validate` fails an agent that runs there
and is not named here, one named here that does not run, a pair that differs
between the two `.env` files, an agent running on another Dozzle release than
this one and an agent port with no Uptime Kuma monitor. `make smoke` holds the
pair's files to `.env` and Dozzle's label to both, and asks each named agent,
with Dozzle's own `agent-test` from inside `gw-dozzle`, whether it accepts this
pair and which release it runs.

What it costs: inspect carries each container's environment, so every secret the
media VM passes as an environment variable, the \*arrs' keys and its databases'
passwords among them, sits in Dozzle's memory here, beside the Pi's own. Its VPN
key does not: gluetun reads it from a file only root reads there, and inspect
shows the path (media/docs/decisions.md, gluetun's WireGuard key reaches it as
root's file). Dozzle shows the names of those variables and never their values
while its shell is off, which `make validate` holds, since the `none` provider
gives every caller the shell's role. The values are reachable by whoever runs
code as Dozzle or as root on the Pi (docs/decisions.md, Dozzle's agent carries
the media VM's environment to the Pi, accepted). Whoever reaches Dozzle also
reads the media VM's containers' logs as it reads the Pi's, and pushes
notification rules its agent runs. That is the administrators past `chain-admin`
and Uptime Kuma alone: no other container, and no process on the Pi but root's
("Dozzle's network", above).

`DOZZLE_REMOTE_HOSTS`, a remote engine API, stays for a host that cannot run an
agent, and offers none of this: no credential, and every call the engine serves.

## Vector: the archive Dozzle is not

Dozzle is a live view over the containers' API. It stores nothing, and each unit
runs its container afresh at every start, so a container restarted at 03:00
shows nothing from before, which the journal alone keeps, and the Traefik access
log grows until the disk objects. Vector fills both gaps and does nothing else:

- it tails the same `/var/log/traefik/access.log` CrowdSec parses, read-only,
  and collects container logs through the socket proxy (all `GET`, so `POST=0`
  still holds).
- it passes each container line once: `docker_logs` sends a followed
  container's last line again and again as it exits, and `container_once`
  drops a line it has already passed from the same container, stream and
  stamp.
- it writes compressed, day-partitioned NDJSON to `gw_logs_archive`, one file
  per stream.
- with `LOG_REMOTE_URL` and `LOG_REMOTE_TOKEN` set it also ships off-box. That
  sink is a guarded template: it is not rendered unless both are present, and
  it is deleted from the config volume if they are cleared, so a disabled sink
  cannot linger as stale configuration.

Grafana and Loki are not here, on the Pi or on a VM, and nothing here needs
them. Dozzle is the live view of the Pi's containers and, through its agent, the
media VM's. Vector keeps the Pi's archive, and Uptime Kuma and the heartbeat do
the alerting. Neither the Pi beside Authentik nor the Proxmox host's 16 GB has
the memory and disk they would take (docs/decisions.md, No Grafana and no Loki).
That decision says what would change this, and how they would go in.

Rotation of the live access log is a host job, installed by
`scripts/schedule.sh`, for a reason worth knowing. Traefik reopens its access
log on `SIGUSR1`, and the only way to send that signal is
`podman kill --signal=USR1 gw-traefik`, as root on the host. The socket proxy
refuses that call to anything through it (`POST=0`), as it should.
`copytruncate` would avoid the host dependency, but it exists for a program that
cannot be told to reopen its log, and it loses whatever is written between the
copy and the truncation. Traefik appends, so a truncated file stays dense. It is
that window, not a sparse file, that rules it out.

Vector looks for a new file once a minute and reads the renamed one to its end
until it does. So it keeps every line, unless a look falls between logrotate's
rename and the postrotate's `USR1`, two podman calls later. CrowdSec does not.
Its tailer (`nxadm/tail`, with `ReOpen`) closes the file at the rename and waits
for the new `access.log`. So its log scenarios never see what Traefik writes
between the two, once a day. AppSec is unaffected, since it sees each request
from the bouncer rather than from the log. The loss is accepted: having CrowdSec
also read `access.log.1` would make it read a whole day again at the next
rotation. The same happens, more widely, at every start of the agent, which
opens the access log at its end (docs/decisions.md, CrowdSec reads the access
log from its end at every start). Requests logged while `gw-crowdsec` is
stopped, recreated or restarting are never analysed.

The same script installs the archive prune timer (`LOG_RETENTION_DAYS`) and the
weekly restore drill. Raising the retention means re-running it, because the
value is baked into the unit.

Do not change the access log's path or format without updating
`config/static/crowdsec/acquis.yaml` and the Vector source: CrowdSec's
detection depends on both.

To see a Proxmox VM's containers in Dozzle, run Dozzle's agent there
("Dozzle's agents", above): the media VM has one, its `logs` profile. A
remote engine API remains for a host that cannot run an agent, with none of
the agent's credential or limits. For that, run a socket proxy on the VM,
listening on 2375, the one port besides an agent's 7007 that Dozzle's bridge
reaches on a VM ("Dozzle's network", above), and set:

```
DOZZLE_REMOTE_HOSTS=tcp://192.168.0.21:2375|apps,tcp://192.168.0.23:2375|personal
```

Only do this over a trusted segment. An unauthenticated engine API on the LAN is
a full host compromise waiting to happen, so the VM-side proxy must be bound to
the VM address and firewalled to the Pi exactly as the service ports already
are. Confine it the way the Pi's is: with the image's own template,
`CONTAINERS=1` hands whatever reaches it every file in every container on the
VM. The Pi's copy, `config/static/socket-proxy/haproxy.cfg.template`, fits only
a proxy at the Pi's pinned tag. It is that tag's `haproxy.cfg`, and its
`bind ${BIND_CONFIG}` is filled in by that tag's entrypoint, from
`DISABLE_IPV6`. A VM proxy at another tag carries its own copy, taken from its
tag, with the marked block added. Either way, its block must keep a container's
`stats`, which Dozzle reads and the Pi's copy does not serve. Its environment
must keep `INFO=1`, which Dozzle asks every remote host for at start, logging an
error without it.

## Uptime Kuma: what watches between the checks

`make smoke` runs once a day and `make validate` only when asked. Uptime Kuma,
at `status.${DOMAIN}` on `chain-status`, asks each service every two minutes,
and each minute the DNS the house resolves by. It alerts through `ALERT_URL`.

**Declared, not clicked.** Kuma keeps its monitors in its own SQLite database,
with no configuration file and deliberately no API for writing them: its UI
speaks socket.io. `scripts/uptime-kuma.sh` speaks the same protocol, from inside
the container with the client Kuma ships, and makes Kuma hold exactly what
`config/templates/uptime-kuma` declares: the admin account on an empty database,
the settings, the `ALERT_URL` channel, every monitor and the status page below.
Setup and `make reload` run it. `make smoke` compares, and
`make monitors CHECK=1` does so by hand. `make proxmox-vm` ends with
`uptime-kuma.sh --look`, which has Kuma ask again each of the VMs' monitors that
is not up, and changes nothing. A monitor it manages carries the tag `declared`,
valued with its key, so one renamed in the UI is renamed back rather than
duplicated. One without the tag was made by hand and is left alone. A monitor
paused in the UI stays paused.

**What each monitor asks.**

- A route's monitor asks the route's backend, where Traefik forwards. From the
  Pi every route answers 403, because the Pi's own connections arrive from a
  bridge address that `lan-only` refuses, so a check through Traefik would show
  only that Traefik answers. `make validate` fails a monitor asking any other
  address than its router forwards to, and a router with neither a monitor nor
  a reason under `unmonitored`.
- The certificate monitor alone goes through Traefik, to `auth.${DOMAIN}`, and
  accepts the 403 `lan-only` gives after the handshake: the certificate is its
  point. The containers resolve through public resolvers, where the private
  zone has nothing, so that name is pinned to `${PI_LAN_IP}` in Kuma's
  `extra_hosts`. It warns 21, 14 and 7 days before the wildcard expires, and
  before `${DOMAIN}`'s registration lapses, which would end every renewal. The
  second needs the TLD's registry to answer RDAP, and the monitors step turns it
  on only where Kuma can look the TLD up.
- AdGuard's rewrite and its recursion are asked at `${PI_LAN_IP}:53`, the
  address the LAN uses. With failover on, they are asked at `${DNS_VIP}` and the
  standby too.
- While `CF_DDNS_API_TOKEN` is set, `${WG_HOST}` is asked at `1.1.1.1`, a
  public resolver, since AdGuard may answer it with a rewrite: a record
  deleted, or its zone moved or lapsed, shows there and not at home. Kuma
  cannot know the WAN address, so a stale record still answers. `make smoke`
  compares it with the address the DDNS updater last set. `make validate`
  fails the updater turned on without a dns monitor that asks a public
  resolver for `WG_HOST`.
- A VM's monitor is named for its service in that VM's repository, waits for
  its profile in that VM's `COMPOSE_PROFILES` copied here (`MEDIA_PROFILES`,
  `APPS_PROFILES` or `PERSONAL_PROFILES`, each read for its own group alone)
  and asks what that service's own healthcheck asks, at the port the VM
  publishes it on. `make validate` compares all three against each sibling
  checkout it can see.
- Each scheduled job reports success to a push monitor from its unit's
  `ExecStartPost`, and the monitor goes down once the job's period and a margin
  pass in silence: `OnFailure=` reports a job that fails, this one that stopped
  running. The token is derived from `UPTIME_KUMA_PASSWORD` and the unit's name
  rather than stored, and reaches Kuma through `podman exec` on stdin,
  never in an argument. It lets its holder mark that one job done and nothing
  else, and Kuma publishes no port, so only the Pi or a container on `gw_edge`
  could present one.

**The status page.** The monitors step keeps one status page too, at the slug
`config/templates/uptime-kuma` declares (`gateway`): every declared monitor, by
group, with no URL, tag or certificate shown. It is how the admin dashboard's
Uptime Kuma tile counts monitors up and down without a login. Kuma serves it to
anything that reaches Kuma, naming each monitor, its type and whether it is up,
never a URL or a heartbeat's message, which Kuma hides. Through Traefik, that is
`status.${DOMAIN}/status/gateway` behind `chain-status`. On `gw_edge`, it is any
container there, which reaches Kuma already. Its title, the monitors it lists
and its look are the file's: the theme `auto`, the stylesheet `status-page.css`
beside the monitors and the logo
`config/static/uptime-kuma/purplecoral-icon.png`. `make smoke` compares them
daily. The monitors step refuses a stylesheet that names an address or holds a
backslash outside its comments. It also refuses a logo that is not a PNG. Kuma
keeps the logo with its data and serves it itself, so the page asks a visitor's
browser for nothing more. A page at any other slug is left alone.

**Access and hardening.** Two logins: Authentik with its second factor, then
Kuma's own `admin`. Kuma's own two-factor stays off, because the monitors step
signs in as that account and cannot answer one. The image is the rootless slim
build: uid 1000, no Chromium and so no browser monitors, a read-only root with a
tmpfs at `/tmp`, every capability dropped, `no-new-privileges` and no published
port. It is on `gw_edge` and, for Dozzle's monitor, `gw_logs`. Its update check
is off. One fetch cannot be turned off: weekly, Kuma downloads IANA's RDAP
bootstrap list from `data.iana.org`, whether or not a monitor watches a
registration. It sends nothing about this network.

**Not backed up.** `gw_uptime_kuma` holds history, which is expendable, and
monitors, which are declared. On an empty volume the monitors step makes the
account and every monitor again. A monitor made by hand is lost with the
volume, which is one more reason to declare it.

**What it cannot see.** It runs on the Pi, so a Pi that is off or has lost its
internet is silence to it, and it cannot report its own outage
(docs/decisions.md, An off-box heartbeat on healthchecks.io). `make smoke` fails
when it cannot reach Kuma. With `HEARTBEAT_URL` set, the heartbeat reports, off
the Pi, both those silences and a Kuma that has stopped recording its checks
([01-install.md](01-install.md#being-told-when-the-pi-goes-quiet)).

## ntfy: where every alert goes

`ntfy.${DOMAIN}`, on `chain-internal`, so from home and over the VPN alone.
Every alert the estate raises goes here once `ALERT_URL` is it, as the install's
ntfy step makes it
([01-install.md](01-install.md#being-told-when-something-fails)): the gateway's,
Uptime Kuma's, each VM's and the Proxmox host's. The personal VM's household
notices come here too, through `HOUSEHOLD_ALERT_URL`. A failure's text, the
rent's amounts among them, so stays in the house (docs/decisions.md, Alerts go
to the Pi's own ntfy).

**Who may do what.** Nobody signs up, and an account or topic not named is
refused (`auth-default-access: deny-all`). `estate` may publish to `alerts`
and `household` and read neither. `reader`, which the phones sign in as, may
read both and publish to neither. ntfy's own sign-in, not Authentik's, since
its phone apps cannot pass forward auth. Each password is 24 letters and
digits from `secrets`, kept in `.env` and handed to the container as the files
`scripts/secret-files.sh` writes, root's and group 2586's, mode 0440. At each
start `config/static/ntfy/start.sh` has ntfy hash them with bcrypt and
provisions both accounts from the hashes, so no password is in the image, the
rendered config, the container's environment or its log, and a changed one
replaces the old at the next start.

**Where the password travels.** In the URL's user part, which curl and Proxmox
send as a Basic `Authorization` header. No sender puts it in `?auth=`, which
ntfy's documentation offers: Traefik's access log keeps a request's query whole,
and Vector ships it. ntfy's own web app has to, as a browser's WebSocket takes
no header: it sends the token of its sign-in, good for 72 hours from its last
use, there for each topic it follows. The router `ntfy-token` takes any request
with a credential in its query and writes no access log. The Pi's own scripts
(`scripts/alert-url.sh`) and Uptime Kuma post to ntfy's address on `gw_edge`
with the same header, over that bridge alone: an alert that Traefik, AdGuard or
the certificate failed has to pass none of them, and Kuma's containers resolve
no name under `DOMAIN`. Proxmox keeps the password as a secret only root reads.

**Access and hardening.** UID 2586, its own, with a group of its own for the
secret files. A read-only root, every capability dropped, `no-new-privileges`
and `gw_edge` alone with no published port. `gw_ntfy` holds the accounts'
database and 72 hours of messages, for a phone that was away.

**The relay for iPhones.** iOS wakes an app only through Apple's push
service, which a self-hosted server cannot reach. With `NTFY_UPSTREAM` set,
ntfy.sh by default, the Pi sends it a poll request for each message: the
message's ID and a SHA-256 of its topic's URL. ntfy.sh pushes that to the
phone, and the app fetches the message itself from the Pi. Neither its title
nor its text leaves the house. Empty, an iPhone shows a message only once its
app is opened. Android's app holds its own connection to the Pi.

**Not backed up.** `gw_ntfy`: its accounts are made again from `.env` at each
start, and an empty volume loses only the last 72 hours of messages.

**What it cannot see.** It runs on the Pi, so a Pi that is off is silence here
too, and a stopped ntfy cannot say so through itself. Uptime Kuma watches its
health, and while `ALERT_URL` is it the heartbeat fails when it does not answer,
which healthchecks.io reports from outside
([01-install.md](01-install.md#being-told-when-the-pi-goes-quiet)). A phone
reaches it through AdGuard, Traefik and the certificate, so an alert about one
of those waits here until it is mended, and what a VM or the Proxmox host sends
meanwhile is lost. The standby's `ALERT_URL` stays a service outside the house,
which its `make validate` holds it to: the Pi answers every name under `DOMAIN`,
and refuses the standby on all of them.

## Homepage: the admin dashboard

`admin.${DOMAIN}`, on `chain-admin`, is a page of tiles in six groups, under
the Pi's own CPU, memory, disk, temperature and uptime:

- **Gateway**: a tile for each admin tool, with its link and, where Homepage can
  reach it, a live status. Dozzle, on `gw_logs`, shows its health in Containers
  instead. Uptime Kuma's tile counts the monitors up and down.
- **Security**: a summary of CrowdSec.
- **Hardware**: the Pi's temperature over the last day and its firmware's
  account of under-voltage and throttling.
- **Servers**: the Proxmox host and a tile for each VM.
- **Updates**: the pins and Debian floors with a newer release and, with the
  Renovate VM set, its last run and what it proposes.
- **Containers**: a tile for every container the gateway runs, with its state.

It is Homepage, configured from `config/templates/homepage`, which config-render
renders into `config/rendered/homepage`. Homepage reads that directory
read-only, tiles at each request and settings when the page is rebuilt.

**A map, not a key.** Every widget that would show a tool's own figures needs
that tool's administrator. AdGuard's signs in with its admin password, and
CrowdSec's machine credentials can add and delete decisions. wg-easy's password
administers every peer, and Authentik's widget wants an API token. Traefik's API
answers only through its dashboard's route, which refuses a container's address.
The dashboard would then hold the keys to everything it shows. Homepage hands
its configuration to every browser that passes `chain-admin`: its settings in
the page, its tiles from its API.

So there is no provider key, cluster or Proxmox token, and no `HOMEPAGE_VAR_` or
`HOMEPAGE_FILE_` variable to fill one in. There is one widget for a tool: Uptime
Kuma's tally of monitors up and down. It reads the status page the monitors step
declares, which Kuma serves without a login (above). The Security, Hardware and
Updates groups' widgets read summaries Homepage serves itself (below).
`make validate` fails any other widget, and any key in the tree named for a
credential.

The Pi's figures come from the resources widget, which needs no credential.
Inside the container, `/proc`, the root filesystem and `/sys/class/thermal` are
the host's. So it shows the Pi's CPU, memory and uptime, the disk Podman keeps
its data on and the SoC's temperature. The temperature is the thermal zone
`cpu-thermal`, the one sensor a Pi 4 has: Homepage's systeminformation takes
the first zone whose type names the CPU, as nobody, with the container's root
read-only and no capability (docs/records.md, under The Hardware group).

**The Security group, from a summary.** CrowdSec's own widget signs in to the
LAPI as a machine, and a machine can add and delete decisions, so Homepage
never holds one. `gateway-crowdsec-summary.timer` runs
`scripts/crowdsec-summary.sh` on the host every two minutes instead: `cscli`,
inside `gw-crowdsec` and on the credentials CrowdSec already holds, lists the
last day's alerts and counts the active decisions by origin, and the script
writes what the group shows into `gw_dashboard_security`. Homepage mounts that
volume read-only and serves it at `/security/crowdsec.json`, and its widgets
read it at `homepage:3000`, so they hold nothing and the browser asks
`admin.${DOMAIN}` alone. The group shows:

- the detections of the last 24 hours: alerts from CrowdSec's scenarios and
  AppSec's rules, never a decision made by hand or pulled from the Central API.
- of them, AppSec's blocks.
- what the scenarios in simulation saw, which no bouncer acted on.
- the bans in force from here, the detections' and those made by hand, and the
  community blocklist's size, as the LAPI counts them.
- the five scenarios seen most and the five newest alerts, named by scenario,
  each from a scenario in simulation marked *(sim.)*, and the five sources
  detected most, each with its country and network.

Each summary replaces the last by a rename, so Homepage serves one or the other,
never half. A run that cannot read CrowdSec leaves the last one, and *Updated*
shows its age. Homepage serves only the files its public directory held at its
start, so `host-prep.sh` seeds a placeholder before the stack step starts it.
`make validate` fails a widget there that asks another address or carries
anything but how to show the summary. It fails a mapping with a `target`, which
would make each row a link, a status on a tile there and a mount there other
than that volume, read-only. `make smoke` reads the summary through Homepage's
own proxy, as a browser's request does, and fails one more than ten minutes old.

**The Hardware group, from a summary too.** The Pi tile shows the temperature
now, but Homepage keeps no history and cannot ask the firmware, so
`gateway-hardware-summary.timer` runs `scripts/hardware-summary.sh` on the host
every two minutes. Each run samples the hottest thermal zone, the one
`../tools/host-health.sh` holds to `HEALTH_TEMP_C`, keeps the last day of
samples in `/run/gateway-hardware` and asks `vcgencmd get_throttled`. It writes
what the group shows into `gw_dashboard_hardware`, which Homepage mounts
read-only and serves at `/hardware/hardware.json` as it does the CrowdSec
summary. Two tiles:

- **Temperature**: the highest and the lowest of the last 24 hours with the
  time of each, beside `HEALTH_TEMP_C`, at which `gateway-health.timer` alerts.
- **Throttling**: the firmware's four states, *Under-voltage*, *Arm frequency
  capped*, *Throttled* and *Soft temperature limit*, each *No*, *Since boot* or
  *Now*, as the low bits of `get_throttled` say now and the high bits since
  boot.

A spike between two samples escapes them but not the firmware, whose flags keep
any limit it reached since boot. A reboot starts the samples afresh, as it does
the flags, and nothing but the summary is written to the card. Without
`vcgencmd`, which Raspberry Pi OS ships in `raspi-utils-core`, the Throttling
rows read *Not read*. The Pi boots from an SD card, which reports no
temperature, so the SoC is the one reading. The group is a view: heat and
throttling alert through `gateway-health.timer`. `make validate` holds its
widgets, mount, seed and timer as it does the Security group's, and
`make smoke` fails a summary more than ten minutes old.

**The Updates group, from a summary as well.** Five tiles say which pins have a
newer release at least three days old: one with the count, how many of them are
a new major version, how many pins could not be checked and when the check ran.
Then one each for this Pi and the media, apps and personal VMs, naming each pin
with an update and the release it would move to, a new major version marked
*(major)*. The standby runs two images, AdGuard Home and Unbound, which
`make validate` holds to the gateway's own pins, so the Pi's tile covers it.
`gateway-updates-summary.timer` runs `scripts/updates-summary.sh` every six
hours, which runs each directory's own
`scripts/check-tags.sh --json --min-age 3`, from this checkout and the VMs'
directories beside it, and writes what they report into `gw_dashboard_updates`,
which Homepage mounts read-only and serves at `/updates/updates.json` as it does
the CrowdSec summary.

**Host packages, every host's, in one tile.** Debian's packages in
`../tools/host-packages.txt` take floors, which `make reload` installs and
`make smoke` fails a host under (above). The tile names each floor Debian's
archive has passed, with the build that passed it: the same run of the summary
runs `python3 ../tools/estate.py floors --json`, as the clone's owner, which
reads the hosts' Debian release, its point updates and its security suite on
amd64 and arm64 and counts a build only once both architectures have it, since a
floor one of them cannot meet would stop that architecture's hosts at the
packages step. `python3 tools/estate.py floors --write` raises the floors the
tile names, in a commit like any pin's, and each host's next `make reload`
installs them. Its indexes are kept in `/var/cache/gateway-floors`, that user's,
and asked again only whether they changed, so the main suite's 10 MB an
architecture is fetched again at a point release alone. Renovate cannot do this:
its deb datasource asks for `Packages.gz`, which the security suite does not
publish (`renovate.json5`). Once Debian's stable release is no longer trixie,
the tile's first row names it, as **Debian 14, now stable**, and
`../docs/decisions.md` says when the estate moves.

- **Three days, by the registry's date.** A release counts from the date its
  registry gives it: Docker Hub's last push of the tag, the image's own creation
  time on GHCR and a Go module's publication by its proxy. One younger than
  three days is left off until it is that old, so a release withdrawn or
  replaced in its first days, as the occasional broken tag is, never reaches the
  dashboard, and one that cannot be dated shows as not checked, never as an
  update. A tag pushed again counts from that push, so an official image rebuilt
  for a new platform waits three days more. `make check-tags` still shows every
  release at once.
- **Each check runs as its checkout's owner.** check-tags.sh asks public
  registries and parses what they answer, so it runs with no more than the
  rights of the user who owns that checkout, whose code it is: `setpriv` sets
  that user and group, drops every supplementary group and sets `no_new_privs`,
  under `env -i` with a bare `PATH`. Root alone writes the summary, from what
  each check printed. A checkout owned by root is checked as root, as
  `make check-tags` run there would be.
- **It asks nothing new.** It asks the public endpoints `make check-tags` asks,
  with no credential. They are Docker Hub's tag listing, GHCR's anonymous token
  and manifests, the Go module proxy for the Traefik plugin and, for one media
  pin, GitHub's raw files. For the floors, it asks Debian's archive at
  `deb.debian.org`, which media's check reads for Chromium too. Docker Hub's
  pull limit counts manifest requests to its registry, which none of this makes.

A checkout that is missing, a check that fails or runs past ten minutes and a
check-tags.sh that predates `--json` or `--min-age` each show on that host's
tile as *Not checked*, with why. The rest are written all the same.
`make validate` holds the group's widgets, mount, seed and timer as it does the
Security group's, and `make smoke` fails a summary more than thirteen hours old,
two runs missed.

**Containers, read narrowly.** The Containers group has a tile for every
container the stacks keep running, with its state, and its CPU, memory and
traffic when the state is selected. Homepage asks Podman's API for them through
`dashboard-socket-proxy`. It never asks `docker-socket-proxy`, which serves
`GET /containers/{id}/json` to Vector, nor `dozzle-socket-proxy`,
which serves it to Dozzle. That call's `Config.Env` is every container's
environment, secrets included. Homepage needs only the container list, whose
health filters give each state, and one-shot stats (docs/decisions.md, The
dashboard reads containers through a socket proxy of its own). So the
dashboard's proxy answers `GET /containers/json` and
`GET /containers/{id}/stats?stream=false` and 403 to everything else
(`config/static/socket-proxy/dashboard.cfg`), matched on the raw path, so an
escaped one is refused too. It has no network at all: it answers on a Unix
socket in `gw_dashboard_socket`, a volume Homepage alone mounts beside it,
read-only. It runs as root, which Podman's socket requires, with every
capability dropped, a read-only root and `no-new-privileges`. `make validate`
holds its policy line for line and fails another service mounting the volume, or
Podman's socket or a directory above it. `make smoke` asks it, from inside
Homepage, for the list and stats, and for inspect, logs, streamed stats,
archive, create, images and info, each of which must answer 403. The DDNS
updater's tile comes from its own container labels, since its container exists
only with its profile. Every other tile is declared, and `make validate` fails a
container left out, one listed twice and one the stacks do not run.

**Links and statuses that cannot drift.** A tile's status is Homepage's own
request from `gw_edge`, to the address Uptime Kuma's monitor of that route asks.
Kuma's own tile, which Kuma cannot watch, asks Kuma's backend. It does not check
a certificate, so Proxmox's own needs nothing. `make validate` takes each link
through Traefik's routers from the first address in `ADMIN_SUBNET`, and fails
one no router takes, one a refusal takes and a status asking anything but that
route's monitor. A link opens the tool's own route, chain and all, so a recovery
tool still answers the LAN alone, as its tile says.

**Hardening.** It runs as nobody. The image runs as root unless given a `PUID`,
and then starts as root to drop with `su-exec`. It has a read-only root with
tmpfs at `/tmp` and for Next's image cache, every capability dropped,
`no-new-privileges` and `gw_edge` alone with no published port.

It answers `admin.${DOMAIN}` (from Traefik) and `homepage:3000` (from Uptime
Kuma). Any other `Host` gets 400 on the page and every API route, which keeps a
name some site rebinds to the Pi from reaching it from a browser at home
(docs/decisions.md, Homepage is the admin dashboard, on `chain-admin`). Next.js
skips middleware for a request carrying the preview key that every copy of the
image ships, so Homepage also checks `Host` in each page and API handler
(GHSA-qxcr-4rv3-v23r). Under a foreign `Host`, such a request gets 404 and 400
there, and only the public files, the banner and the summaries among them,
still answer it. Traefik takes `X-Prerender-Revalidate` off every request as
well (`security-headers`), so such a request reaches no Next.js application
behind it, Homarr's and Seerr's included (docs/decisions.md, `security-headers`
deletes `X-Prerender-Revalidate`).

Its update check is off: on, page loads ask `api.github.com` for its releases,
at most every five minutes. `make check-tags` does that on demand. Its MCP
endpoint stays off, as it is by default. `make smoke` asks for the tiles as
Traefik does, a foreign `Host` and the MCP endpoint.

**The first view.** The page is rendered per request from the configuration,
which a start reads into memory, so the health check asks only
`/api/healthcheck`. The first request after a start, a restart or a kill reads
"Gateway" (docs/records.md, under Homepage v2.11.0). After `make reload` changes
a setting, a browser that has visited before finds the configuration's hash
changed. It has Homepage drop what it read, and reloads once by itself. A
changed tile shows at the next request.

**The banner.** The household's banner heads the page, above the Pi's figures:
`config/static/homepage/purplecoral-header.jpg`, mounted read-only as one file
where Homepage serves images, and drawn by `custom.css`. The browser asks
`admin.${DOMAIN}` for it, and for nothing elsewhere: `make validate` fails a
stylesheet that names any other address, in `url()`, `image-set()` or `@import`
in any case. It fails one that holds a backslash escape, which could spell one,
and one that names an image Homepage is not given, read-only, from that
directory. A changed image reaches Homepage at `make reload`.
