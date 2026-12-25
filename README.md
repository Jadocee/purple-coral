# The household's estate

One repository for the machines that serve the household:

- a Raspberry Pi 4 at the boundary
- three VMs on one Proxmox host (for media, apps and personal records) and a
  fourth VM for Renovate alone
- if wanted, a Pi Zero 2 W that stands by for the Pi's DNS

Each machine's stack is a directory of its own, with its own Compose files,
scripts, checks and pages. Its containers run as systemd units under Podman
([docs/podman.md](docs/podman.md)). The gateway's `make validate` reads each
sibling directory and holds equal what crosses between them: routes, sign-in
clients, monitors, shared addresses and the resolver's pins.

| Directory | Host | Runs | Start with |
|---|---|---|---|
| [gateway/](gateway/) | Raspberry Pi 4 | the boundary: Traefik, CrowdSec, AdGuard and Unbound, Authentik, WireGuard, Squid, Dozzle and Vector, Uptime Kuma, Homepage | [README](gateway/README.md), [install](gateway/docs/01-install.md) |
| [standby/](standby/) | Raspberry Pi Zero 2 W, optional | AdGuard and Unbound at the gateway's pins, holding `DNS_VIP` when the Pi cannot | [README](standby/README.md), [runbook](gateway/docs/07-standby.md) |
| [media/](media/) | the media VM | Jellyfin, the \*arr apps, downloads behind a commercial VPN | [README](media/README.md), [install](media/docs/02-install.md) |
| [apps/](apps/) | the apps VM | the household's browser tools and search | [README](apps/README.md), [install](apps/docs/02-install.md) |
| [personal/](personal/) | the personal VM | budget, investments, subscriptions, bookmarks, contacts, gym, food diary, places been | [README](personal/README.md), [install](personal/docs/02-install.md) |
| [renovate/](renovate/) | the Renovate VM | Renovate, weekly: a pull request into `dev` for each pin's move | [README](renovate/README.md), [install](renovate/docs/02-install.md) |

The Proxmox host itself is configured by hand, from
[gateway/docs/08-proxmox.md](gateway/docs/08-proxmox.md). No directory runs on
it.

**Setting it up from nothing:** [docs/setup.md](docs/setup.md) gives the order
across the machines, and what each step needs before it.

## Optional hosts

- **The standby.** Failover is off while the gateway's `DNS_VIP` and
  `STANDBY_LAN_IP` are empty, as `.env.example` ships them. The Pi then needs
  nothing of `standby/`. The cost is DNS: while the Pi's AdGuard is down, the
  LAN resolves nothing. To add the standby later, follow
  [gateway/docs/07-standby.md](gateway/docs/07-standby.md) §8.
- **The Proxmox host and each of its guests.** While the gateway's
  `PROXMOX_HOST` and a guest's address are empty, the Pi routes to, watches
  and compares nothing of that guest. To add one later, set its address and
  run `make reload`
  ([gateway/docs/08-proxmox.md](gateway/docs/08-proxmox.md) §13).

CI proves both: it runs the gateway without the standby and without the
Proxmox host.

## Checkouts

Every host clones this repository to `/opt/selfhost` and runs from its own
directory. The Pi holds the whole estate, since its checks and dashboard read
every sibling. The Zero holds `standby/` and the VMs hold their own directory,
each with `tools/`, the scripts the hosts share.

```bash
sudo mkdir -p /opt/selfhost && sudo chown "$USER": /opt/selfhost

# the Pi
sudo apt update && sudo apt install -y git tmux
git clone https://github.com/Jadocee/purple-coral.git /opt/selfhost

# the Zero, if there is one
sudo apt update && sudo apt install -y git
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set standby tools

# each VM: <dir> is media, apps, personal or renovate
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set <dir> tools
```

Each directory's install page takes it from there, on a clean Debian 13. A
host is never moved in place: it is installed again from nothing, and its
backup restored where it holds anything worth keeping.

A checkout cloned while the repository was named `Estate` still fetches,
through GitHub's redirect. `git -C /opt/selfhost remote set-url origin
https://github.com/Jadocee/purple-coral.git` names it directly.

## Changing it

1. Read [AGENTS.md](AGENTS.md), then the briefing of each directory the change
   touches.
2. Make one branch from `dev` and one pull request into `dev` per change,
   however many directories it touches. `dev` is released to `main` by a pull
   request of its own, the release candidate.
3. Run `tests/validate.sh --strict` and `python3 tools/estate.py check` before
   pushing. Neither touches a real `.env`. CI runs the same on a release
   candidate alone, for what its changes reach.
4. Run a change on a host's own stacks in the sandbox before a host does
   ([docs/sandbox.md](docs/sandbox.md)).

Two things happen without a person. CI builds the images made here once, into
the repository's private packages ([docs/registry.md](docs/registry.md)).
Renovate proposes each pin's move weekly as a pull request into `dev`, for a
person to read and merge ([renovate/](renovate/)).

## The estate's own pages

| Page | What it holds |
|---|---|
| [docs/setup.md](docs/setup.md) | the order to set the machines up in, from nothing, each step's page named |
| [AGENTS.md](AGENTS.md) | the briefing across directories: layout, contracts, workflow, conventions |
| [docs/decisions.md](docs/decisions.md) | the decisions in force across the estate, and why |
| [docs/operator-checklist.md](docs/operator-checklist.md) | what only the operator can do: settings outside the repository, values to choose, drills |
| [docs/backups.md](docs/backups.md) | the 3-2-1 rule across the hosts: Backblaze B2 out of the house, copies kept in it and the keys to both |
| [docs/facts.md](docs/facts.md) | every image and host package, generated from the code |
| [docs/podman.md](docs/podman.md) | how the stacks run under Podman |
| [docs/registry.md](docs/registry.md) | the images made here: built once by CI, pulled by the hosts that have their files |
| [docs/sandbox.md](docs/sandbox.md) | each host as a box of Debian 13 under systemd, to install into, snapshot, break and restore |
| [docs/secrets.md](docs/secrets.md) | every secret: where it lives, who can read it and how to rotate it |
| [docs/upstream.md](docs/upstream.md) | what each image made here changes in upstream's, and what would retire it |
| [docs/plans/work-vlan.md](docs/plans/work-vlan.md) | the work network's open changes: isolation, the router under several tunnels, the employer's VPN and Netskope's data centre |
