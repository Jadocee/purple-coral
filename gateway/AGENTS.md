# AGENTS.md

The briefing for whoever changes the gateway. Read it in full before changing
anything. It says what exists and what must hold, so that a later change
optimising for something else does not quietly undo a decision. Why each choice
was made is in [docs/decisions.md](docs/decisions.md).

---

## 1. The goal

A Raspberry Pi 4 acting as the single security boundary for a home network:
all ingress, all egress, DNS, identity, intrusion prevention and VPN. A
separate Proxmox host runs application workloads in VMs. The Pi routes to them
and authenticates on their behalf. A VLAN DMZ keeps its hosts away from the
LAN. Nothing is published to the internet but WireGuard: every service answers
the LAN and WireGuard peers only, under a private zone with no public records,
and a peer reaches it through Traefik alone, never anything at home directly.

The design objective is **default-deny at every layer**, with each exception
written down and justified. A change that widens exposure is acceptable. A
change that widens exposure *silently* is not.

### What it provides

- Traefik ingress with wildcard TLS via DNS-01.
- AdGuard + Unbound recursive DNS with split horizon, blocking the topics
  `.env` names for the whole household: TikTok, dating, gambling, food delivery
  and the PlayStation 5's updates by default.
- Authentik SSO with forward auth across hosts, and a second factor on every
  login.
- Authentik declared, not clicked: every route's provider, the administrators'
  group, the couple's group, the OpenID clients of Jellyfin, Homarr, qui,
  Aurral, Audiobookshelf and the personal VM's apps but openNutrition, which has
  none, and invitation-only sign-up.
- Nothing public but WireGuard: every router refuses the internet by itself, and
  the private zone publishes no records.
- CrowdSec IPS + AppSec, the hub's virtual patches with no CRS, as a ban source
  for callers outside the trusted ranges.
- WireGuard remote access to Traefik's routes, AdGuard and the internet, never
  to anything at home directly. Administration from away only on an
  administrator's own peer, through `chain-admin`.
- Squid forward proxy.
- Podman's API socket never exposed directly.
- VLAN DMZ with enforced inter-segment policy.
- Media stack with commercial-VPN-only egress.
- The apps VM's browser utilities for the household, and the personal VM's apps
  for the couple alone, each VM a directory of its own in this one repository,
  whose ports, monitors, shared values and sign-ins `make validate` compares
  with this one's.
- Dozzle log aggregation, the media VM's through Dozzle's agent there.
- Uptime Kuma, declared rather than clicked: every route watched at its backend,
  the certificate, DNS and every scheduled job by the success it reports.
- An admin dashboard at `admin.${DOMAIN}`: every admin tool's link and live
  status, Uptime Kuma's tally, a Security group summarising CrowdSec, a
  Hardware group with the Pi's temperature over the last day and its
  firmware's throttling, an Updates group naming the pins with a release three
  days old (and, with the Renovate VM set, Renovate's last run and open pull
  requests), every container's state and the Pi's own figures. It holds no
  credential.
- The router hardened and checked: nothing on the Pi can administer it or open a
  port through it, and `make smoke` proves it daily.
- Firewall bouncer on the host (nftables), enforcing Ip-scoped decisions in the
  kernel.
- Restore path, with an automated non-destructive drill on a weekly timer.
- Durable log archive with retention, and an optional off-box sink.
- Postgres, CrowdSec's and wg-easy's databases backed up consistently, and an
  optional encrypted off-box copy of the whole backup.
- A standby resolver, optional: a Pi Zero 2 W running `standby/` takes the one
  advertised DNS address, `${DNS_VIP}`, whenever this Pi's AdGuard, Unbound or
  clock fail. It is mirrored from here and verified, and it reports its own
  takeovers (docs/07-standby.md). Off while `DNS_VIP` and `STANDBY_LAN_IP` are
  empty.

The gaps still open are in §7.

---

## 2. Architecture

```
Internet
   │  router forwards ONLY 51820/udp, WireGuard
   ▼
Raspberry Pi 4 ── eth0    192.168.0.2   LAN
                │          192.168.0.53  DNS_VIP, while keepalived holds it here
                ├─ eth0.20 10.20.0.1    DMZ (VLAN 20)
                └─ wg0     10.8.0.1     VPN
   │
   ├── nftables ─ table inet gateway    default-drop input and forward
   │            └ table crowdsec        firewall bouncer, hooked ahead of it
   ├── keepalived (host) ◄── VRRP, unicast ──► standby, Pi Zero 2 W, 192.168.0.3
   │                                           AdGuard + Unbound only, takes
   │                                           DNS_VIP when this Pi cannot hold it
   │
   ├── Traefik ──► local containers (gw_edge)
   │           ──► Proxmox VMs (file provider)
   │           ──► DMZ hosts (file provider)
   ├── AdGuard ──► Unbound (172.28.1.53) ──► root servers
   │         └── standby sync, every 15 min, HTTPS ──► the standby's AdGuard
   ├── Authentik (forward auth for Traefik)
   ├── CrowdSec (agent + LAPI + AppSec, LAPI also on 127.0.0.1:808)
   ├── Squid (egress proxy)
   ├── Dozzle (live logs, Traefik and Uptime ◄── dozzle-socket-proxy
   │   Kuma alone reach it, on gw_logs)            (no network, reads alone)
   │   └── gw_dozzle ──► its agents (7007) and remote hosts (2375) on the VMs
   ├── Vector (durable log archive, optional remote sink)
   ├── Uptime Kuma (declared monitors, alerts through ALERT_URL)
   ├── Homepage (admin dashboard, no credential) ◄── dashboard-socket-proxy
   │                                                  (no network, container
   │                                                  list and stats alone)
   ├── Cloudflare DDNS updater (optional, keeps WG_HOST's A record)
   ├── gateway-heartbeat.timer (host) ──► HEARTBEAT_URL, off-site, every 5 min
   ├── gateway-crowdsec-summary.timer (host) ──► gw_dashboard_security, which
   │                                             Homepage serves to itself, and
   │                                             the agent's own bans to ALERT_URL
   ├── gateway-crowdsec-hub.timer (host) ──► CrowdSec's hub items, Central API,
   │                                         console and allowlist, each
   │                                         morning (crowdsec-setup.sh)
   ├── gateway-hardware-summary.timer (host) ──► gw_dashboard_hardware,
   │                                             likewise, from the thermal
   │                                             zones and vcgencmd
   ├── gateway-updates-summary.timer (host) ──► gw_dashboard_updates, likewise,
   │                                            from each checkout's check-tags,
   │                                            and the Renovate VM's status.sh
   │                                            over SSH, when it is set
   └── wg-easy (host netns)
```

| Network | Purpose | Internal |
|---|---|---|
| `gw_edge` | Traefik ↔ routed services | no |
| `gw_dns` | AdGuard ↔ Unbound (fixed at 172.28.1.53), and the standby sync's run container, to public addresses and the sync's standby alone | no |
| `gw_identity` | Authentik ↔ Postgres | yes |
| `gw_socket` | Vector ↔ socket proxy | yes |
| `gw_security` | Traefik ↔ CrowdSec LAPI + AppSec, to public addresses alone | no |
| `gw_ddns` | the DDNS updater alone, to public HTTPS and DNS and nothing else | no |
| `gw_logs` | Traefik and Uptime Kuma ↔ Dozzle, and nothing else | yes |
| `gw_dozzle` | Dozzle alone, to its agents and remote hosts on the VMs on 7007 and 2375, and to nothing else | no |

**The Pi is not the LAN's default gateway.** LAN clients route to the router.
The Pi masquerades only the DMZ, VPN peers and its own containers. It therefore
sees DMZ traffic, VPN traffic and anything explicitly addressed to it: ingress
on 80/443, DNS on 53, Squid on 3128. Anything premised on the Pi observing
ordinary LAN egress (a transparent proxy, traffic shaping, per-client
accounting) does not work without making the Pi the router, which puts every
LAN↔WAN packet through one 1 GbE interface twice. The router's own required
configuration is in docs/05-router.md. Three of this design's properties depend
on settings that exist only there.

Four things live outside the containers because they cannot live inside them:
the nftables policy, the CrowdSec firewall bouncer, the scheduled jobs and
keepalived, when failover is on. A job such as the log rotation has to signal
Traefik with `USR1`, which the socket proxy refuses by design (`POST=0`).
keepalived has to add `${DNS_VIP}` to the host's own interface, and it has to
keep advertising while systemd stops and restarts the very containers it is
judging. Each is installed by a script in `scripts/`, never by hand.

**Each VM is a directory of its own.** The Proxmox host runs three that this Pi
fronts. The media VM, `${VM_MEDIA_HOST}`, runs media/. The apps VM,
`${VM_APPS_HOST}`, runs apps/, the household's browser utilities. The personal
VM, `${VM_PERSONAL_HOST}`, runs personal/, the couple's budget, investments,
subscriptions, bookmarks, contacts and where they have been. Each has an install
order, a validator, backups and pins of its own, so this tree holds only what
the Pi does for it: its routes under `config/templates/traefik/dynamic/`
(`media.yaml.tmpl`, `apps.yaml.tmpl`, `personal.yaml.tmpl` and the personal VM's
routes that wake nothing, `personal-polled.yaml.tmpl`), its forward-auth
providers and any OpenID clients in `access.yaml`, its monitors, a dashboard
tile under Servers and another under Updates, and the firewall rules and
refusals that name its address. The two halves meet in names: the router, the
monitor and the sibling's service share one, the VM's address and `PI_LAN_IP`,
`ADMIN_SUBNET` and `DOMAIN` are spelled alike in both `.env` files, and its
`COMPOSE_PROFILES` comes back here as `MEDIA_PROFILES`, `APPS_PROFILES` or
`PERSONAL_PROFILES`. `make validate` compares each with its directory beside
this one (invariant 16).
**The Proxmox host and each of its guests are optional**, the DMZ's two hosts
included: while an address is empty in `.env`, as `.env.example` ships it, this
tree leaves out every route, monitor, tile and firewall entry that names it, and
compares nothing with its directory, so the Pi can be installed first and each
guest added later by its address and `make reload` (docs/08-proxmox.md §13).

**DNS can have a standby.** It is optional, and off while `DNS_VIP` and
`STANDBY_LAN_IP` are empty: DHCP then advertises `${PI_LAN_IP}`, and nothing
covers DNS while this Pi's AdGuard is down. With it on, DHCP advertises one
resolver, `${DNS_VIP}`. keepalived holds it here while AdGuard, Unbound and the
clock pass their probes, and a Pi Zero 2 W at `${STANDBY_LAN_IP}` takes it when
they do not. The Zero runs a directory of its own, `standby/`, checked out
alone: the same AdGuard and Unbound at the same pins, with lean blocklists of
its own. This Pi pushes its rewrites, rules and clients there within 15 minutes,
over HTTPS, trusting a certificate the Zero made for itself. The standby covers
DNS and ad-blocking alone. Traefik, WireGuard, the DMZ, Authentik and Squid stop
with this Pi, and the static consumers (DMZ hosts, VPN peers and Squid) stay on
`${PI_LAN_IP}` by decision. docs/07-standby.md is the runbook for both
directories.

---

## 3. Invariants: do not break these

1. **No container gets Podman's API socket directly**,
   `/run/podman/podman.sock`, which speaks Docker's API. Everything goes through
   `docker-socket-proxy` with `POST=0`, and its template refuses every container
   path but the list, `json` and `logs` (§5). If a new service needs to read the
   API, add it to `gw_socket`, name it beside Vector in `validate.sh`'s check of
   who is there, give it a hosts line for the proxy and set `DOCKER_HOST`. The
   exceptions are two proxies of their own, each with no network, answering one
   reader over a Unix socket on a volume the two alone mount: the admin
   dashboard's, `dashboard-socket-proxy`, which serves Homepage the container
   list and one-shot stats and nothing else, and Dozzle's,
   `dozzle-socket-proxy`, which serves Dozzle the reads it makes and refuses
   every write (§5). `validate.sh` fails any other service that mounts the
   socket or a directory above it, or that takes a proxy's mounts, Homepage's or
   Dozzle's by `volumes_from`, which hands it the socket all the same, and any
   `volumes_from` on Homepage. It fails a proxy environment that turns on `POST`
   or any endpoint Vector does not call, and anything else on `gw_socket`.
   `make smoke` sends the proxy a `POST`, which must be refused.
2. **Every Traefik HTTP router has exactly one chain.** No HTTP router may be
   defined without a `middlewares:` entry, and that entry is one `chain-*` from
   the file provider. See §4 for which. A route to a guest of the Proxmox host
   adds `wake` after it, last, and no other route carries it: the page a
   sleeping host's guest shows, which grants and refuses nothing
   (docs/08-proxmox.md §14). A TCP router takes TCP middlewares, which no chain
   is, and invariant 3 covers it. `validate.sh` enforces this for every router
   Traefik has, read as Traefik reads them, from every `.yaml`, `.yml` and
   `.toml` under the dynamic directory, subdirectories too, a name defined twice
   failing because Traefik serves only the first. A route comes from a file
   alone, never from a label: an image carries labels of its own
   (docs/decisions.md, Traefik's routes come from files alone).
3. **No router answers the internet.** The router forwards WireGuard alone,
   and every route must refuse the internet by itself as well: each router's
   middlewares, chains expanded, carry `lan-only`, `home-only` or
   `admin-only`, so a forward put back on the router by mistake publishes
   nothing. A TCP router carries
   an `ipAllowList` of `lan-only`'s or `admin-only`'s range, and there is no
   UDP router, which can carry no middleware at all. `gateway.nft` drops such
   callers before Traefik too. `chain-identity` stays confined to Authentik's
   own two routes, `authentik` and `authentik-outpost`, and
   `chain-identity-admin` to its admin interface's page, `authentik-admin`,
   router by router. `validate.sh` enforces all three. It also holds
   `lan-only`, `home-only` and `admin-only` to the ranges `.env` gives them,
   and the CrowdSec plugin's `clientTrustedIPs` to `lan-only`'s, since a range
   widened behind a name passes every check of names.
4. **`config/templates/` is rendered. `config/static/` is not.** `render.sh`
   holds the single list of substitutable variables, and every consumer (the
   `config-render` container, `dmz-setup.sh`, `bouncer-setup.sh`,
   `failover-setup.sh`, `host-prep.sh` for the CrowdSec whitelist,
   `uptime-kuma.sh`, `lan-inventory.sh` and `validate.sh`) goes
   through it. It derives two values itself, never set in `.env`: `VM_HOSTS` and
   `VM_CLIENT_IPS`, from the VMs whose addresses are set. A template part that
   exists only with a variable sits in a block (§6, optional features).
   `scripts/render.sh` here and in the standby's directory is a link to
   `tools/render-pi.sh`, so its `VARS` and `is_secret` name both hosts'
   variables. Adding a `${VAR}` to a template requires adding it to `VARS` in
   `render.sh` *and* to the `config-render` environment if a container-side tree
   uses it. An unset variable fails the render rather than substituting empty.
   `validate.sh` proves both. Do not disable either check.
5. **Networks and volumes are external**, created by `host-prep.sh`. Never make
   them the stacks' own: `include:` merges unpredictably and shared state would
   then be owned by whichever stack started first. Each network also pins its
   bridge interface name, because `gateway.nft` accepts container traffic by
   interface name and Podman's own `podman<n>` follows the order the networks
   are made in. Each is made with no name service, so a neighbour is found by a
   hosts line at its fixed address (docs/02-networking.md). A service with no
   `networks:` key breaks this: the stacks give it the project's default
   network, which is a bridge that `host-prep.sh` never made and the bridge
   check cannot see. Every service declares its networks, or `network_mode`.
   `validate.sh` reads the stacks' merged model with every profile on and fails
   a network or volume that is not external or that `host-prep.sh` does not
   create, that default network included.
6. **A published port keeps its client's address.** On the Pi, the Zero and
   the media VM netavark translates each in nftables and conmon only holds it
   open, relaying nothing, so `ipAllowList` and CrowdSec attribution here see
   the client, and each `smoke.sh` fails a relay where none should be. On the
   apps and personal VMs the account's relay takes the connection, so their
   host tables admit `${PI_LAN_IP}` ahead of it. A relay in front of the Pi's
   ports would silently break both (docs/podman.md).
7. **`.env` is never committed, and never archived in plaintext.** It holds the
   Cloudflare tokens, Postgres password and Authentik secret key. `backup.sh`
   encrypts it to `BACKUP_AGE_RECIPIENT` or records only the variable names and
   says so loudly. A backup directory is a weaker place to keep secrets than
   the gateway itself. It is mode 600 from its first byte: the env step
   creates it so, the preflight narrows one restored or copied in wider, and
   `make validate` fails it.
8. **wg-easy runs `network_mode: host`.** Bridge mode masquerades peer traffic,
   so peers lose their `10.8.0.x` identity and are denied by `lan-only`.
9. **Never `nft flush ruleset` to reload gateway policy.** The firewall bouncer
   owns a separate `crowdsec` table holding every active ban, and netavark owns
   `inet netavark`, with every published port in it. `gateway.nft` replaces only
   its own two tables, and so do `dmz-setup.sh`'s revert, which snapshots and
   restores those two alone, and `nftables.service`'s stop, through the drop-in
   `dmz-setup.sh` installs (docs/decisions.md, The revert and the firewall's
   stop touch the gateway's two tables alone). `validate.sh` fails `flush` and
   `ruleset` as words apart by nothing but whitespace, quotes, backslashes or a
   brace expansion's punctuation, wherever a script under `scripts/`, a `*.sh`
   under `config/` or the Makefile holds them, a message or a quoted string
   included. It fails them in an nftables file under `config/` outside comments
   and quoted strings, and any line in the drop-in but comments, `[Service]` and
   its two `ExecStop=`. It is a tripwire for this repository's own files, not a
   parser: a command built at run time, or one spelt to mislead the reader, is
   left to review. Its comments in `validate.sh` say exactly what it reads.
10. **One CrowdSec key per bouncer.** The Traefik plugin and the host bouncer
    have separate keys, so either can be revoked without disarming the other.
11. **A published container port is filtered in `forward`, never in `input`.**
    netavark DNATs it in prerouting, before the routing decision, so the packet
    is forwarded to the container and never terminates on the host. Only
    host-namespace services (wg-easy's UI, sshd) reach `input`. An access rule
    for a containerised service written in `input` reads as correct and enforces
    absolutely nothing. `validate.sh` asserts the DMZ's grants are in `forward`
    for exactly this reason. The same trap applies on every VM this gateway
    proxies to.
12. **Every forward-auth route has its own provider, and every `chain-admin`
    application admits `gateway-admins` alone.** Authentik lets an application
    with no binding admit anyone who can sign in, and every invited household
    member can. `access.yaml` holds both halves, and `validate.sh` fails a
    router without its provider, a provider without its router and a
    `chain-admin` application bound to anything else. It also fails a route on a
    looser chain that shares a host with a `chain-admin` one, since both share
    that host's provider and bindings (`authentik-outpost`'s prefix, on
    `chain-identity` with no forward auth, aside). It fails a household group
    placed under `gateway-admins` too, whose members every group binding on
    `gateway-admins` admits. `chain-personal`'s half of the same rule is
    invariant 14.
13. **Every Traefik router has an Uptime Kuma monitor, or a reason not to.**
    A monitor lives in `config/templates/uptime-kuma` and asks the address its
    router forwards to. A router with none is listed under `unmonitored` with
    why. `validate.sh` fails a router in neither, and a monitor asking anything
    but its router's backend.
14. **Every `chain-personal` application admits `personal` alone, and nothing
    else reaches the personal VM.** `chain-personal` is `chain-household`'s
    composition, middleware for middleware, so the bindings are all that keep
    the household out of the couple's finances (§4), and `chain-personal-map` is
    `chain-personal`'s with Dawarich's policy behind it. `validate.sh` fails
    either composed otherwise or missing, and a route on either whose
    application admits anything but the group `personal` alone, an unbound one
    included. It fails any router that forwards to `${VM_PERSONAL_HOST}` on a
    chain other than those two or `chain-admin`, which invariant 12 already
    holds to `gateway-admins`, but three on `chain-internal`, each held to what
    it is for. `opennutrition-integration` takes openNutrition's pairing redeem
    and summary, the two calls openGym's web app makes across origins with no
    cookie, each with openNutrition's own credential. `bills` takes the
    calendar's one secret address. `dawarich-api` takes what a phone sends
    Dawarich and reads back, by path and method, each request with that
    account's key (docs/04-services.md, The one API that passes the sign-in).
    For every OpenID client that returns to a route on either chain or to the
    personal VM, or admits `personal` at all, it also fails an application bound
    to anything but `personal` alone, a grant other than `authorization_code`, a
    redirect URI matched by anything but `strict`, or one that no router on
    either chain takes. `personal` itself is declared in `access.yaml`, is never
    the invitation's group and sits under no group. No group sits under it
    either: a binding admits the members of the bound group's descendants too,
    so either way round some group would pass the other's bindings. A parent can
    be set in the UI, so `make smoke` names a parent `personal` has there and
    `personal` among the ancestors of `gateway-admins` or of any group a
    household binding or the invitation names.
15. **Every VM is in every list of VMs.** `validate.sh`'s `vms` array feeds
    every check that judges a VM (the address checks, the firewall walks, the
    recovery refusal, the CGNAT and `admin-only` checks), so a VM missing from
    it is one whose drops and refusals nothing proves while every check passes.
    `validate.sh` fails unless that array is exactly the `VM_*_HOST` variables
    `.env.example` defines and the VMs `dmz-setup.sh` insists are dotted quads
    before it loads the drops that name them, and the VMs `render.sh` derives
    `VM_HOSTS` and `VM_CLIENT_IPS` from. The other places a VM is named are
    proved by the checks that read them: `render.sh`'s `VARS` and
    `config-render`'s environment by the render, which fails a template variable
    missing from either (invariant 4), and, from the array, `gateway.nft`'s drop
    of `vm_hosts` from sshd and wg-easy's API by the walk of `input`, its drop
    of them into the DMZ and its accept of Dozzle's bridge to their 7007 and
    2375 by the walk of `forward`, and `recovery-refused`'s `ClientIP` list by
    the access check's probe. A VM's address may be empty, and is then in none
    of them (docs/08-proxmox.md §13). Each VM whose address is set must also be
    a host on `LAN_SUBNET` at an address of its own, since `gateway.nft`,
    `recovery-refused` and `lan-only` meet it there alone, and the parity below
    finds a VM's monitors by its address.
16. **Each VM's routes, monitors, shared values and sign-ins agree with its own
    directory.** The sibling's side of the contract: every port it publishes is
    a short-syntax list item, `${VM_X_HOST}` or `${VM_X_HOST:?msg}` then
    `:HOST:CONTAINER`, and the set of host ports is exactly the set this tree
    routes, a Dozzle agent's apart. That one is named in `DOZZLE_REMOTE_AGENTS`
    exactly while its profile runs, with a port monitor that waits for the same
    profile, on Dozzle's release here and holding this `.env`'s pair. Each
    monitor's key is a service there, which runs under at most one
    profile, the monitor's. The monitor asks a port that service publishes, or
    the one whose network it shares, and the path its healthcheck asks on the
    container port that host port maps to, and so does Traefik's health check of
    the route, where it has one, in a block on the same profile. Every
    `https://<label>.${DOMAIN}` in a routed service's environment, Authentik's
    apart, is a host its router serves. `DOMAIN`, `PI_LAN_IP`, the VM's address
    and `ADMIN_SUBNET` hold the same values in both `.env` files, and its
    `COMPOSE_PROFILES` equals the copy here. But for Jellyfin's
    and Audiobookshelf's, whose sign-ins a plugin and a script hold, each
    OpenID client that returns to one of its routes is the one the service there
    names by `<APP>_SSO_CLIENT_ID` and `_SECRET`, with the client's ID and this
    `.env`'s secret, endpoints and issuer under the client's own application,
    and a return address and scopes the client allows. `validate.sh` compares
    all of it against `../media`, `../apps` and `../personal`, or `MEDIA_REPO`,
    `APPS_REPO` and `PERSONAL_REPO`. A checkout that is absent, or has no
    `.env`, is a note saying what was not compared, never a pass.

---

## 4. Middleware chains

| Chain | Composition | Use for |
|---|---|---|
| `chain-internal` | headers, `lan-only`, compress | the LAN and VPN |
| `chain-internal-sameorigin` | `chain-internal`'s, with `security-headers-sameorigin` for the headers | **Jellyfin only**: `chain-internal`'s callers, with a page of its own allowed to frame it, as its sign-in needs (see below) |
| `chain-recovery` | headers, `home-only`, compress | **the LAN alone**, the VMs refused: the recovery tools, which ask for no second factor (see below) |
| `chain-authenticated` | CrowdSec, headers, `lan-only`, rate limit, compress, Authentik forward auth | the LAN and VPN, **and** a session |
| `chain-identity` | CrowdSec, headers, `authentik-csp`, `lan-only`, compress | **Authentik only**: see below |
| `chain-identity-admin` | `chain-identity`'s, with `authentik-csp-admin` for `authentik-csp` | **Authentik's admin interface's page only**: `chain-identity`'s callers, with a policy that leaves out Apple's script, which only the sign-in loads (see below) |
| `chain-admin` | headers, `admin-only`, compress, Authentik forward auth | the admin range or `WG_ADMIN_SUBNET`'s peers, **and** a session |
| `chain-admin-sameorigin` | `chain-admin`'s, with `security-headers-sameorigin` for the headers | **The Omada controller only**: `chain-admin`'s callers, with a page of its own allowed to frame it, as its report export needs (see below) |
| `chain-status` | `chain-admin`'s, and `fonts-self` | **Uptime Kuma only**: `chain-admin`'s callers, with a policy that takes fonts from Kuma alone, its flags among them (see below) |
| `chain-household` | headers, `lan-only`, compress, Authentik forward auth | the LAN and VPN, **and** a session, for the household's browser apps, each application unbound: Homarr, and the apps VM's utilities |
| `chain-household-sameorigin` | `chain-household`'s, with `security-headers-sameorigin` for the headers | **IT-Tools only**: `chain-household`'s callers, with a page of its own allowed to frame it (see below) |
| `chain-personal` | headers, `lan-only`, compress, Authentik forward auth | the LAN and VPN, **and** a session **in the group `personal`**: the personal VM's apps, the couple's alone (see below) |
| `chain-personal-map` | `chain-personal`'s, and `dawarich-csp` | **Dawarich's pages only**: `chain-personal`'s callers, with a policy that lets a page ask the map's two servers and no other site (see below) |
| `chain-proxmox-host` | headers, `lan-only`, `proxmox-only` | **one machine**, the Proxmox host's `PROXMOX_HOST`: its question before it sleeps (see below) |
| `chain-personal-vm` | headers, `lan-only`, `personal-vm-only` | **one machine**, the personal VM's `VM_PERSONAL_HOST`: Ollama on the media VM, the model its Inbox Zero reads mail with (see below) |

Every chain carries an `ipAllowList`, so no router answers the internet
whatever the router forwards (invariant 3).

```mermaid
flowchart LR
  REQ(["a request from the LAN<br/>or a WireGuard peer"]) --> R{"which router?"}

  R -->|"dmz-api"| CAUTH
  R -->|"authentik,<br/>authentik-outpost"| CIDT
  R -->|"authentik-admin"| CIDA
  R -->|"jellyfin"| CINS
  R -->|"dmz-web, seerr, ntfy, ntfy-token,<br/>security-txt, bills, aurral, aurral-subsonic,<br/>audiobookshelf, audiobookshelf-token,<br/>authentik-files, opennutrition-integration,<br/>dawarich-api, every other -refused router"| CINT
  R -->|"dashboard, adguard, adguard-theme,<br/>adguard-install-refused, wireguard,<br/>recovery-refused"| CREC
  R -->|"pve, dozzle, homepage,<br/>qbittorrent-refused, dispatcharr-refused,<br/>every other media route"| CADM
  R -->|"omada"| CADS
  R -->|"status"| CSTAT
  R -->|"homarr, searxng, bentopdf,<br/>cyberchef, privatebin,<br/>convertx, changedetection"| CHH
  R -->|"it-tools"| CHHS
  R -->|"actual, ghostfolio, wallos, linkding,<br/>nametag, opengym, inbox-zero,<br/>opennutrition, dawarich-key"| CPER
  R -->|"dawarich"| CPERM
  R -->|"proxmox-quiet"| CPH
  R -->|"ollama"| CPVM

  subgraph TRIP["crowdsec first, as a tripwire for a caller from outside"]
    direction TB
    CAUTH["chain-authenticated<br/>crowdsec, security-headers, lan-only,<br/>rate-limit, compress, authentik"]
    CIDT["chain-identity<br/>the same, without rate-limit or authentik,<br/>with authentik-csp"]
    CIDA["chain-identity-admin<br/>chain-identity's, with authentik-csp-admin"]
  end

  subgraph POS["position is the credential: no crowdsec, deliberately"]
    direction TB
    CINT["chain-internal<br/>security-headers, lan-only, compress"]
    CINS["chain-internal-sameorigin<br/>the same, its frames SAMEORIGIN"]
    CREC["chain-recovery<br/>security-headers, home-only, compress"]
    CADM["chain-admin<br/>security-headers, admin-only, compress, authentik"]
    CADS["chain-admin-sameorigin<br/>the same, its frames SAMEORIGIN"]
    CSTAT["chain-status<br/>chain-admin's, and fonts-self"]
    CHH["chain-household<br/>security-headers, lan-only, compress, authentik"]
    CHHS["chain-household-sameorigin<br/>the same, its frames SAMEORIGIN"]
    CPER["chain-personal<br/>security-headers, lan-only, compress, authentik.<br/>Each application admits personal alone"]
    CPERM["chain-personal-map<br/>chain-personal's, and dawarich-csp"]
    CPH["chain-proxmox-host<br/>security-headers, lan-only, proxmox-only"]
    CPVM["chain-personal-vm<br/>security-headers, lan-only, personal-vm-only"]
  end

  CAUTH --> LAN(["lan-only = ${LAN_SUBNET} + ${WG_SUBNET}"])
  CIDT --> LAN
  CIDA --> LAN
  CINT --> LAN
  CINS --> LAN
  CHH --> LAN
  CHHS --> LAN
  CPER --> LAN
  CPERM --> LAN
  CPH --> LAN
  CPVM --> LAN
  CREC --> HOME(["home-only = ${LAN_SUBNET}"])
  CADM --> ADM(["admin-only = ${ADMIN_SUBNET} + WG_ADMIN_SUBNET,<br/>or ${ADMIN_SUBNET} alone while that is empty"])
  CADS --> ADM
  CSTAT --> ADM
```

The order inside each chain is not presentation. `crowdsec` is the **first**
middleware on the three chains that carry it, so a source that already has a
decision is refused before any other middleware works on its behalf. With
nothing published it inspects only a caller from outside the trusted ranges,
since its `clientTrustedIPs` are `lan-only`'s. Such a caller is a DMZ host,
which `gateway.nft` lets reach Traefik's 80 and 443 and which CrowdSec can ban,
or one of the Pi's own containers, whose bridge addresses are whitelisted and
earn no decision. `lan-only` refuses all of them anyway, so AppSec stands in
front of no backend here: what it yields is alerts and bans. The plugin reads a
caller's body before `lan-only` refuses it, which the body limit bounds
(docs/decisions.md, AppSec's body limit is deliberately small). The chains
without CrowdSec put their `ipAllowList` second, straight after the headers, for
the same reason.

`chain-internal`, Jellyfin's variant of it and `chain-recovery` omit CrowdSec on
purpose: their ranges are whitelisted anyway, and a ban that locked the operator
out of the recovery tools is the worse failure. `chain-admin`,
`chain-household`, `chain-personal`, their variants and the two chains of one
machine omit it because `admin-only` or `lan-only` refuses every caller it would
judge.

- **`chain-recovery`** holds the recovery tools, Traefik's dashboard, AdGuard
  and wg-easy, which must answer while Authentik is down, or an outage of DNS or
  identity would lock out its own fix. With no forward auth, position is all
  they ask for, so `home-only` admits the LAN and no WireGuard peer
  (docs/decisions.md, The recovery tools are on `chain-recovery`). The VMs are
  on the LAN too: `recovery-refused` answers their requests to the tools' hosts
  with Traefik's own 418, ahead of the tools' routers (docs/decisions.md, The
  VMs are refused the recovery tools).
- **`chain-admin`** uses `admin-only`, `${ADMIN_SUBNET}` and the administrators'
  own peers in `WG_ADMIN_SUBNET`, or `${ADMIN_SUBNET}` alone while that is
  empty. Every consumer device on the LAN stays outside it. `validate.sh` fails
  an `admin-only` range that covers `${LAN_SUBNET}` or reaches into
  `${WG_SUBNET}` outside `WG_ADMIN_SUBNET` (docs/decisions.md, `chain-admin`
  uses `admin-only`, narrower than `chain-internal`'s).
- **`chain-admin-sameorigin`** is the Omada controller's alone: `chain-admin`'s
  middlewares, with `security-headers-sameorigin` in place of
  `security-headers`, because the controller's report export frames its own
  page. `validate.sh` fails any other difference, any router on it but `omada`
  and the controller on any other chain (docs/decisions.md, The Omada controller
  is framed by its own origin).
- **`chain-internal`** keeps `lan-only`, because Seerr is on it for every LAN
  device, signing people in through Jellyfin, and Jellyfin is on its variant for
  the television.
- **`chain-internal-sameorigin`** is Jellyfin's alone: `chain-internal`'s
  middlewares, with `security-headers-sameorigin` in place of
  `security-headers`, because the SSO plugin's page after Authentik frames
  Jellyfin's web client to finish a sign-in. `validate.sh` fails any other
  difference, any router on it but `jellyfin` and Jellyfin on any other chain
  (docs/decisions.md, Jellyfin is framed by its own origin).
- **`chain-household`** is `chain-admin`'s composition with `chain-internal`'s
  range, for Homarr and the apps VM's utilities. Their applications are unbound,
  so anyone who can sign in passes, and forward auth is what stands between them
  and every appliance on the LAN. It has no rate limit, which a single-page
  app's first load trips. `validate.sh` fails it without `authentik`, without
  `lan-only`'s range alone or with `rate-limit` (docs/decisions.md,
  `chain-household` has no rate limit and no CrowdSec). A route that should be
  the couple's alone does not belong here.
- **`chain-household-sameorigin`** is IT-Tools' alone: `chain-household`'s
  middlewares, with `security-headers-sameorigin`, which sends
  `X-Frame-Options: SAMEORIGIN`, in place of `security-headers`. `validate.sh`
  fails any other difference and any router on it but `it-tools`
  (docs/decisions.md, IT-Tools is framed by its own origin).
- **`chain-personal`** is the couple's, for the personal VM's apps. It is
  `chain-household`'s composition, middleware for middleware. What narrows it is
  in `access.yaml`, where every application on it is bound to the group
  `personal` alone. The name is what lets `validate.sh` hold each route to that
  binding (invariant 14): on `chain-household`, a personal app that lost its
  binding would look like Homarr's, unbound by design. `personal` is given by
  hand, never by invitation (docs/decisions.md, The couple's apps are on
  `chain-personal`).
- **`chain-personal-map`** is Dawarich's pages' alone: `chain-personal`'s
  middlewares and `dawarich-csp`, a `Content-Security-Policy` that names the
  two sites the browser draws the map from and no other. `validate.sh` fails any
  other difference, any other text in the policy, any router on it but
  `dawarich` and Dawarich's pages on any other chain, but the one that shows a
  key, `dawarich-key` on `chain-personal` (docs/decisions.md, Dawarich, and what
  its pages may ask of others).
- **`chain-proxmox-host`** and **`chain-personal-vm`** each admit one machine,
  not a person: `lan-only`'s range, then an `ipAllowList` of that machine's
  address alone, `PROXMOX_HOST` or `VM_PERSONAL_HOST`. A server asking cannot
  sign in, so neither has forward auth, and the address is the whole of the
  credential. `proxmox-quiet` is the Proxmox host's question before it sleeps
  (docs/08-proxmox.md §14). `ollama` is Inbox Zero on the personal VM asking the
  media VM's model, which has no sign-in of its own (media/docs/decisions.md,
  Ollama answers the personal VM alone, and reaches nothing). Each chain is in
  its route's own template, rendered only while that address is set.
- **`chain-status`** is Uptime Kuma's: `chain-admin`'s middlewares and
  `fonts-self`, a `Content-Security-Policy` of `font-src 'self' data:`, so a
  font from anywhere but Kuma is refused before it is asked for. Kuma is built
  here to serve its flag font itself (docs/decisions.md, Uptime Kuma is rebuilt
  here without jsDelivr). `validate.sh` fails the `status` router on any other
  chain, and `chain-status` composed otherwise.
- **`chain-identity`** is Authentik's own: `auth.${DOMAIN}` and the
  `/outpost.goauthentik.io/` prefix on every name one label below `${DOMAIN}`.
  The login page every protected route redirects to cannot sit behind its own
  forward auth. Every household device signs in there, and the VMs' code
  exchanges arrive from inside `${LAN_SUBNET}`, so it admits `lan-only`. It
  carries no rate limit, which the sign-in page's first load trips.
  `validate.sh` fails it on any other router or with `rate-limit`, and the
  outpost's router on a rule that may answer a path outside its prefix
  (docs/decisions.md, `chain-identity` carries no rate limit).
- **`chain-identity-admin`** is the admin interface's page alone, `/if/admin/`
  on `auth.${DOMAIN}`: `chain-identity`'s middlewares with `authentik-csp-admin`
  in place of `authentik-csp`. Its policy is `authentik-csp`'s without Apple's
  script, which only the sign-in loads. The API, the static files and every
  flow stay on Authentik's own router under `authentik-csp`. `validate.sh`
  fails the policy unless it is `authentik-csp`'s with
  `script-src 'self' 'unsafe-inline'` alone, the chain composed otherwise and
  any router on it but `authentik-admin` (docs/decisions.md, Authentik's pages
  carry a content security policy).

---

## 5. Decisions already made: do not silently revert

[docs/decisions.md](docs/decisions.md) holds each decision in force, one section
each, so a reference to §5 reads there. Before changing a component, search that
page's titles for its name or its route and read each section found. A change to behaviour a
section describes updates that section in the same commit.

---

## 6. Conventions

- **Stacks**: one file per concern in `stacks/`, merged by `include:` in
  `compose.yaml`. Relative paths inside them resolve from `stacks/`, hence
  `../config/...`.
- **Naming**: containers `gw-*`, networks and volumes `gw_*`.
- **A check must be able to fail.** Before adding one, state what would make it
  report a failure and confirm that situation is reachable. A check quoted as
  evidence that cannot detect its own failure is worse than no check. A check
  that could not run must say so and must not count as a pass.
- **A diagram is held to the same standard as a check.** Mermaid blocks are
  drawn from the configuration, not from memory: every node and edge label names
  something in this tree (a container, network, chain, middleware, router,
  nftables table, systemd unit or `.env` variable), spelt as the file spells it.
  Draw the mechanism, never a table that already says it better. Never blur what
  is enforced into what is advertised: WireGuard as household-wide and AdGuard
  as enforced on the LAN are the misreadings a drawing invites. Use no
  hard-coded colours, since GitHub renders in both themes. `make validate`
  checks the diagram type, the variable names and the colours. It cannot check
  that a diagram parses or reads well, so render one before shipping it.
- **Third-party option names** come from the pinned version's own documentation
  and source, never from memory. Each is also tried where it can be, since an
  option the software silently ignores is indistinguishable from one that works.
- **Pinning.** Every image has an explicit tag, which `make check-tags` fails
  without. It reports drift against the registries, across tag shapes as well as
  within one, and requires every `stacks/` image to publish linux/arm64. A tag
  that names only a line counts once that line has a release. A registry that
  could not be asked is counted, not passed over. A pin held back on purpose is
  listed in the script with its reason, beside the pin in the stack file and in
  §5, so the check reports "current or deliberately held". `--min-age DAYS`
  counts a newer release only once its registry dates it that old, reporting a
  younger one as waiting (`~`), and `--json` prints the same as one document.
  The admin dashboard's Updates group asks every directory's check for three
  days. CrowdSec's hub content moves under a tag `make check-tags` reports as
  current (§5).
- **The packages under the images** are pinned in `../tools/host-packages.txt`.
  The host bouncer comes from CrowdSec's repository at an exact version and is
  held there. The rest come from Debian's archive at floors, Podman's among
  them, which `../tools/estate.py floors --write` raises to the archive's newest
  builds. Setup installs them, the bouncer in its own step and the rest in the
  first, `packages`. The next `make reload` installs each again once its pin
  moves (docs/03-security.md).
- **A DNS pin moves on the standby first.** The AdGuard and Unbound tags in
  `stacks/dns.yaml` live in `standby/`'s `compose.yaml` too, and move there
  first, then here, in the same sitting (docs/07-standby.md §9.4). Every sync in
  between fails on the version difference. `make validate` compares the two pins
  whenever failover is on and the sibling checkout is present, and CI on each
  release candidate that changes either. The same holds for everything else
  the parity check reads: `unbound.conf`, `dns-health.sh`, `lib.sh`,
  `render.sh`, keepalived's VRRP parameters and the port the sync pushes to.
- **Comments**: configuration files carry only comments that convey operator
  intent. No narration of what a line obviously does.
- **Australian English** in all prose.
- **Secrets** come from `.env` only. Never inline a credential in a stack file
  or template.
- **Optional features** are guarded, not commented out. A template whose first
  line is `# requires: VAR` is rendered only when every named variable is set,
  and its output is deleted when they are cleared, so a disabled feature leaves
  no stale configuration behind. A part of a file that exists only with a
  variable, a guest's dashboard tile or monitors, sits between
  `# block requires: VAR…` (or `requires-any:`) and `# end block`, each mark
  alone on its line, and `render.sh` keeps it only while the variables are set.
  `# block profile: APPS_PROFILES paste` keeps what a guest's optional service
  needs, its route's health check above all, only while that profile is on. A
  block that nests, is left open or names nothing fails the render. An optional
  long-running service sits behind a Compose profile that `.env`'s
  `COMPOSE_PROFILES` names together with its variables, `validate.sh` refusing
  one without the other, and the stack step stops and removes its unit when the
  profile is cleared.

### Workflow for any change

```bash
make validate          # variables, renders, stacks, YAML, nftables, invariants
make render            # re-render config after touching a template
make up
make logs
make drill             # prove the newest backup still restores
```

`make validate` is the gate, and `make up`, `render`, `restart`, `update` and
`schedule` each run it first. It renders every template with the real values,
parses the result, and enforces invariants 2, 3, 4, 5, 7, 9 and 11 to 15, 16 for
each sibling directory it can see, and the socket proxy's half of 1,
mechanically. Run it in a full clone, where every sibling directory is where it
looks (`MEDIA_REPO`, `APPS_REPO`, `PERSONAL_REPO` and `STANDBY_REPO` point it
elsewhere), for any change one of them reads:

```bash
./scripts/validate.sh
```

A route that carries forward auth is two edits: the router, and its provider,
application and binding in `config/static/authentik/blueprints/access.yaml`,
with the provider in the outpost's list there. `make validate` fails until
both exist, and `make reload` puts the second into Authentik. The binding
follows the chain: `gateway-admins` alone on `chain-admin`, `personal` alone
on `chain-personal` and `chain-personal-map`, none on `chain-authenticated` and
`chain-household`.
Authentik's configuration is changed in those files, never in its UI, where
the next reload or smoke run reports it as drift.

A route to a VM is more than those two: the sibling must publish its port and
name its service as the router is named (invariant 16), the monitor and,
where the VM has none yet, the tile go in with it, each in a block on the
VM's address, and a new VM is a `VM_*_HOST` in `.env.example`, `render.sh`'s
`VARS` and its VM loop, `stacks/core.yaml` with `:-`, the `vms` array and
`dmz-setup.sh`'s loop all at once (invariant 15), its routes file opening with
`# requires:` on its address. `gateway.nft`'s `vm_hosts` and
`recovery-refused` then follow from `render.sh`.

Firewall changes go through `scripts/dmz-setup.sh`, which snapshots the
gateway's two tables and **auto-reverts after 120 seconds** unless confirmed.
Never apply nftables changes to this host by any other route. It is remote and
headless.

Installing, or resuming an install:

```bash
make setup                          # every step, in order
./scripts/setup.sh --list           # what they are
./scripts/setup.sh --from bouncer   # resume after fixing something
./scripts/setup.sh --dry-run        # print what would run
make reload                         # apply a changed .env to the running install
```

`scripts/setup.sh` is the install order, and the only place it exists. Steps
that need root escalate individually, through sudo, as each step's own script
asks. Adding a script under `scripts/` without either wiring it into setup.sh or
listing it in validate.sh's `outside` array fails validation: a step nobody runs
is worse than no step.

---

## 7. Known gaps

[docs/gaps.md](docs/gaps.md) holds the gaps still open, numbered, so a reference
to an item of §7 reads there. Read them before changing what they name.

---

## 7a. What was run, and what it showed

[docs/records.md](docs/records.md) holds the latest run of each area that no
automated check repeats. A new run replaces its area's entry, and the pages cite
it where it matters.

---

## 8. Failure modes worth knowing

[docs/failure-modes.md](docs/failure-modes.md) holds each symptom, its likely
cause and the fix, so a reference to §8 reads there. Read it when something
fails that this page does not explain.

---

## 9. Deployment targets

- **`/opt/selfhost/gateway`** on the Raspberry Pi, in a full clone of the one
  repository at `/opt/selfhost`, so that `make validate` reads every sibling.
- The Proxmox media VM runs media/, from a sparse clone of the repository at
  `/opt/selfhost` holding `media/` and `tools/`, the scripts the hosts share.
  This tree holds only its routes and the peer drop.
- The apps VM runs apps/ and the personal VM personal/, each from a sparse clone
  holding its directory and `tools/`, where its own docs put it. This tree holds
  only their routes, forward-auth providers, monitors and tiles, the personal
  VM's OpenID clients and the group `personal`, and the drops and refusals that
  name their addresses. The client secrets live in both `.env` files, and are
  copied from here to there (§5).

The host units the scripts install reference the deployment root and the
volumes' mountpoints, under `/var/lib/containers/storage/volumes/`, by
absolute path:

- `gateway-backup.timer`, `gateway-log-prune.timer`,
  `gateway-restore-drill.timer`, `gateway-smoke.timer`,
  `gateway-crowdsec-summary.timer`, `gateway-crowdsec-hub.timer`,
  `gateway-hardware-summary.timer`, `gateway-updates-summary.timer`,
  `gateway-health.timer` and `gateway-recursion.timer`.
- `gateway-backup-push.timer`, `gateway-offbox-verify.timer`,
  `gateway-standby-sync.timer`, `gateway-heartbeat.timer` and
  `gateway-reboot.timer`, when configured.
- `gateway-alert@.service`, when `ALERT_URL` is set.
- `/etc/logrotate.d/gateway-traefik`.
- `crowdsec-firewall-bouncer`.
- `keepalived`, when failover is on, whose `/etc/keepalived/keepalived.conf`
  and `dns-health.sh` are copies rendered and installed from the root, with a
  drop-in that keeps it from the OOM killer and starts it again when it ends.
  With failover off `failover-setup.sh` removes them.

Moving the deployment means re-running the installers, not editing the units.
The file `STANDBY_ADGUARD_CERT` names is outside the backup, which archives
`.env` alone, so a move or a restore onto a new card also means copying the
standby's `tls/adguard.crt` again (docs/07-standby.md §8 step 4).

- **The standby, a Pi Zero 2 W,** runs the directory `standby/`, checked out
  wherever the operator puts it (§5). Its systemd units name that checkout by
  absolute path. Its scripts install these as root:
  - `standby-watch.timer`, `standby-smoke.timer`, `standby-health.timer` and
    `standby-alert@.service`, plus `standby-heartbeat.timer` when its
    `HEARTBEAT_URL` is set.
  - keepalived, with `/etc/keepalived`.
  - an `/etc/nftables.conf` holding only `table inet standby`.
  - the networkd unit, and NetworkManager's unmanaged-devices and
    `dns=none` files.
  - `resolv.conf`, timesyncd and journald settings.
  - the boot-partition edits, which enable the memory controller and
    switch off the radios.

  Outside the repository are its router reservation, its pool exclusion and its
  switch port's VLAN membership (docs/05-router.md). Podman comes from Debian's
  archive at the floors in `../tools/host-packages.txt`, installed by its own
  packages step. **Nothing on it is backed up**, and nothing needs to be.
  Rebuild it with its `setup.sh`, then run `make standby-sync` from here. The
  sync's `last.json` still describes the old standby, but a rebuilt one holds
  only `adguard-setup.sh`'s seeds, which the sync recognises as freshly built
  and pushes over. If it refuses anyway, as it does when the standby lost only
  part of its settings or its blocklists changed with the rebuild, the first
  push is `make standby-sync FORCE=1` (docs/07-standby.md §6). Its state is its
  lean lists, six hours of query log and a day of statistics, all disposable.
  Its `.env` holds only its own AdGuard account, ntfy topic and healthchecks
  ping URL. A rebuild generates a new AdGuard password and a new certificate, so
  `STANDBY_ADGUARD_PASSWORD` here, and the file `STANDBY_ADGUARD_CERT` names,
  must be updated with them before that first push.

- **The Proxmox host** is optional: the estate has none while `PROXMOX_HOST` and
  its guests' addresses are empty (docs/08-proxmox.md §13). When present, it
  holds configuration this repository cannot render or validate: its static
  address and default route, its resolvers and the DMZ guests' VLAN tags.
  docs/08-proxmox.md has each of them and the checks that re-verify them after
  a reinstall or a major upgrade. `scripts/proxmox-host.sh` writes and checks
  over SSH the VLAN-aware `vmbr0` that carries VLAN 20, and with `--firewall`
  the firewall's `management` set and `local_network` alias.
- **The edge router** holds configuration this repository cannot render or
  validate: the one WireGuard forward, the advertised resolver, VLAN 20's port
  membership and the static route to the DMZ. It is documented in
  docs/05-router.md and re-verified by hand, particularly after a firmware
  update or an Omada re-adoption, either of which can re-push defaults.
- **The Omada EAP723**, which takes over from the downstream access point, and
  the Omada managed switch are adopted by the Omada controller on the apps VM
  (docs/decisions.md, An Omada controller for the access point and the
  switch). The EAP723's SSIDs, their VLANs and SSID isolation, its radios
  and the switch's port profiles are set there, outside this repository, and
  the controller's own backups hold them. docs/10-work-devices.md §5 holds the
  access point's settings and §12 the re-checks, and docs/11-vr-streaming.md
  §2 the household SSID's radio, which the Quest streams SteamVR over.
  docs/06-segments.md §3 covers the downstream router until it retires.
- **The IoT access point** (the spare TP-Link Wi-Fi router) is one more. It
  holds its mode and radio settings, backed up by no one, and the router holds
  the IoT network, its port membership and its three rules. docs/09-iot.md is
  the procedure, §6 the switch's profiles, §10 the proof and §12 the re-checks.
- **Cloudflare** holds `WG_HOST`'s record, DNS-only and never proxied, with no
  address record under `DOMAIN`, and the two scoped tokens, one for DNS-01 and
  one for the DDNS updater (docs/01-install.md, Post-install). With the email
  aliases on, it also holds `EMAIL_ALIAS_DOMAIN`'s Email Routing, its rules, the
  verified mailbox and a third token, which `make email` keeps to `.env`
  (docs/01-install.md, Email aliases). With password recovery on as well, it
  holds that domain's Email Sending, each member's address as a destination
  and a fourth token, which Authentik's worker reads from a file to send
  through Cloudflare's relay (docs/01-install.md, Password recovery by email).
- **healthchecks.io** holds one check for the Pi and one for the Zero,
  `gateway heartbeat` and `standby heartbeat`, each alerting outside the house.
  Setup makes each from a read-write key used once (docs/01-install.md, Being
  told when the Pi goes quiet).
- **The off-box storage**, when configured, holds the bucket and the key the
  push uses, scoped as docs/01-install.md sets out (Copying it off the device).

Physical prerequisite: a **managed switch** carrying VLAN 20 tagged to the Pi
and the Proxmox host. Without it the DMZ is not a boundary, because any host
can assign itself a DMZ address, and there is no software substitute. Here
the ER7206 is that switch, in standalone mode. The Pi and the Proxmox host
hold two of its four LAN-capable ports, and the main Wi-Fi router and the
Omada managed switch's uplink hold the others, neither of them ever a member
of VLAN 20 (docs/05-router.md §4). A controller cannot hold VLAN 20 to two
ports, so adopting the router still waits for a managed switch beside it.
The Omada switch sits beyond the router and is not that switch.
