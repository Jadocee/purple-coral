# media/

The media stack for the Proxmox VM behind [gateway/](../gateway): Jellyfin,
the \*arr apps and their helpers, with every indexer, tracker and subtitle
lookup leaving through a commercial WireGuard tunnel, and nothing reachable
except through the gateway on the Pi. The gateway publishes nothing to the
internet: from outside the house, the stack is reached over WireGuard, under
the private `${DOMAIN}`. Jellyfin signs its users in through the gateway's
Authentik with a second factor, and a television or phone app by Quick
Connect.

The gateway authenticates, terminates TLS and routes. This directory runs
what it routes to, and enforces on the VM the two things the gateway's
design assumes but cannot enforce from the Pi: that the VM answers the Pi
alone, and that the download side has no path to the internet but the
tunnel.

## What runs

| Service | Profile | Reaches the internet | Route on the gateway |
|---|---|---|---|
| gluetun | core | owns the tunnel | none |
| qBittorrent | core | tunnel | `qbit.${DOMAIN}`, chain-admin |
| Prowlarr | core | tunnel | `prowlarr.${DOMAIN}`, chain-admin |
| Sonarr, Radarr | core | tunnel | `sonarr`, `radarr`, chain-admin |
| Jellyfin | core | direct: the internet, and Authentik on the Pi for sign-in | `media.${DOMAIN}`, chain-internal-sameorigin |
| FlareSolverr | `flaresolverr` | tunnel | none: Prowlarr's, on loopback |
| Bazarr | `subtitles` | tunnel | `bazarr.${DOMAIN}`, chain-admin |
| Lidarr | `music` | tunnel | `lidarr.${DOMAIN}`, chain-admin |
| SABnzbd, the Usenet client | `usenet` | tunnel | `sabnzbd.${DOMAIN}`, chain-admin |
| slskd, the Soulseek client | `soulseek` | tunnel | `slskd.${DOMAIN}`, chain-admin |
| soularr, Lidarr's wanted albums from Soulseek | `soulseek` | none | none |
| Bookshelf (Readarr's fork) | `books` | tunnel | `bookshelf.${DOMAIN}`, chain-admin |
| autobrr | `autobrr` | tunnel | `autobrr.${DOMAIN}`, chain-admin |
| Dispatcharr | `iptv` | tunnel | `iptv.${DOMAIN}`, chain-admin |
| Seerr | `requests` | direct, internet only | `requests.${DOMAIN}`, chain-internal |
| Aurral, the household's music app | `aurral` | direct: the internet, and Authentik on the Pi for sign-in | `music.${DOMAIN}`, chain-internal |
| Audiobookshelf, the household's audiobook and ebook app | `audiobooks` | direct: the internet, and Authentik on the Pi for sign-in | `audiobooks.${DOMAIN}`, chain-internal |
| Unpackerr, Decluttarr | `unpack`, `declutter` | none | none |
| Janitorr | `janitorr` | none | none |
| Profilarr | `profilarr` | direct, internet only | `profilarr.${DOMAIN}`, chain-admin |
| qui, qBittorrent's frontend | `qui` | Authentik on the Pi's 443 alone | `qbit.${DOMAIN}`, chain-admin, qBittorrent's own page while qui does not answer |
| Tdarr | `tdarr` | direct, internet only | `tdarr.${DOMAIN}`, chain-admin |
| Jellystat and its Postgres | `stats` | none | `stats.${DOMAIN}`, chain-admin |
| Homarr | `homarr` | none: Authentik on the Pi, for sign-in | `mediahub.${DOMAIN}`, chain-household |
| Dozzle's agent, and its socket proxy | `logs` | none | none: the gateway's Dozzle dials it, at `logs.${DOMAIN}` |
| Ollama, the model Inbox Zero reads mail with | `ollama` | none: a second server pulls the model on `media_direct` | `ollama.${DOMAIN}`, chain-personal-vm: the personal VM alone |

`COMPOSE_PROFILES` in `.env` chooses the optional ones. `make up` renders a
unit for each service it enables, as Compose would have chosen them
(`../tools/quadlet.py`), and stops and removes the units of the rest.

## How it fits together

```mermaid
flowchart LR
  PI(["Traefik and Dozzle<br/>on the Pi<br/>PI_LAN_IP"]) -->|"published ports<br/>on VM_MEDIA_HOST"| FW
  LAN(["any other LAN host,<br/>the TV included"]) -.->|"dropped"| FW

  subgraph VM["the media VM"]
    direction LR
    FW["table inet media<br/>forward chain:<br/>DNAT'd from @pi,<br/>or dropped"]

    subgraph NS["gluetun's namespace"]
      direction TB
      GLU["gluetun"]
      MEMBERS["qbittorrent, sabnzbd, slskd,<br/>prowlarr, flaresolverr, sonarr,<br/>radarr, lidarr, bookshelf, bazarr,<br/>autobrr, dispatcharr and its<br/>celery, db and cache:<br/>no interface of their own"]
      MEMBERS -->|"share its interfaces"| GLU
    end

    DIRECT["media_direct<br/>jellyfin, seerr, aurral,<br/>audiobookshelf,<br/>profilarr, tdarr"]
    INGRESS["media_ingress<br/>jellystat, homarr, qui,<br/>dozzle-agent"]
    APPS["media_apps, internal<br/>every service by name but<br/>tdarr, jellystat-db, config-render,<br/>dozzle-agent and its proxy"]
    DB["media_db, internal<br/>jellystat-db"]

    FW --> GLU
    FW --> DIRECT
    FW --> INGRESS
    GLU -.- APPS
    DIRECT -.- APPS
    INGRESS -.- APPS
    INGRESS -.-|"jellystat"| DB
  end

  GLU ==>|"media_vpn:<br/>UDP VPN_ENDPOINT_PORT only"| PROV(["commercial<br/>VPN provider"])
  DIRECT -->|"internet only,<br/>DNS to DNS_SERVERS"| NET(["the internet"])
  DIRECT -.->|"Jellyfin, Aurral and<br/>Audiobookshelf alone:<br/>the Pi's 443, for Authentik"| PI
  INGRESS -.->|"Homarr and qui alone:<br/>the Pi's 443, for Authentik"| PI
```

Three properties carry the design, each enforced twice:

- **The download side has no second path.** Its containers share gluetun's
  namespace and hold no interface of their own, so gluetun's firewall is a
  kill switch by construction. Outside gluetun, the VM's forward chain lets
  the `media-vpn` bridge send the tunnel's UDP and nothing else, so even a
  gluetun with its firewall flushed cannot leak.
- **Only the Pi reaches the stack.** Every port binds to `VM_MEDIA_HOST`,
  and the forward chain accepts a DNAT'd connection only from `PI_LAN_IP`,
  and drops one from any container: the services reach each other by name.
  There is no port list to maintain. Everything else on the Pi arrives as
  `PI_LAN_IP` too, so the admin apps keep their own logins behind Authentik:
  the \*arrs take Forms authentication from `.env` and cannot be switched to
  "disabled for local addresses".
- **What does not need the internet cannot reach it, and nothing reaches the
  LAN.** Five declared networks with pinned bridge names give four egress
  classes: tunnel, internet-only, none and internal. A bridge Podman makes
  for an undeclared network is dropped both ways, and Podman's default
  `podman0`, for a container run by hand, is held to the internet. Proxmox
  holds the VM itself to the same from outside it: `make proxmox-firewall`
  prints a firewall for the host to keep at the VM's network device, which
  root on the VM cannot rewrite, and `make smoke` proves the host enforces
  it.

Three more carry what the household meets:

- **One identity for Jellyfin.** `make sso` installs the SSO plugin at a
  pinned release, refused unless its SHA-256 matches, and points it at
  Authentik: members of one group may sign in, of another are
  administrators, and anyone else is refused. Every login presents a second
  factor, because the gateway's Authentik requires one. The client and both
  groups are the gateway's blueprints, and people join by its `make invite`:
  a one-use link whose account reaches Jellyfin and nothing else.
- **Transcoding on the GPU, proven first.** With an NVIDIA card passed
  through, a GTX 1070 Ti in docs/01-proxmox.md, `make transcode` runs
  Jellyfin's own FFmpeg on the card for every codec `.env` names, HDR tone
  mapping included, and only then sets Jellyfin to exactly those. A codec
  the card cannot do is named, never enabled, and `make smoke` repeats the
  proof daily.
- **One page for the household.** Homarr, with the `homarr` profile, is the
  dashboard at `mediahub.${DOMAIN}`, each board under the household's
  purplecoral banner. It signs in through Authentik alone. The household's
  group lands on a media board it may only view: Seerr one click away for
  requests, a calendar of what is coming, Jellystat's count of recent plays
  and a table of what the server costs to run. Administrators have a board
  of their own: the downloads in qBittorrent and SABnzbd, Prowlarr's
  indexers, who is watching what in Jellyfin, everyone's requests in Seerr,
  Bazarr's subtitles and autobrr's figures. `make dashboard` declares every
  board, group, permission and integration from
  `config/static/homarr/dashboard.yaml`, and `make smoke` names anything
  changed in Homarr's own UI.

docs/04-security.md tabulates every layer, what it stops and how to prove
it.

## Quick start

On a Debian 13 VM prepared as docs/01-proxmox.md describes, as an operator
who can sudo: the packages step installs Podman, and the stacks run as
root's systemd units ([docs/podman.md](../docs/podman.md)):

```bash
sudo mkdir -p /opt/selfhost && sudo chown "$USER": /opt/selfhost
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set media tools   # this VM's directory, and the scripts hosts share
cd /opt/selfhost/media
cp .env.example .env && chmod 600 .env && $EDITOR .env
make setup
```

`make setup` runs `scripts/setup.sh`, whose steps run in this order: Debian's
packages, preflight, secrets, validation, the library disk, the card's driver,
host preparation, the firewall, seeds, the stack, Jellyfin's first run, the
other apps' first runs, the download side's wiring, qBittorrent's seeding,
Aurral's sources, Audiobookshelf's sign-in and library, Jellyfin's sign-in
and plugins, Homarr's dashboard, transcoding, Ollama's model, the timers and
the first archive. The firewall reverts after 120 seconds unless you type
`keep`. A step the stack serves without, such as Jellyfin's sign-in, never
stops the run: its last lines name one that failed and what tries it again.
`./scripts/setup.sh --list` shows the steps, and `--from STEP` resumes.
docs/02-install.md, section 4, says what each app's first run does, and the
little left by hand.

## Day to day

```bash
make validate     # the gate: .env, rendering, firewall, the stacks, invariants
make up           # start what COMPOSE_PROFILES enables
make reload       # apply a changed .env: every step but preflight and backup
make update       # pull the pinned images and recreate what changed
make downloads    # the download side as config/static/downloads/downloads.yaml declares it
make seeding      # qBittorrent's share limit and queue: by default, nothing is seeded
make plugins      # Jellyfin's pinned plugins: Intro Skipper
make jellyfin     # Jellyfin's first run: wizard, administrator, libraries, API key, Janitorr's account
make firstrun     # the other apps' first runs and the keys they make, then Janitorr
make sso          # Jellyfin's sign-in through Authentik, once SSO_SEED gives .env its secret
make dashboard    # Homarr as config/static/homarr/dashboard.yaml declares it
make storage      # the library disk, partitioned if blank and mounted for DATA_ROOT
make gpu          # the passed-through card's driver, and GPU and COMPOSE_FILE in .env
make transcode    # prove the NVIDIA card inside Jellyfin, then transcode on it
make smoke        # prove it works and does not leak
make backup       # CONFIG_ROOT now, and nightly on a timer
make drill        # prove the newest backup restores, touching nothing
make check-tags   # report pins that have moved upstream
./scripts/check-tags.sh --min-age 3 --json   # the same, as the Pi's dashboard reads it
```

## Repository layout

```
compose.yaml              includes stacks/*.yaml
compose.gpu-intel.yaml    /dev/dri for Jellyfin, Tdarr and Dispatcharr
compose.gpu-nvidia.yaml   the NVIDIA Container Toolkit equivalent
stacks/
  vpn.yaml                gluetun and the download side in its namespace
  library.yaml            Jellyfin
  requests.yaml           Seerr
  automation.yaml         config-render, Unpackerr, Decluttarr, soularr, Profilarr, qui, Janitorr and Tdarr
  stats.yaml              Jellystat and its Postgres
  dashboard.yaml          Homarr
  logs.yaml               Dozzle's agent and its socket proxy
config/
  static/downloads/       the download side's wiring, which scripts/downloads.sh converges
  static/gluetun/         control-server roles, post-rules and the port-forward hook
  static/homarr/          the dashboard scripts/homarr.sh converges Homarr on
  static/ollama/          the pull scripts/ollama.sh runs, and Ollama's way to NVIDIA's driver
  static/prowlarr/        the Internet Archive definition with quality words
  static/qui/             qui's configuration file, read-only
  static/socket-proxy/    what Dozzle's agent may ask of Podman
  templates/              rendered by scripts/render.sh from .env
images/                   the images built here: Aurral, Audiobookshelf, Bazarr, FlareSolverr,
                          Homarr and Tdarr
scripts/                  setup.sh owns the install order, and each script says what it does,
                          storage.sh and gpu.sh the library disk and the card among them
docs/
  01-proxmox.md           the VM: disks, storage, GPU passthrough and backups
  02-install.md           installing, and each app's first run
  03-services.md          every service, and how they reach each other
  04-security.md          the layers, what each stops and how to prove it
  05-operations.md        updates, backups, recovery, failure modes and migration
  decisions.md            each decision in force, why it stands and what a naive change would break
  gaps.md                 the gaps still open
  records.md              the latest run of each part no automated check repeats
AGENTS.md                 the briefing: what the VM is and what must hold
```

## Relationship to the gateway

The gateway's routes and their chains are in its
`config/templates/traefik/dynamic/media.yaml.tmpl`, and its AdGuard rewrites
`*.${DOMAIN}` to the Pi. Its `make validate` reads this directory, its
neighbour in the same repository: the ports its routes use must be the ones
this stack publishes, and its monitors' health paths and profiles must match
this stack's services. The two `.env` files spell four values identically:
`VM_MEDIA_HOST`, `PI_LAN_IP`, `ADMIN_SUBNET` and `DOMAIN`, the gateway's
private zone, under which Jellyfin and Authentik are found. The gateway's
`MEDIA_PROFILES` is this `.env`'s `COMPOSE_PROFILES`.
