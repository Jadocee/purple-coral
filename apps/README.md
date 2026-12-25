# apps/

The household's utilities, for the Proxmox VM behind [gateway/](../gateway):
SearXNG for search, BentoPDF, IT-Tools and CyberChef, and, each behind a
profile of its own, PrivateBin, ConvertX, changedetection.io and the Omada
controller for the access point and the switch. Nothing is reachable except
through the gateway on the Pi, but the controller's own ports, which its
devices dial. The gateway publishes nothing to the internet: from outside
the house, the stack is reached over WireGuard, under the private
`${DOMAIN}`. Every route asks for an Authentik session first, with its
second factor, and behind it most of these apps ask for nothing more.

The gateway authenticates, terminates TLS and routes. This directory runs
what it routes to, and enforces on the VM what the gateway's design assumes
but cannot enforce from the Pi: that the VM answers the Pi alone, that no
container here reaches another, and that only the three services that fetch
from the web reach anything beyond the VM, and then the web alone.

## What runs

| Service | Profile | Reaches the internet | Route on the gateway |
|---|---|---|---|
| SearXNG | core | direct: the web, and DNS through `DNS_SERVERS` | `search.${DOMAIN}`, chain-household |
| BentoPDF | core | none: it runs in the browser | `pdf.${DOMAIN}`, chain-household |
| IT-Tools | core | none: it runs in the browser | `tools.${DOMAIN}`, chain-household-sameorigin |
| CyberChef | core | none: it runs in the browser | `chef.${DOMAIN}`, chain-household |
| PrivateBin | `paste` | none | `paste.${DOMAIN}`, chain-household |
| ConvertX | `convert` | none | `convert.${DOMAIN}`, chain-household |
| changedetection.io | `watch` | direct: the web, and DNS through `DNS_SERVERS` | `watch.${DOMAIN}`, chain-household |
| the Omada controller | `omada` | direct: the web, and DNS through `DNS_SERVERS` | `omada.${DOMAIN}`, chain-admin-sameorigin |

"The web" is TCP 80 and 443 and UDP 443 to public addresses, nothing else.
`COMPOSE_PROFILES` in `.env` chooses the optional ones. `make up` renders a
unit for each service it enables, as Compose would have chosen them
(`../tools/quadlet.py`), and stops and removes the units of the rest.
The gateway's `.env` keeps a copy as `APPS_PROFILES`, so that its Uptime Kuma
watches the optional services that run here and no others.

## How it fits together

```mermaid
flowchart LR
  PI(["Traefik on the Pi<br/>PI_LAN_IP"]) -->|"published ports 8080-8086<br/>and 8043 on VM_APPS_HOST"| FW
  OMADA(["the access point and the switch<br/>OMADA_DEVICES"]) -->|"the controller's ports<br/>8043-8044, 29810-29817"| FW
  LAN(["any other LAN host"]) -.->|"dropped"| FW

  subgraph VM["the apps VM"]
    direction LR
    FW["table inet apps<br/>input chain:<br/>from @pi to a published port,<br/>from @omada to the controller's,<br/>or dropped, then the account's relay"]
    DIRECT["apps_direct, bridge apps-direct<br/>searxng, changedetection, omada"]
    INGRESS["apps_ingress, bridge apps-ingress<br/>bentopdf, it-tools, cyberchef,<br/>privatebin, convertx"]
    FW --> DIRECT
    FW --> INGRESS
    DIRECT -.-|"dropped both ways, within each<br/>bridge too: icc off, and the<br/>published ports between them"| INGRESS
  end

  DIRECT -->|"tcp 80 and 443, udp 443<br/>to the internet"| NET(["the internet"])
  DIRECT -.->|"dropped: @private,<br/>but DNS to DNS_SERVERS"| HOME(["the LAN, the Pi included"])
  INGRESS -.->|"dropped: no egress"| HOME
```

Three properties carry the design. The VM's own firewall enforces each, in
the VM's table and in one inside the network namespace of the account the
stack runs as, rootless. Proxmox enforces the first again, and the third
where it keeps the LAN out:

- **Only the Pi reaches the stack.** Every port binds to `VM_APPS_HOST`, the
  account's relay listening there, and the VM's input chain accepts a
  connection to those ports only from `PI_LAN_IP`, the ports read from the
  stacks. Proxmox's firewall around the VM admits the
  Pi and `ADMIN_SUBNET`'s SSH and ping, and nothing else, from outside it.
  Everything else on the Pi arrives as `PI_LAN_IP` too, so the gateway drops
  WireGuard peers to the VM on its side, and most of these apps, which have
  no sign-in of their own, rely on forward authentication being the only way
  in.
- **No container reaches another.** Nothing here talks to anything but the
  Pi, the web or nothing. The namespace's table drops what enters and leaves
  the same bridge, which Podman has no option against, and both directions
  between the two networks. A published port is out of a container's reach
  too: asked for at `VM_APPS_HOST`, it meets the namespace's own copy of that
  address, where nothing listens, so SearXNG's image proxy, which fetches
  whatever image a result names, `VM_APPS_HOST:8084` included, reaches no
  app that way. `make smoke` tries
  every container's address and every published port from each network,
  and must be refused each time, having first opened each from the VM
  itself as the control.
- **What does not fetch from the web cannot reach anything, and nothing
  reaches the LAN but the resolvers' 53.** Two declared networks with pinned
  bridge names give two egress classes: the web (for SearXNG and
  changedetection.io) and none. A bridge Podman makes for an undeclared
  network is dropped both ways, and what the account starts outside them, an
  ad hoc `podman run` or a build, leaves as its own sockets, which the VM's
  output chain holds to the resolvers and the web, never home. Proxmox holds
  the VM itself, root included, to the public internet, the resolvers' 53
  and the Pi's 443 and 3128 from outside it: `make proxmox-firewall` prints
  a firewall for the host to keep at the VM's network device, which root on
  the VM cannot rewrite, and `make smoke` proves the host enforces it.

Three more carry what the household meets:

- **One sign-in, the gateway's.** Every route but the controller's is on
  `chain-household`, IT-Tools' on its variant that lets a page of its own
  frame it, each with a forward-auth application of its own bound to no
  group, so anyone who can sign in to Authentik reaches every utility from
  any LAN device or over WireGuard, and nothing else on the LAN reaches any
  of them. The controller holds every Wi-Fi passphrase, so its route is on
  `chain-admin-sameorigin`, `chain-admin` framed by its own origin for its
  report export, and its application is the administrators' alone. ConvertX
  asks no second sign-in and keeps each browser's files to it, and
  changedetection.io asks for `.env`'s password (docs/02-install.md).
- **Search that keeps the household's devices out of it.** SearXNG asks the
  search engines itself, without cookies, and fetches every thumbnail itself
  through its image proxy, so no member's browser shows an image host its
  address. A map a member opens loads its tiles from
  `tile.openstreetmap.org`, and a video or track a member opens plays from
  its own site (docs/03-services.md). It searches by GET, so a search
  survives the gateway's sign-in when a session has lapsed, and the
  gateway's `searxng` router writes no access log, so none of its lines
  holds a query (docs/04-security.md says where one may still be logged).
  Engines still see the home's address: there is no VPN here (AGENTS.md
  section 5).
- **Nothing to lose but what the optional services keep.** SearXNG and the
  three static tools hold no state at all. PrivateBin's pastes, ConvertX's
  accounts, changedetection.io's watches and the controller's own backups
  are archived nightly, the archive is drilled weekly, and with
  `BACKUP_OFFBOX_REMOTE` set each night's is encrypted and copied off the
  host.

docs/04-security.md tabulates every layer, what it stops and how to prove it.

## Quick start

On a Debian 13 VM prepared as docs/01-proxmox.md describes, as an operator who
can sudo, and the gateway already routing to it (docs/02-install.md, section
2). The packages step installs Podman, and the stacks run rootless as the
account `apps` ([docs/podman.md](../docs/podman.md)):

```bash
sudo mkdir -p /opt/selfhost && sudo chown "$USER": /opt/selfhost
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set apps tools   # this VM's directory, and the scripts hosts share
cd /opt/selfhost/apps
cp .env.example .env && chmod 600 .env && $EDITOR .env
make setup
```

`make setup` runs `scripts/setup.sh`: preflight, secrets, validation, host
preparation, the firewall (which reverts after 120 seconds unless you type
`keep`), the stack, the timers and the first backup, in that order.
`./scripts/setup.sh --list` shows the steps and `--from STEP` resumes. A
service that does not come up stops nothing, and the last lines say what
tries it again. `sudo make smoke` then proves the result. Follow
docs/02-install.md for each app's first run.

## Day to day

```bash
make validate        # the gate: .env, rendering, the firewalls walked, the stacks, invariants
make up              # start what COMPOSE_PROFILES enables
make reload          # apply a changed .env: secrets, host, firewall, containers, timers
make update          # pull the pinned images and recreate what changed
make smoke           # prove it works and does not leak
make backup          # CONFIG_ROOT now, and nightly on a timer
make backup-push     # each new archive off the VM, encrypted, nightly once configured
make drill           # prove the newest backup restores, touching nothing
make firewall-check  # the firewall loaded, and at the next boot, against .env
make check-tags      # report pins that have moved upstream. The Pi's dashboard runs
                     # scripts/check-tags.sh --json --min-age 3 (docs/05-operations.md)
```

## Repository layout

```
compose.yaml              includes stacks/*.yaml
stacks/
  search.yaml             SearXNG
  tools.yaml              BentoPDF, IT-Tools and CyberChef
  extras.yaml             PrivateBin, ConvertX and changedetection.io, each behind a profile
  omada.yaml              the Omada controller, behind the omada profile
config/
  static/searxng/         settings.yml, mounted read-only over SearXNG's own
  static/privatebin/      conf.php, mounted read-only
  static/convertx/        soffice, mounted read-only: LibreOffice one conversion at a time
  templates/nftables/     table inet apps, rendered by scripts/render.sh from .env
scripts/                  setup.sh owns the install order, and each script says what it does
docs/
  01-proxmox.md           the VM: its settings, memory and disk, IPv6, backups and Proxmox's firewall
  02-install.md           installing, and each app's first run
  03-services.md          every service, what it reaches and what the browser fetches
  04-security.md          the layers, what each stops and how to prove it
  05-operations.md        updates, backups, the off-box copy, alerts and failure modes
  decisions.md            each decision in force, why it stands and what a naive change would break
  gaps.md                 the gaps still open
  records.md              the latest run of each part no automated check repeats
AGENTS.md                 the briefing: what the VM is and what must hold
```

## Relationship to the gateway

The gateway's routes, its health checks and its seven forward-auth providers
are in the gateway's `config/templates/traefik/dynamic/apps.yaml.tmpl`
and `config/static/authentik/blueprints/access.yaml`, and its monitors in
`config/templates/uptime-kuma/monitors.yaml.tmpl`. Its `make validate`
compares the ports those routes use, the paths its monitors ask and the
profiles they wait for with what this stack publishes, whenever this
directory is beside it (`APPS_REPO`, by default
`../apps`). The two share four values, spelled identically in both
`.env` files: `VM_APPS_HOST`, `PI_LAN_IP`, `ADMIN_SUBNET` and `DOMAIN`, the
gateway's private zone, under which every route here is found, and this
`COMPOSE_PROFILES` is its `APPS_PROFILES`.
