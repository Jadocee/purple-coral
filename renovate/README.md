# renovate/

Renovate for the estate, on a VM of its own on the Proxmox host. Once a
week, on Monday morning in Sydney, it reads the repository's
[renovate.json5](../renovate.json5) and opens or refreshes a pull request
into `dev` for each pin with a release at least three days old. GHCR gives no
date, so a move from there says to look it up. It merges
nothing: a person reads each and merges it, and the hosts take it at their
next `make reload`.

It holds one secret, a GitHub token that pushes to the branch every host
deploys, so the VM runs nothing else but a weekly scan of the estate's
images, which is given no secret. Nothing reaches it but SSH from the Pi
and the admin range, and its containers reach the resolvers and HTTPS on
the internet, and nothing at home.

A GitHub workflow is its fallback, started by hand
([../.github/workflows/renovate.yml](../.github/workflows/renovate.yml)). It
runs this directory's `compose.yaml` through the same script, so the two
runs cannot differ.

## What runs

| Unit | When | What |
|---|---|---|
| `renovate-run.timer` | Monday 04:47 in Sydney, in either season | `scripts/run.sh`: one run of Renovate's container, from `compose.yaml`'s image, removed when it ends |
| `renovate-scan.timer` | Monday 05:47 in Sydney, an hour after the run | `scripts/scan.sh`: Trivy over each image of `estate-images.txt`, for high and critical vulnerabilities a newer package fixes. What no scan before it found goes to `ALERT_URL` |
| `renovate-status.timer` | every six hours, and after each run | `scripts/status.sh --refresh`: what Renovate proposes, for the gateway's dashboard |
| `renovate-smoke.timer` | daily at 06:15, in `TZ`'s time | `scripts/smoke.sh`: the token accepted and not about to expire, both firewalls against controls, the timers, the last run, the packages and the baseline |
| `renovate-health.timer` | every five minutes | `../tools/host-health.sh`, as on every host |

The run, the scan, the smoke test and the health check report a failure
to `ALERT_URL` through `scripts/alert.sh`. The run's time sits inside Monday's
first six hours in Sydney, where `renovate.json5` schedules the week's
digest refresh, and `make validate` holds the two together. Every other
timer keeps `TZ`'s time ([the estate's decisions](../docs/decisions.md)).

## How it fits together

```mermaid
flowchart LR
  ADMIN(["the Pi and ADMIN_SUBNET"]) -->|"SSH"| VM
  LAN(["any other LAN host"]) -.->|"dropped"| VM

  subgraph VM["the Renovate VM, VM_RENOVATE_HOST"]
    direction LR
    TIMER["renovate-run.timer<br/>Monday 04:47, Sydney"] --> RUN["scripts/run.sh<br/>the token from .env"]
    RUN --> C["Renovate's container<br/>rootless, through pasta, no capability"]
    STIMER["renovate-scan.timer<br/>Monday 05:47, Sydney"] --> SCAN["scripts/scan.sh<br/>no secret"]
    SCAN --> T["Trivy's container<br/>rootless, through pasta, no capability"]
  end

  C -->|"53"| DNS(["DNS_SERVERS"])
  C -->|"HTTPS"| NET(["GitHub, the registries,<br/>the package indexes"])
  T -->|"HTTPS"| NET
  C -.->|"dropped"| HOME(["the rest of home"])
  NET -->|"pull requests into dev"| REPO(["the repository"])
  SCAN -->|"what is new"| ALERT(["ALERT_URL"])
```

## Quick start

On a Debian 13 VM made as [docs/01-proxmox.md](docs/01-proxmox.md) says,
as an account that can sudo:

```bash
sudo mkdir -p /opt/selfhost && sudo chown "$USER": /opt/selfhost
git clone --filter=blob:none --sparse https://github.com/Jadocee/purple-coral.git /opt/selfhost
git -C /opt/selfhost sparse-checkout set renovate tools
cd /opt/selfhost/renovate
cp .env.example .env && chmod 600 .env
nano .env          # the addresses, and the token: docs/02-install.md, section 2
make setup
```

[docs/02-install.md](docs/02-install.md) has each step, the token's
permissions among them.

## Day to day

```bash
make status        # when Renovate and the scan run next, and how each ended
make run           # run it now: the same unit the timer starts
make logs          # the last run's log
make scan          # scan the estate's images now, as the Monday timer does
make findings      # what the last scan found, image by image
make smoke         # ready for the next run?
make reload        # after a git pull or a changed .env
```

## Repository layout

```
compose.yaml                  Renovate and Trivy, pinned, as jobs: no capability, port or socket
estate-images.txt             the images the scan reads, made by ../tools/estate.py
.env.example                  every setting, with why
config/templates/nftables/    table inet renovate
scripts/
  setup.sh                    the install order, and the only place it exists
  run.sh                      one run, here and in the workflow alike
  scan.sh, findings.py        the weekly scan, and what it found
  host-prep.sh                the rootless account, its Podman settings and the OS baseline
  firewall.sh                 renders, applies and keeps table inet renovate
  proxmox-firewall.sh         prints Proxmox's file around the VM
  schedule.sh                 the five timers and the alert handler
  smoke.sh                    the daily readiness check
  status.sh                   what the gateway's dashboard reads, over SSH
  validate.sh                 the checks before any change
  alert.sh, lib.sh, render.sh
docs/
  01-proxmox.md               the VM: its memory and disk, and Proxmox's firewall
  02-install.md               the checkout, the token, setup, the first run and scan
  decisions.md                each decision in force, why it stands and what a naive change would break
  gaps.md                     the gaps still open
  records.md                  the latest run of each part no automated check repeats
AGENTS.md                     the briefing: what the VM is and what must hold
```

## Relationship to the rest of the estate

- **The repository**: Renovate reads `renovate.json5` from GitHub, not
  from this checkout, and runs `tools/estate.py` there after each move.
- **The gateway** routes nothing here, since this VM serves nothing, but
  watches its SSH and, with `GATEWAY_STATUS_KEY` set, shows its runs and
  what Renovate proposes on the admin dashboard, read over SSH by a key
  bound to `scripts/status.sh` alone (docs/02-install.md, section 5). The
  VM resolves through the Pi's AdGuard, as every LAN host does.
- **The token**: [../docs/secrets.md](../docs/secrets.md) says where it
  lives and how to rotate it.
- **Read [AGENTS.md](AGENTS.md) before changing anything here.**
