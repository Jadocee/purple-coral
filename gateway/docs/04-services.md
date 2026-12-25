# Backend services

## Forwarding to Proxmox

Each backend on the Proxmox host has a routes file of its own under
`config/templates/traefik/dynamic/`. The host's own UI, `pve`, has
`proxmox.yaml.tmpl`. The VMs that serve have `media.yaml.tmpl`, `apps.yaml.tmpl`
and `personal.yaml.tmpl`. After editing one, re-run
`../tools/stack.sh . restart config-render traefik` or `make reload`. Each
backend is a router plus a service, with an active health check on every route
but the media VM's, where only Jellyfin's and qui's have one, and none for a
service whose profile is off (below). Two backends serve HTTPS, under
certificates they make for themselves. Proxmox's, on 8006, is held to the host's
own CA once `make proxmox-host` has stored it ([08-proxmox.md](08-proxmox.md)
§6). Omada's, on 8043, is taken unchecked, through `serversTransport: insecure`.

A route to a VM that exists is four edits:

1. The router and service in that VM's file, both named for the sibling's
   service as its stacks name it, on the chain the VM's routes use.
2. Its provider, application and binding in
   `config/static/authentik/blueprints/access.yaml`, with the provider added to
   the outpost's list there. Bind it as its chain requires: `gateway-admins`
   alone on `chain-admin`, `personal` alone on `chain-personal` and
   `chain-personal-map` and none on `chain-household`.
3. A monitor in `config/templates/uptime-kuma/monitors.yaml.tmpl`, keyed by the
   same name, asking the path the service's healthcheck asks, at the port the VM
   publishes.
4. On the VM, the publish itself.

Without the provider the route answers 404. `make validate` fails until every
half exists and, with the VM's directory beside this one, until both directories
agree.

A further VM is more. Make these edits in one change:

1. Add its `VM_*_HOST` to `.env.example`.
2. Add it to `scripts/render.sh`'s `VARS`, and to the loop there that derives
   `VM_HOSTS` and `VM_CLIENT_IPS` from the VMs set.
3. Add it to `config-render`'s environment in `stacks/core.yaml`, with `:-`.
4. Add it to the `vms` array in `scripts/validate.sh` and to
   `scripts/dmz-setup.sh`'s loop.

`gateway.nft`'s `vm_hosts` and `recovery-refused`'s `ClientIP` list then follow
from `render.sh`. `vm_hosts` drops the VMs from sshd and wg-easy's API, and lets
Dozzle's bridge reach their 7007 and 2375. `make validate` fails the VM lists
out of step (AGENTS.md invariant 15).

Then give it what every VM has:

- its own routes file, its first line `# requires:` on its address
- its monitor group and profile variable
- a tile under Homepage's Servers group and one under Updates, each in a block
  on its address
- its checkout's check in `scripts/updates-summary.sh`

Each address is optional, and a VM left out is in none of it
([08-proxmox.md](08-proxmox.md) §13). The VM needs no line in `forward`. A VM
that admits only `${PI_LAN_IP}` would admit every WireGuard peer with it, but
`forward` already drops `wg0` to every private address, every VM included
(below).

Because Traefik terminates TLS at the Pi, VM services stay HTTP-only on the LAN
and are never published by the Proxmox host.

### What reaches Proxmox, and what Proxmox reaches

`${PROXMOX_HOST}` is an ordinary LAN member: its default route is
`${ROUTER_IP}`, not the Pi. The two directions have different answers, and the
second is easy to assume from the first.

**Inbound, from outside the house: only through WireGuard.** The router forwards
one thing, WireGuard, to `${PI_LAN_IP}` (docs/05-router.md §3). `${DOMAIN}`
publishes no records, so from the internet `pve.${DOMAIN}` does not even
resolve. A peer reaches `pve.${DOMAIN}` as Traefik routes it, on `chain-admin`.
It does so only from an administrator's own peer in `WG_ADMIN_SUBNET`. It
reaches nothing at `${PROXMOX_HOST}` directly, since `forward` drops `wg0` to
every private address, the host included (below, and docs/08-proxmox.md §8).
That is the tunnel, and it is the only path in.

**Outbound, from Proxmox to the internet: via the router, not the Pi.** Its
egress never crosses the Pi. That is AGENTS.md §2's design rather than an
oversight (making the Pi the LAN's router puts every LAN↔WAN packet through one
1 GbE interface twice), and three things follow from it. AdGuard is *advertised*
to Proxmox and not enforced. CrowdSec never sees Proxmox's egress, and the host
bouncer cannot police it. And pointing Proxmox's default route at the Pi would
not route its traffic through the Pi. It would drop it: `gateway.nft`'s
`forward` chain accepts no `${LAN_IF}` → `${LAN_IF}` traffic, and its policy is
drop.

The media VM's download clients are the exception in the other direction: they
egress only through gluetun's tunnel to the commercial provider (below), which
is not the Pi either. Jellyfin egresses via the router like its host. The only
egress "via the Pi" is Squid, opt-in, on `${PI_LAN_IP}:3128`, for package
fetching (docs/02-networking.md). It is a proxy a VM is pointed at, not a
tunnel. Nothing enforces it.

**If Proxmox's egress should be forced through the Pi**, the design already
holds the construct: the DMZ. A host on VLAN `${DMZ_VLAN_ID}` is routed and
masqueraded by the Pi, and `gateway.nft`'s two DNS drops enforce AdGuard on it.
Moving the Proxmox *host* there is a topology decision, not a setting. It
carries the Pi-routed costs docs/06-segments.md §2.5 tabulates (the Pi becomes a
packet single point of failure for the whole virtualisation estate, and every
byte crosses one interface twice), plus three of its own. LAN→Proxmox management
then crosses the Pi (permitted, "LAN administers the DMZ"). `DMZ → LAN drop`
stops Proxmox reaching any LAN storage. Every VM bridged to `vmbr0` moves with
the host unless re-bridged. It is recorded rather than done, because it has
lockout potential and the trade is the operator's.

Verify the direction that *is* enforced, from a phone on mobile data with
WireGuard off, by name, not a remembered address:

```bash
dig +short pve.${DOMAIN} @1.1.1.1                       # nothing: the private zone publishes no records
nc -vz -w3 "$(dig +short ${WG_HOST} | tail -n1)" 8006   # must FAIL: nothing forwards to Proxmox
nc -vz -w3 "$(dig +short ${WG_HOST} | tail -n1)" 443    # must FAIL: nothing forwards to Traefik either
```

On the router, the NAT / Virtual Server list has exactly the one row of
docs/05-router.md §3, which does not name `${PROXMOX_HOST}`. And on Proxmox
itself, `ip route show default` names `${ROUTER_IP}`: the outbound premise
confirmed false by reading it, rather than assumed either way.

## The media VM

The media VM runs [media/](../../media), a directory of its own. Its README and
docs are the reference for what runs there and why. This section is the
gateway's half of the contract.

Its download clients egress through a commercial VPN provider, which is
unrelated to the inbound WireGuard on the Pi. The two never interact: peers
connect in to the Pi, while the VM's tunnel connects out to the provider.

```mermaid
flowchart TB
  CLIENT(["LAN client"]) -->|"https, *.${DOMAIN}"| TRAEFIK
  PEER(["WireGuard peer"]) -->|"https, *.${DOMAIN}"| TRAEFIK
  PEER -.->|"straight to ${VM_MEDIA_HOST}"| DROP(["dropped in the Pi's forward chain,<br/>SSH included"])

  TRAEFIK["Traefik on the Pi<br/>chain-internal-sameorigin: media<br/>chain-internal: requests, music<br/>chain-household: mediahub<br/>chain-personal-vm: ollama<br/>chain-admin: every other media route"] -->|"${VM_MEDIA_HOST}:port,<br/>from ${PI_LAN_IP}"| VMFW
  DOZ["Dozzle on the Pi, from gw_dozzle"] -->|"${VM_MEDIA_HOST}:7007,<br/>from ${PI_LAN_IP}"| VMFW

  subgraph VM["media VM: media/"]
    direction TB
    VMFW["its nftables: the published ports<br/>admit ${PI_LAN_IP} alone"]
    NS["gluetun's namespace: qBittorrent, SABnzbd, slskd,<br/>Prowlarr, the *arrs, FlareSolverr, autobrr,<br/>and Dispatcharr with its Celery, Postgres and Valkey"]
    DIRECT["media_direct:<br/>Jellyfin, Seerr, Aurral, Audiobookshelf,<br/>Profilarr and Tdarr"]
    INGRESS["media_ingress:<br/>Homarr, Jellystat, qui, Ollama and Dozzle's agent"]
    VMFW --> NS
    VMFW --> DIRECT
    VMFW --> INGRESS
  end

  NS ==>|"WireGuard, the only way out"| PROV(["commercial VPN provider"])
  DIRECT --> NET(["the internet, and DNS_SERVERS at home"])
  DIRECT -.->|"Jellyfin's, Aurral's and Audiobookshelf's sign-in"| AUTH(["Authentik, on the Pi's 443"])
  INGRESS -.->|"Homarr's sign-in, and nothing else"| AUTH
```

| Concern | The gateway | media/ |
|---|---|---|
| Routes | `config/templates/traefik/dynamic/media.yaml.tmpl`: Jellyfin on `chain-internal-sameorigin`, `chain-internal` framed by its own origin for its sign-in, with its first-run API refused by `jellyfin-refused` ahead of it, Seerr on `chain-internal`, Aurral on `chain-internal` with its onboarding refused by `aurral-refused` ahead of it and its Subsonic API on `aurral-subsonic`, which writes no access log, Audiobookshelf on `chain-internal` with its `/init` refused by `audiobookshelf-refused` ahead of it and each request with a token in its query on `audiobookshelf-token`, which writes no access log, Homarr on `chain-household`, whose provider in `access.yaml` is unbound like the DMZ API's, with its MCP endpoints and any request carrying an API key refused by `homarr-refused` ahead of it, Ollama's API on `chain-personal-vm`, the personal VM's address alone, for its Inbox Zero, while `VM_PERSONAL_HOST` is set, every other UI on `chain-admin`, whose providers and `gateway-admins` bindings are in `access.yaml` | publishes each on `${VM_MEDIA_HOST}` and nowhere else |
| Who reaches a published port | Traefik, and Dozzle for the agent's 7007, each as `${PI_LAN_IP}` | its firewall admits `${PI_LAN_IP}` alone, SSH from `${ADMIN_SUBNET}` too |
| WireGuard peers | `forward` drops `wg0` to every private address, `${VM_MEDIA_HOST}` and SSH included | cannot tell a peer from Traefik: both arrive as `${PI_LAN_IP}` |
| Names | AdGuard's `*.${DOMAIN}` rewrite sends every name to the Pi, and nothing else resolves them | the VPN namespace resolves through its tunnel, and `media_direct` through `DNS_SERVERS`, the Pi's AdGuard by default. `media_ingress` and the internal networks resolve container names alone, so Homarr and qui pin `auth.${DOMAIN}` to `${PI_LAN_IP}` |
| Sign-in | Authentik at `auth.${DOMAIN}`, on `chain-identity`, which admits `${VM_MEDIA_HOST}` as a LAN address. Every login presents a second factor | Jellyfin's SSO plugin exchanges its code from Jellyfin's pinned `172.30.1.96`, Aurral from its pinned `172.30.1.97`, Audiobookshelf from its pinned `172.30.1.98`, Homarr from its pinned `172.30.2.75` and qui from its pinned `172.30.2.76`, the five addresses the VM's firewall lets reach the Pi's 443 |
| Jellyfin's client | `access.yaml` declares it (client ID `jellyfin`, the redirect to `media.${DOMAIN}`, `jellyfin-users` and `jellyfin-admins`) with `JELLYFIN_OIDC_CLIENT_SECRET` as its secret. `make invite` adds people to `jellyfin-users`, unless given other groups marked for invitations | `JELLYFIN_SSO_CLIENT_SECRET` holds the same value, and the gateway's `make validate` compares the two |
| Homarr's client | `access.yaml` declares it (client ID `homarr`, the redirect to `mediahub.${DOMAIN}/api/auth/callback/oidc`, upstream's `openid` and `profile` scopes and no e-mail, `jellyfin-users` and `gateway-admins`) with `HOMARR_OIDC_CLIENT_SECRET` as its secret | `HOMARR_SSO_CLIENT_SECRET` holds the same value and `config/static/homarr/dashboard.yaml` names the same two groups. `AUTH_OIDC_ISSUER` names the application `homarr`. The gateway's `make validate` compares all three |
| qui's client | `access.yaml` declares it (client ID `qui`, the redirect to `qbit.${DOMAIN}/api/auth/oidc/callback`, upstream's `openid` and `profile` scopes and no e-mail, `gateway-admins` alone) with `QUI_OIDC_CLIENT_SECRET` as its secret. `qbit.${DOMAIN}` forwards to qui while it answers its health check, and to qBittorrent's own page otherwise | `QUI_SSO_CLIENT_SECRET` holds the same value. Its issuer is the client's application and its return address one the client allows, which the gateway's `make validate` compares |
| Aurral's client | `access.yaml` declares it (client ID `aurral`, the redirect to `music.${DOMAIN}/sso/callback`, the `openid` and `profile` scopes and no e-mail, `jellyfin-users`, `jellyfin-admins` and `gateway-admins`) with `AURRAL_OIDC_CLIENT_SECRET` as its secret | `AURRAL_SSO_CLIENT_SECRET` holds the same value. Its issuer is the client's application, its return address the one the client allows, its sign-out page the client's end-session page, the groups it admits the client's and its administrators `gateway-admins` alone, which the gateway's `make validate` compares |
| Audiobookshelf's client | `access.yaml` declares it (client ID `audiobookshelf`, the redirects to `audiobooks.${DOMAIN}/auth/openid/callback` and `/auth/openid/mobile-redirect`, the `openid`, `profile` and `audiobookshelf_role` scopes and no e-mail, `jellyfin-users`, `jellyfin-admins` and `gateway-admins`, the last its administrators by that role) with `AUDIOBOOKSHELF_OIDC_CLIENT_SECRET` as its secret | `AUDIOBOOKSHELF_SSO_CLIENT_SECRET` holds the same value. `scripts/audiobookshelf.sh` names the client's application and reads its roles from `audiobookshelf_role`, and Audiobookshelf returns to the two addresses the client allows, which the gateway's `make validate` compares |
| Monitoring | Uptime Kuma asks each service at its published port, as `${PI_LAN_IP}` like Traefik, on the path its own healthcheck asks. An optional one only while its profile is in `MEDIA_PROFILES` | `COMPOSE_PROFILES`, which `MEDIA_PROFILES` copies. The monitors are keyed by its service names |
| Dashboard | the Jellyfin tile under Servers, asking what its monitor asks. Jellyfin runs under no profile, so its status is the VM's. The Media VM tile under Updates names its pins with a release three days old, from the checkout `make validate` compares | its `check-tags.sh`, which the Updates group runs there with `--json` and `--min-age 3` |
| Live logs | Dozzle reads the VM's containers through its agent at `${VM_MEDIA_HOST}:7007`, which `DOZZLE_REMOTE_AGENTS` names while `MEDIA_PROFILES` names `logs`. It dials from `gw_dozzle`, whose only way out is the VMs' 7007 and 2375, and the two authenticate each other with the pair in `DOZZLE_AGENT_CERT` and `DOZZLE_AGENT_KEY`. The `dozzle-agent` monitor asks its port | `dozzle-agent`, under the `logs` profile, on the gateway's Dozzle release, holding the same pair in its `.env`, and reaching Podman's API through a socket proxy that refuses every write |
| Shared values | `DOMAIN`, `VM_MEDIA_HOST`, `PI_LAN_IP` and `ADMIN_SUBNET`, with `MEDIA_SSO_SEED` | the same values, the seed as `SSO_SEED` and each client secret as `<APP>_SSO_CLIENT_SECRET`, all carried by this Pi's `make vm-env` into the VM's `make env-import` |

Jellyfin stays out of the tunnel: it needs to be reachable and serve at line
rate. Sending playback through a commercial VPN would be pointless and slow.

`make validate` checks the routes, the monitors, the shared values and the three
clients against a sibling directory (`../media`, or `MEDIA_REPO`), as it does
for every VM ([Each VM against its checkout](#each-vm-against-its-checkout)). It
also walks `forward` from `wg0` to every VM on every port, SSH among them. It
fails on any rule that admits one.

### Why the peer drop is here

The firewall masquerades peer traffic out of `${LAN_IF}`, so a peer that
connects to `${VM_MEDIA_HOST}` directly arrives as `${PI_LAN_IP}`: the one
address the VM admits, because it is Traefik's. Only this Pi still sees the
peer's own address, on `wg0`, before the masquerade, so this is the one place a
peer can be told from a route. Without the drop, every peer would reach every
media UI past `chain-admin`, and the apps' own logins would be all that stood in
the way. SSH is dropped as well: the VM admits SSH from `${PI_LAN_IP}`, so a
peer masqueraded to that address would reach it with a key on a phone and no
second factor. A shell from away is Proxmox's console, through `chain-admin` on
an administrator's own peer (docs/02-networking.md, Administering from away).
The drop is not one rule per VM: `forward` drops `wg0` to every private address,
so the apps VM at `${VM_APPS_HOST}`, the personal VM at `${VM_PERSONAL_HOST}`
and any VM added later are held the same way, without a line of their own.

The optional services are profiles of the VM's stacks, which this repository
cannot see, so every one has its route here. A route whose service is off
answers 502 rather than reaching anything else. Its monitor and its health check
are another matter: for a service that is off the one would be down for good, and
Traefik would log the other's failure every 30 seconds. So each waits for its
profile in its VM's copy of `COMPOSE_PROFILES` here (`MEDIA_PROFILES` for the
media VM's, `APPS_PROFILES` and `PERSONAL_PROFILES` for the others', each read
for its own monitor group alone). `make validate` compares that copy with the
checkout's `COMPOSE_PROFILES` when it has a `.env`, and the profile and path of
each monitor and health check with the service it asks.

### Placement: resolved

**The media VM stays on the LAN, reached from outside over WireGuard**, with
Jellyfin on `chain-internal-sameorigin`, Seerr on `chain-internal`, Homarr on
`chain-household` and every other UI on `chain-admin`. A media stack wants LAN
storage, and the DMZ policy drops DMZ → LAN. Placing it in the DMZ would force
storage onto a virtual disk or a passthrough controller to avoid punching an
SMB/NFS hole through the boundary, and would publish nothing: the DMZ answers
the LAN and WireGuard peers only, like every route.

Consequences, accepted deliberately:

- Jellyfin is not on the public internet. Remote playback goes over the VPN,
  which is the way in, not the login: Jellyfin signs every client in itself,
  through Authentik by its SSO plugin or by Quick Connect, and Traefik puts no
  forward auth in front of it.
- Jellyfin's **Known proxies** must hold `${PI_LAN_IP}`, or its logs and
  session list attribute every client to the Pi. The media VM's `seed` step
  sets it.
- No router splits Jellyfin by path, but for `jellyfin-refused`, which refuses
  its first-run API. An exempted prefix would exist only to let non-browser
  clients past forward auth, and Jellyfin's chain has none to get past. Each
  such prefix would be trusted to the application and liable to drift between
  releases.
- Making Jellyfin public would reverse a decision, not edit one
  (docs/decisions.md, Nothing is public but WireGuard). Moving the VM to the DMZ
  would not do it. Its Authentik sign-in is already in place. Do not reach for
  forward auth: it will break every client that is not a browser.

## The apps VM

The apps VM runs [apps/](../../apps):
the household's browser utilities, and the Omada controller for the access point
and the switch. Its README and docs are the reference for what runs there and
why. This is the gateway's half of the contract.

Every route but the controller's is on `chain-household`, IT-Tools' on its
variant that lets a page of its own frame it (AGENTS.md §4). Each of their
applications in `access.yaml` is bound to no group. The utilities are the whole
household's, so anyone who can sign in passes, and `make invite` names them
among the routes an invitation opens. Most have no sign-in of their own, so
forward auth is what keeps them from every appliance on the LAN (AGENTS.md §4).
The controller holds every Wi-Fi passphrase and every switch port's VLANs, so
its route is on `chain-admin-sameorigin`, `chain-admin` framed by its own origin
for its report export, and its application is bound to `gateway-admins`
(docs/decisions.md, An Omada controller for the access point and the switch).

| Router, monitor and service | Host | Published (host:container) | Health path | Profile |
|---|---|---|---|---|
| `searxng` | `search.${DOMAIN}` | `8080:8080` | `/healthz` | none |
| `bentopdf` | `pdf.${DOMAIN}` | `8081:8080` | `/` | none |
| `it-tools` | `tools.${DOMAIN}` | `8082:8080` | `/` | none |
| `cyberchef` | `chef.${DOMAIN}` | `8083:8080` | `/` | none |
| `privatebin` | `paste.${DOMAIN}` | `8084:8080` | `/` | `paste` |
| `convertx` | `convert.${DOMAIN}` | `8085:3000` | `/healthcheck` | `convert` |
| `changedetection` | `watch.${DOMAIN}` | `8086:5000` | `/` | `watch` |
| `omada` | `omada.${DOMAIN}` | `8043:8043`, over HTTPS | `/api/info` | `omada` |

| Concern | The gateway | apps/ |
|---|---|---|
| Routes | `config/templates/traefik/dynamic/apps.yaml.tmpl`: the eight above, on `chain-household` but for IT-Tools, on `chain-household-sameorigin`, the same chain framed by its own origin, and the controller, on `chain-admin-sameorigin` over HTTPS to its own certificate. Each forward-auth application's slug is the host's first label, and each is unbound but the controller's | publishes each on `${VM_APPS_HOST}` and nowhere else, in short syntax |
| Who reaches a published port | Traefik, as `${PI_LAN_IP}` | its firewall admits `${PI_LAN_IP}` alone, SSH from `${ADMIN_SUBNET}` too, and `OMADA_DEVICES` to the controller's own ports |
| WireGuard peers | `forward` drops `wg0` to every private address, `${VM_APPS_HOST}` included | cannot tell a peer from Traefik |
| Sign-in | forward auth alone. No OpenID client returns to this VM. ConvertX's route must carry it, as ConvertX asks no sign-in of its own | ConvertX's first account and changedetection.io's password, each made from `.env` as the app comes up, so no member who passes forward auth claims either |
| Monitoring | each service at its published port, on the path its healthcheck asks. PrivateBin, ConvertX, changedetection.io and the controller only while `paste`, `convert`, `watch` and `omada` are in `APPS_PROFILES`, which ships empty | `COMPOSE_PROFILES`, which `APPS_PROFILES` copies. The monitors are keyed by its service names |
| Dashboard | the SearXNG tile under Servers, asking what its monitor asks. SearXNG runs under no profile, so its status is the VM's. The Apps VM tile under Updates names its pins with a release three days old, from the checkout `make validate` compares | its `check-tags.sh`, which the Updates group runs there with `--json` and `--min-age 3` |
| The access log | the `searxng` router writes none, since every search is in its URL (docs/decisions.md, SearXNG's router writes no access log) | SearXNG searches by GET and logs no queries itself |
| Shared values | `DOMAIN`, `VM_APPS_HOST`, `PI_LAN_IP`, `ADMIN_SUBNET` | the same names, holding the same values |

One of the utilities loses a feature, accepted rather than worked around
(docs/decisions.md, IT-Tools is framed by its own origin). SearXNG loses its
OpenSearch one-click add and suggestions to forward auth, so add the engine by
hand as `https://search.${DOMAIN}/search?q=%s`. IT-Tools' visual subnet
calculator, which frames a page of its own, draws, since its route is on
`chain-household-sameorigin`. That chain sends `X-Frame-Options: SAMEORIGIN`, as
Jellyfin's does, where every other route sends `DENY`.

## The personal VM

The personal VM runs [personal/](../../personal): the couple's budget,
investments, subscriptions, bookmarks, contacts, workouts, food diary and where
they have been. Its README and docs are the reference for what runs there and
why. This is the gateway's half of the contract.

Every route but `opennutrition-integration`, `bills` and `dawarich-api` is on
`chain-personal`, which admits the same range as `chain-household` in the same
way. Dawarich's pages are on `chain-personal-map`, the same chain with a policy
of what the pages may load behind it (docs/decisions.md, Dawarich, and what its
pages may ask of others). Every application on either is bound to the group
`personal` alone (AGENTS.md §4 and invariant 14). Being in the household does
not open the couple's finances. An invitation puts an account in
`jellyfin-users`, or in other groups marked for invitations, and never in
`personal`. That group is given by hand, and holds no administrator unless one
is added by hand like the other partner.

Each of the apps but openNutrition also signs each partner in through Authentik
itself, by an OpenID client of its own bound the same way, so each partner has
an identity of their own inside the app. Forward auth stays in front all the
same, because what each app leaves open to a first visitor is reached only
through it:

- Actual's password bootstrap, when its first start could not reach Authentik
- Wallos's registration, open until it holds an account, which the VM's setup
  makes at once
- openGym's passkey sign-in, which its OpenID-only setting keeps for an
  administrator
- Inbox Zero's sign-up through Google's own sign-in, kept for a sign-in
  through Authentik that fails, which its list of the couple's addresses alone
  holds
- what Dawarich shares by a link, a month or a trip, which asks whoever opens
  it for no account

openNutrition has no OpenID sign-in at all. Behind forward auth each partner
signs in to an account of their own there, the first made its admin and the
second by that admin's invite, which works once.

Some routes are refused outright, with Traefik's own 418 ahead of the app's
route:

- `ghostfolio-refused`: Ghostfolio's token sign-in, its anonymous sign-up and
  the two routes that issue an account a new token (docs/decisions.md,
  Ghostfolio's token sign-in and every route that makes a token are refused).
- `inbox-zero-refused`: Inbox Zero's webhooks and scheduled routes, which only
  the VM's relay calls, on the stack's own network. It also refuses the routes
  of the features Inbox Zero runs without: Microsoft's mail, the chat and MCP
  integrations, the external API, single sign-on, digests, reminders, meeting
  briefs, booking links and billing (docs/decisions.md, Inbox Zero's webhooks,
  schedules and unused features are refused).
- `nametag-refused`: Nametag's scheduled calls, which only the VM's timer makes,
  inside its container. It also refuses Nametag's maintenance call, its billing,
  its native apps' sign-in and its password routes (docs/decisions.md, Nametag's
  scheduled, billing, app and password routes are refused).
- `opennutrition-refused`: openNutrition's AI settings, which outrank the VM's
  `AI_PROVIDER=none` once saved, and its sign-in by one-time code for another
  device, which serves its phone apps alone (docs/decisions.md, openNutrition's
  AI settings and device sign-in are refused).
- `dawarich-refused`: Dawarich's first-run page, `/setup`, in every form, which
  makes whoever opens it first the administrator, each change at the account's
  own address in the API, where a key alone deletes the account, and every other
  request with a key that the next section does not list.

Three routes skip forward auth on purpose. `opennutrition-integration` serves
openNutrition's pairing redeem and summary, by their exact paths and methods,
on `chain-internal`, so the LAN and the tunnel alone. openGym's web app calls
both from the partner's browser, across origins and with no cookie, so forward
auth would answer each with a redirect no fetch follows. Each takes
openNutrition's own credential alone, a one-time code or a token that reads the
day's totals and nothing else, and answers openGym's origin alone
(docs/decisions.md, openNutrition's routes for openGym's web app skip forward
auth).

The bills' calendar skips it too. `bills`, in `personal-polled.yaml.tmpl`,
passes one path alone, `/<64 hexadecimal characters>/bills.ics`, on
`chain-internal`. `bills-refused` answers every other path on its host with
Traefik's own 418, a mistyped address among them, which no router would take
and Traefik would log in full. Neither writes an access log. A phone's
calendar subscribes with no cookie and follows no sign-in, so the address is
the credential.
The file is not one of the guests', so the route carries no `wake`, and the
waker counts none of its requests: a phone's refresh overnight neither keeps
the Proxmox host up nor wakes it (docs/decisions.md, A route devices poll
wakes nothing).

The third is `dawarich-api`, beside `bills` in the same file, where the couple's
phones send Dawarich where they have been (below, The one API that passes the
sign-in).

| Router, monitor and service | Host | Published (host:container) | Health path | Profile | Sign-in through Authentik |
|---|---|---|---|---|---|
| `actual` | `budget.${DOMAIN}` | `5006:5006` | `/health` | none | client `actual`, returning to `/openid/callback` |
| `ghostfolio` | `wealth.${DOMAIN}` | `3333:3333` | `/api/v1/health` | none | client `ghostfolio`, returning to `/api/auth/oidc/callback` |
| `wallos` | `subs.${DOMAIN}` | `8282:80` | `/health.php` | none | client `wallos`, returning to `/index.php` |
| `linkding` | `links.${DOMAIN}` | `9090:9090` | `/health` | none | client `linkding`, returning to `/oidc/callback/` |
| `opengym` | `gym.${DOMAIN}` | `8383:8080` | `/api/health` | `gym` | client `opengym`, returning to `/api/oidc/callback` |
| `inbox-zero` | `inbox.${DOMAIN}` | `8484:3000` | `/api/health` | `inbox` | client `inbox_zero`, application `inbox-zero`, returning to `/api/auth/sso/callback/authentik` |
| `nametag` | `circle.${DOMAIN}` | `8585:3000` | `/api/health` | `circle` | client `nametag`, returning to `/api/auth/callback/oidc` |
| `opennutrition` | `nutrition.${DOMAIN}` | `8686:3000` | `/api/v1/health` | `nutrition` | none: openNutrition's own accounts, behind forward auth |
| `dawarich` | `places.${DOMAIN}` | `8888:3000` | `/api/v1/ready` | `places` | client `dawarich`, returning to `/users/auth/openid_connect/callback` |
| `bills` | `bills.${DOMAIN}` | `8787:8080` | `/health` | `bills` | none: its secret address, on `chain-internal` |

Two routers beside `dawarich` answer on its host, with its monitor. The page
that shows a partner their phone's key is `dawarich-key`'s, on plain
`chain-personal`, since Dawarich answers it with a policy of its own that runs
no script, and Traefik would set the pages' over it. `dawarich-api` is the
phones', and has a service of its own in its file, as the waker counts by
service.

Wallos's `/health.php` is the image's own healthcheck. openGym's `/api/health`
passes through its nginx to its server, which answers 503 while it cannot write
its data. Inbox Zero's `/api/health` answers 200 while its server
runs, and asks its database only for a header the VM's own check sends.
Nametag's and openNutrition's answer 200 only while their databases do, and
Dawarich's only while its database and its cache do. Dawarich answers by its own
name alone and only as if by HTTPS: asked by another name it says 403, and
without `X-Forwarded-Proto: https` it redirects, which Traefik would take for
well. So Traefik's checks and the monitor send both, and only 200 passes.

None of Inbox Zero's, Nametag's, openNutrition's and Dawarich's routes writes an
access log. Inbox Zero's paths name the couple's correspondents, and Google's
sign-in returns a code through them. Nametag's name the people the couple knows,
and openNutrition's carry the days of the diary and what the couple eats.
Dawarich's carry the days and places looked at, and a phone's may carry its key.

| Concern | The gateway | personal/ |
|---|---|---|
| Routes | `config/templates/traefik/dynamic/personal.yaml.tmpl`: each above but `bills` on `chain-personal`, `dawarich` on `chain-personal-map`, `dawarich-key` on `chain-personal`, and `opennutrition-integration` on `chain-internal`. `personal-polled.yaml.tmpl`: `bills`, the bills' calendar, for its one secret path, and `dawarich-api`, for what the phones ask with a key, both on `chain-internal` with no `wake`, so neither a refresh nor an upload wakes the host. `ghostfolio-refused`, `inbox-zero-refused`, `nametag-refused`, `opennutrition-refused` and `dawarich-refused` are on `chain-internal`, Traefik's own 418 for the routes refused above. Each forward-auth application, named `<App> forward auth` and hidden from Authentik's library where a client stands for it, admits `personal` alone | publishes each on `${VM_PERSONAL_HOST}` and nowhere else, in short syntax |
| Who reaches a published port | Traefik, as `${PI_LAN_IP}` | its firewall admits `${PI_LAN_IP}` alone, SSH from `${ADMIN_SUBNET}` too |
| WireGuard peers | `forward` drops `wg0` to every private address, `${VM_PERSONAL_HOST}` included | cannot tell a peer from Traefik |
| The couple | the group `personal` in `access.yaml`, with no users, no parent and no child: membership is given by hand under Directory, Groups | nothing |
| OpenID clients | `access.yaml` declares one for each app above but openNutrition and the calendar: confidential, each ID its application's slug, `inbox-zero` for `inbox_zero`, `authorization_code` alone, one strict redirect URI on its route, the self-signed signing key, bound to `personal` alone, each secret `<APP>_OIDC_CLIENT_SECRET`, which the `sso` step derives from `PERSONAL_SSO_SEED` where this `.env` holds none. Each secret is required | each app's `<APP>_SSO_CLIENT_ID` is fixed to its client's ID, and `<APP>_SSO_CLIENT_SECRET` holds this `.env`'s secret, which the VM's own `make reload` derives from the same seed. Its issuer is `https://auth.${DOMAIN}/application/o/<client ID>/`, trailing slash included |
| Scopes | upstream's `openid` and `profile`, and `Personal email`, whose `email_verified` is the account's attribute of that name, set by hand once the address is known to be the partner's. Wallos's client also maps `wallos`, whose `wallos_account` is `household` for members of `personal`, and openGym's maps `opengym`, whose `opengym_groups` lists `personal` for its members. Inbox Zero's maps `inbox_zero` in place of `Personal email`, whose `inbox_zero_email` is the account's address in lower case, given only where `email_verified` is `true` | Dawarich asks for `openid email profile`, and makes a new account with whatever address it is given, so the binding decides who has one. Wallos signs in with `OIDC_USER_IDENTIFIER=wallos_account` and `OIDC_SCOPES=openid email profile wallos`, so the couple share one Wallos account. openGym asks for `opengym` too, and makes a profile only for whom `opengym_groups` places in `personal`. Inbox Zero asks for `openid profile inbox_zero`, and refuses a sign-in without `inbox_zero_email` |
| The code exchange | Authentik at `auth.${DOMAIN}`, on `chain-identity`, which admits `${VM_PERSONAL_HOST}` as a LAN address | each client exchanges its code from the server, at a fixed container address its firewall lets reach the Pi's 443, with `auth.${DOMAIN}` pinned to `${PI_LAN_IP}` |
| Monitoring | each service at its published port, on the path its healthcheck asks. openGym is asked only while `gym` is in `PERSONAL_PROFILES`, Nametag while `circle` is, openNutrition while `nutrition` is and Dawarich while `places` is, as all four ship. Inbox Zero is asked while `inbox` is, and the bills' calendar while `bills` is, which both ship off | `COMPOSE_PROFILES=gym,circle,nutrition,places`, which `PERSONAL_PROFILES` copies. The monitors are keyed by its service names |
| Dashboard | the Actual Budget tile under Servers: Actual runs under no profile, so its status is the VM's. Its link answers `personal` alone, so an administrator outside it is refused there by design. The Personal VM tile under Updates names its pins with a release three days old, from the checkout `make validate` compares | its `check-tags.sh`, which the Updates group runs there with `--json` and `--min-age 3` |
| Shared values | `DOMAIN`, `VM_PERSONAL_HOST`, `PI_LAN_IP` and `ADMIN_SUBNET`, with `PERSONAL_SSO_SEED` | the same values, the seed as `SSO_SEED` and each client secret as `<APP>_SSO_CLIENT_SECRET`, all carried by this Pi's `make vm-env` into the VM's `make env-import` |

Forward auth costs the couple what it costs everyone, and more of it here. Every
app's API but Dawarich's answers anything but a browser with a sign-in page, so
linkding's browser extension and phone apps and Nametag's and openNutrition's
phone apps get one. No carve-out is made for any of them (docs/decisions.md, One
route alone is carved out of forward auth for a client that is not a browser).
openNutrition's two routes for openGym's web app are a browser's. A forward-auth
session lasts about an hour, so Actual or Ghostfolio left open across it stops
syncing until the page is reloaded (docs/decisions.md, Forward-auth sessions
keep Authentik's default of an hour).

Actual's sign-in ends at `/openid-cb?token=<session token>`, and Ghostfolio's at
`/<language>/auth/<session token>`. So neither router writes an access log, and
neither session reaches the local log or its archive (docs/decisions.md,
Actual's, Ghostfolio's and Inbox Zero's routers write no access log).

### The one API that passes the sign-in

Every other app here answers a phone's app with the sign-in page, and Dawarich's
API answers it. A tracker posts where it is from a pocket, with nobody there to
sign in, and one that cannot reach its server records nothing. So on
`places.${DOMAIN}` a phone's requests pass on a key, by a list of paths
(docs/decisions.md, A phone reaches Dawarich by its key, on a list of paths).
Its routers take a request in this order:

| Router | What it takes | Who answers |
|---|---|---|
| `dawarich-api` | what a phone's app sends and reads, by path and method, with a key, and `/api/v1/health` with none | Dawarich, with 401 for a key it does not know |
| `dawarich-refused` | `/setup`, every change at `/api/v1/users/me`, and any other request with a key | Traefik, with 418 |
| `dawarich-key` | `/settings/api_key`, which shows a partner their key | Dawarich, after the sign-in |
| `dawarich` | everything else | Dawarich, after the sign-in |

**The key.** Dawarich makes one for each account, 64 hexadecimal characters, and
shows it under **Account, API access**. A phone sends it as
`Authorization: Bearer <key>` or in the address, as `?api_key=<key>`. Sent in a
request's body or as a password, it is not seen here, and the request goes to
the sign-in. The route admits the LAN and WireGuard peers alone, so a phone
away from home sends through the VPN.

**What passes**, under `/api/v1/`:

| What | Requests |
|---|---|
| Uploads, by `POST` | `owntracks/points`, `overland/batches`, `traccar/points`, `points`, `visits` and `visits/batch` |
| A map and its lists, by `GET` | `points`, `tracks`, `visits`, `trips`, `places`, `areas`, `photos`, `tags/privacy_zones` and `countries/visited`, with what each says of one item |
| The account, by `GET` | `users/me`, `settings`, `settings/mobile`, `stats`, `insights`, `digests`, `maps/statistics`, `families/mine` and `families/locations` |
| With no key, by `GET` | `health`, which says that the server is up and its version |

`HEAD` passes wherever `GET` does.

**What an app here goes without.** Nothing on the list changes or deletes what
is there. An app gets a 418 where it saves a setting, deletes a point, edits a
visit or a place, shares with the family or asks for the cities visited. The
pages do all of it, behind the sign-in. The trackers' addresses are the ones
Dawarich documents for OwnTracks, Overland and Traccar Client, and an upload to
each was sent to Dawarich itself, through Traefik, in the form that app sends
(docs/records.md, Dawarich's routes). Of the community's app for Android, whose
source was read, all but its cities and its deleting of points passes.
Dawarich's own apps for iPhone and Android are closed. What they ask was not
seen, and no phone was tested. Where one shows an error, its own log, under
**Settings, Debug**, may name the path. Nothing here does, since the refusal is
not logged. A path that only reads can be added to the rule in
`personal-polled.yaml.tmpl` and to `PHONES` in `scripts/validate.sh`.

**What the key opens, and for how long.** Whoever holds it reads everywhere its
owner has been, and adds to it. It lasts until **Generate new API key**, beside
the key's own button, replaces it. Taking someone out of `personal` ends their
sign-in and not their phone's key: replace the key, or have Dawarich's
administrator delete the account, as well. That administrator can open every
member's key. Nothing counts wrong keys, which 256 random bits do not need.

**Where a key could be written down.** None of the four routers writes an access
log, nor does the redirect on port 80, and Traefik's own log held none when it
was read for one (docs/records.md). Two mistakes would still give a key away:

- An address that begins with `http://`. The phone sends its key in the clear
  before the redirect tells it to use HTTPS, and does so each time.
- A name under `${DOMAIN}` that no router takes, `place.` for `places.` say. It
  is answered 404 and logged in full, the key with it. Correct the name, then
  replace the key.

**What its pages call a public link**, to a live position, a trip or a month,
opens for members of `personal` alone, on the LAN or the VPN, as every page here
does.

The route carries no `wake`, so an upload neither holds the Proxmox host up nor
wakes it, and gets a 503 while the host sleeps. No other app gets a route like
this one for being convenient on a phone.

## The Renovate VM, and Renovate on the dashboard

The Renovate VM, `${VM_RENOVATE_HOST}`, runs renovate/ and nothing else:
Renovate, once a week. It serves nothing, so nothing here routes to it, and
`make validate` holds no directory to it but its key (below). It is a VM all the
same, in every list of them (AGENTS.md invariant 15). `gateway.nft` drops it
from sshd and wg-easy's API. `recovery-refused` refuses it the recovery tools,
since it reads the registries' answers with a token that pushes to the branch
every host deploys. Uptime Kuma asks whether its SSH answers, the one thing that
notices the VM off.

**The Updates group's two Renovate tiles** say how its last run went and
when, when it runs next, how many pull requests it has open and how many
major moves its dashboard issue holds for approval, then the open pull
requests themselves. `scripts/updates-summary.sh`, every six hours with the
rest of the group, reads them from the VM over SSH:

| Part | Where | What it holds |
|---|---|---|
| `RENOVATE_STATUS_KEY` | this `.env`, made by `make renovate-key` | an ML-DSA-44 key joined to Ed25519, post-quantum, the base64 of its OpenSSH file. The backup carries it encrypted with `.env` |
| `GATEWAY_STATUS_KEY` | the VM's `.env`, from `make renovate-key SHOW=1` | its public half, which the VM's host step gives the account `renovate-status` with `restrict` and the command `scripts/status.sh`: no terminal, forwarding or agent. Whatever is asked, that script runs |
| `RENOVATE_HOST_KEY` | this `.env` | the VM's `/etc/ssh/ssh_host_mldsa44_ed25519_key.pub`, post-quantum, or its `ssh_host_ed25519_key.pub`, the first two words: the only host key ssh trusts there and asks for, from a file of the run's own |
| `scripts/status.sh` | the VM | prints one JSON document, which holds no secret: the run's state and times from systemd, its next run and the proposals `status.sh --refresh` kept |
| `renovate-status.timer` | the VM | `status.sh --refresh`, as root, every six hours and after each run: the open pull requests on Renovate's branches into `dev`, and the unticked approvals on its dashboard issue, asked of GitHub with `RENOVATE_TOKEN` in a header, as Renovate asks |

So the token never leaves the VM, and the Pi holds a key that can read one
document. Homepage holds nothing: it serves the summary to itself, as it does
every other. The answer is the VM's and is read as untrusted: the summary takes
the fields it knows, of the types it expects, cut to a tile's width. A VM that
does not answer shows on the tiles as timed out, not reached, refusing the key
or with a host key that differs, and `make smoke` fails while it does.
`make validate` fails `VM_RENOVATE_HOST` without both keys, and a key in another
form. With renovate/'s `.env` beside this checkout, it also fails a
`GATEWAY_STATUS_KEY` that is not `RENOVATE_STATUS_KEY`'s public half.

To turn it on:

1. On the Pi, run `make renovate-key`, then set `VM_RENOVATE_HOST` and
   `RENOVATE_HOST_KEY`.
2. On the VM, set `GATEWAY_STATUS_KEY` to what `make renovate-key SHOW=1` prints
   on the Pi, and run `make reload`.
3. Run `make reload` on the Pi.

Rebuilt, the VM has a new host key, and the tiles say so until
`RENOVATE_HOST_KEY` is the new one. A new key here, `make renovate-key RENEW=1`,
needs its public half on the VM again. A link set up with Ed25519 keys keeps
working: `make renovate-key RENEW=1` and the VM's post-quantum host key in
`RENOVATE_HOST_KEY` move it to ML-DSA-44.

## Each VM against its checkout

A port, a monitor or a sign-in that moves on one side only fails quietly: a
route that answers 502, a published port nothing routes to, a monitor green on a
path the service does not treat as health or red for good, a sign-in that fails
only when someone signs in. So `make validate` compares each VM with a checkout
of its repository beside this one (`../media`, `../apps` and `../personal`, or
`MEDIA_REPO`, `APPS_REPO` and `PERSONAL_REPO`) and holds both sides to this
(AGENTS.md invariant 16):

- **Ports.** Every port the VM's `stacks/*.yaml` publish is a short-syntax
  list item, `${VM_X_HOST}` or `${VM_X_HOST:?message}` then
  `:HOST:CONTAINER`. Any other form, long syntax, a `:-` default or a literal
  address, fails, since the check cannot read it. The host ports, an agent's
  apart (below), are exactly the ports this VM's routes file forwards to.
- **Monitors.** Each of the VM's monitors is named for a service of its stacks
  there, which runs under at most one profile, the monitor's. The monitor asks a
  port that service publishes, or the one whose network it shares, and the path
  its healthcheck asks, written `http://127.0.0.1:<container port><path>` or
  with `localhost`, on the container port its host port maps to. Traefik's
  health check of the route, where it has one, asks the same path on the port it
  checks. A check of another path could take a healthy server out of the route,
  which would then answer 503. It could as easily keep a dead one in. A
  healthcheck that names no such URL leaves the path uncompared, with a note.
- **Its own address.** Every `https://<label>.${DOMAIN}` a routed service's
  environment names, Authentik's apart, is a host its router serves.
- **Sign-in.** Each OpenID client that returns to
  one of the VM's routes is the one its service names as
  `${<APP>_SSO_CLIENT_ID}` and `${<APP>_SSO_CLIENT_SECRET}`. It names a
  `https://auth.${DOMAIN}/application/o/<slug>/`, and each is the client's own
  application. A variable ending in `ISSUER` is exactly that issuer, trailing
  slash included. One ending in `REDIRECT_URI`, `REDIRECT_URL`, `CALLBACK_URI`
  or `CALLBACK_URL`, a logout's apart, is a redirect the client allows. One
  ending in `SCOPE` or `SCOPES` asks only for scopes the client maps.
  `<APP>_SSO_CLIENT_ID` is the client's ID, read from `.env.example` while there
  is no `.env`. `<APP>_SSO_CLIENT_SECRET` is this `.env`'s secret, an empty one
  a note saying that sign-in is not configured there yet. A service that signs
  in with an `<APP>_SSO_CLIENT_ID` while no declared client returns to its route
  fails. Jellyfin's and Audiobookshelf's are compared by a block of their own,
  since a plugin and a script hold them rather than an environment.
- **Dozzle's agents.** A service there on Dozzle's image whose command is
  `agent` publishes no route but a port Dozzle dials. So each such port is held
  to `DOZZLE_REMOTE_AGENTS` instead: named there, at the VM's address, exactly
  while the service's profile runs. It needs a port monitor keyed by that
  service that waits for the same profile. While it runs, it must be on Dozzle's
  release here and, when the checkout has a `.env`, hold this `.env`'s pair. An
  entry at the VM's address where it publishes no agent fails too.
- **Shared values**, when the checkout has a `.env`: `DOMAIN`, `PI_LAN_IP`, the
  VM's address and `ADMIN_SUBNET` are equal, and its `COMPOSE_PROFILES` is this
  `.env`'s copy. Every name in that copy is a profile some service there runs
  under.

With no directory at the path, as in a sparse clone that holds this one alone,
the check says `<vm> parity NOT checked`. With no `.env` there, it names what it
did not compare. Neither counts as a pass. A full clone holds every sibling
where the check looks, `../media`, `../apps` and `../personal`. `MEDIA_REPO`,
`APPS_REPO` and `PERSONAL_REPO` point it elsewhere. Run it in a full clone for
any change one of them reads:

```bash
./scripts/validate.sh
```

**On the Pi, a checkout's `.env` holds only the lines the comparison reads.** A
VM's whole `.env` holds its database passwords, app keys and any end-to-end test
passwords. The media VM's holds its VPN key, and the personal VM's holds its
household job's `HOUSEHOLD_TOKEN`, which never expires. Copied whole, all of it
would sit on the one host that faces the internet, for a check that reads none
of it. The comparison reads the four shared values, `COMPOSE_PROFILES`, the
`*_SSO_*` lines and Dozzle's agent pair. Each secret among those is one this
`.env` already holds. So each VM's directory sits in the Pi's full clone beside
`/opt/selfhost/gateway` (`/opt/selfhost/apps` and the rest), and its `.env`
there is cut from the VM's, at mode 600, from the admin machine, which reaches
both:

```bash
ssh ${VM_APPS_HOST} "grep -E '^(DOMAIN|PI_LAN_IP|VM_APPS_HOST|ADMIN_SUBNET|COMPOSE_PROFILES|DOZZLE_AGENT_(CERT|KEY)|[A-Z0-9_]+_SSO_[A-Z_]+)=' /opt/selfhost/apps/.env" |
  ssh pi 'umask 077 && cat > /opt/selfhost/apps/.env && chmod 600 /opt/selfhost/apps/.env'
ssh ${VM_PERSONAL_HOST} "grep -E '^(DOMAIN|PI_LAN_IP|VM_PERSONAL_HOST|ADMIN_SUBNET|COMPOSE_PROFILES|DOZZLE_AGENT_(CERT|KEY)|[A-Z0-9_]+_SSO_[A-Z_]+)=' /opt/selfhost/personal/.env" |
  ssh pi 'umask 077 && cat > /opt/selfhost/personal/.env && chmod 600 /opt/selfhost/personal/.env'
ssh ${VM_MEDIA_HOST} "grep -E '^(DOMAIN|PI_LAN_IP|VM_MEDIA_HOST|ADMIN_SUBNET|COMPOSE_PROFILES|DOZZLE_AGENT_(CERT|KEY)|[A-Z0-9_]+_SSO_[A-Z_]+)=' /opt/selfhost/media/.env" |
  ssh pi 'umask 077 && cat > /opt/selfhost/media/.env && chmod 600 /opt/selfhost/media/.env'
```

Cut it again whenever one of those lines changes on the VM, a new
`COMPOSE_PROFILES` above all: the comparison reads the copy, not the VM.
