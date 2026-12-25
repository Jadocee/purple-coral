# AGENTS.md

The briefing for whoever changes this directory. Read it before changing
anything, with the estate's [AGENTS.md](../AGENTS.md). It says what exists
and what must hold. Why each choice was made is in
[docs/decisions.md](docs/decisions.md).

## 1. The goal

Renovate for the whole estate, on a VM of its own on the Proxmox host. Once
a week, on Monday morning in Sydney, it reads the repository's
`renovate.json5` and opens or refreshes a pull request into `dev` for each
pin with a release at least three days old. It merges nothing. A GitHub
workflow, started by hand, is its fallback
(`../.github/workflows/renovate.yml`). An hour after each run, Trivy scans
every image the estate pins, and alerts on each high or critical
vulnerability a newer package fixes that no scan before it found.

What the VM holds is a token that pushes to the branch every host deploys.
So nothing else runs here but the scan, which is given no secret. Nothing
reaches the VM but SSH from the Pi and the admin range. Its containers
reach the resolvers and HTTPS on the internet, and nothing at home.

Still open: a run against GitHub with the operator's token, the VM's
memory measured on one, and a scan on the VM (section 7, items 1 to 3).

## 2. Architecture

[README.md](README.md) draws the VM and lists its timers.

- `setup.sh` is the install order: packages, preflight, validate, host,
  firewall, pull, schedule. `make reload` repeats all but preflight, after
  a changed `.env` or checkout. Neither runs the smoke test, which its
  timer and `make smoke` do. The pull step removes every image the
  pins no longer name.
- `renovate-run.timer` starts `scripts/run.sh`: one run of `compose.yaml`'s
  Renovate, rootless as the account `renovate`, its container removed when
  it ends.
- `renovate-scan.timer` starts `scripts/scan.sh` an hour later: Trivy,
  `compose.yaml`'s second job, once for each line of `estate-images.txt`.
  `scripts/findings.py` keeps what it found in
  `/var/lib/selfhost-renovate/scan`, and says what is new.
- `renovate-alert@.service` runs `scripts/alert.sh` on the failure of the
  run, the scan, the smoke test or the health check, while `ALERT_URL` is
  set.

## 3. Invariants: do not break these

1. **The token is in `.env` alone**, mode 600. It reaches Renovate in the
   environment of one run: `run.sh` exports it, `compose.yaml` names it as
   a bare key, and the container goes with the run. Renovate's clone, whose
   remote carries the token, is on a tmpfs and goes with the container too,
   a killed run included. Nothing puts the token on a command line:
   `smoke.sh` gives it to curl on standard input. `validate.sh` fails:
   - an `.env` that anyone but its owner can read
   - a token not shaped as GitHub writes one
   - a `compose.yaml` that gives it a value, or keeps the clone off its
     tmpfs
   - its value in any file of this directory that git holds.
2. **Renovate's container holds nothing it does not need**: `cap_drop:
   ALL`, `no-new-privileges`, a PID limit, no port and no privilege. It
   mounts its cache volume and its clone's tmpfs alone, so never Podman's
   API socket. `validate.sh` fails each, from the stacks' model as
   `../tools/quadlet.py` reads `compose.yaml`.
3. **One run a week, inside the digest window.** `RENOVATE_RUN_AT` in
   `scripts/lib.sh` is the run's time. `schedule.sh` writes it into the
   timer. `validate.sh` holds it to `renovate.json5`'s timezone and its
   digest group's schedule, and checks it with `systemd-analyze` where it
   can. `RENOVATE_SCAN_AT`, the scan's, is held an hour or more after it,
   in the same zone.
4. **One Renovate at a time.** The workflow runs by hand alone, through
   `run.sh` on this `compose.yaml`. `validate.sh` fails it with a schedule,
   an image of its own or another script. `make run` starts the unit, which
   systemd never runs twice at once.
5. **`compose.yaml` holds the VM's two pins**, Renovate's and Trivy's, by
   tag and digest, moved by `renovate.json5`'s docker-compose manager.
   `validate.sh` fails a manager for `renovate.yml`, and a task after a
   move that `RENOVATE_ALLOWED_COMMANDS` would refuse.
6. **The account reaches the resolvers' 53 and HTTPS on the internet, with
   home refused first.** Renovate and Trivy run rootless, as `renovate`
   (`STACK_UID`), through pasta, so what their containers send leaves on
   the account's own sockets.
   - The output chain holds that UID to the resolvers' 53, then refuses
     IPv6 and every private address, this VM's loopback among them, then
     allows HTTPS.
   - Nothing is forwarded. The input chain accepts SSH from the Pi and
     `ADMIN_SUBNET` and nothing else. What is left is logged as it is
     dropped, but for broadcast and multicast.
   - The table also passes, on `LAN_IF`, the few ICMPv6 types a LAN host
     needs to answer `smoke.sh`'s ping of `ff02::1` (the estate's
     docs/decisions.md, A VM's own firewall lets its IPv6 check fail).
   - `validate.sh` walks the rendered table. `smoke.sh` proves it from a
     container of the account's: HTTPS on the internet, the control, passes,
     while another port there, the Pi and a resolver's 443 are refused.
7. **Proxmox's firewall around the VM** is the other VMs' file with this
   VM's values. In: the Pi's SSH, and the admin range's SSH and ping. Out:
   the resolvers, the Pi's 443 with its Squid and the public internet,
   listed. `validate.sh` walks it both ways, at every port and address a
   rule names and a fixed few, IPv6 included, and holds its internet to the
   complement of table inet renovate's private set. `smoke.sh` fails while
   the VM can open the Pi's 80, or a host of the LAN answers it over IPv6.
8. **The estate's baseline, packages and resources check**, as every host
   has them ([../docs/decisions.md](../docs/decisions.md), "Hosts").
   `host-prep.sh` runs `tools/host-baseline.sh`, setup's first step runs
   `tools/host-packages.sh` and `renovate-health.timer` runs
   `tools/host-health.sh`. `smoke.sh` reads all three.
9. **A move waits three days, names a digest and waits for a person.**
   `renovate.json5` sets `minimumReleaseAge` at its top, and no rule waits
   less than three days. GHCR dates no tag, so a rule lets its moves through
   with a note to look up the date, or they would be held for good.
   `validate.sh` fails without that rule. It extends `docker:pinDigests` and
   `helpers:pinGitHubActionDigests`, and nothing in it merges by itself.
   `validate.sh` fails each. It also fails any setting of Renovate's in
   `compose.yaml` beyond those it holds, since `RENOVATE_EXPOSE_ALL_ENV`
   would hand the token to the commands a move runs.
10. **Trivy's container holds nothing it does not need**: `cap_drop: ALL`,
    `no-new-privileges`, a PID limit, no port, privilege or credential, and
    its own volume alone. It is in the profile `scan` alone, so nothing
    but `scan.sh` starts it. `validate.sh` fails each.
11. **The run and the scan keep apart.** The scan's unit is ordered after
    the run's, and `make run` refuses while a scan runs: together they
    would want more memory than the VM has.
12. **The scan's list is the estate's pins.** `../tools/estate.py` makes
    `estate-images.txt` with `docs/facts.md`, each image on its host's
    platform. Renovate's moves carry it, CI fails it stale, and
    `validate.sh` fails a line `scan.sh` cannot take.
13. **A finding is reported once.** The first scan is taken as known,
    silently. A later one alerts on what is new, and that becomes known
    only once the alert is delivered.

## 4. Relationship to the estate

- **The repository.** Renovate reads `renovate.json5` from GitHub, not from
  this checkout, and runs `tools/estate.py` there after each move. The scan
  reads `estate-images.txt` from GitHub's default branch too, and this
  checkout's copy when GitHub does not answer. The checkout supplies what
  runs them: `compose.yaml`, the scripts and the units.
  It is a sparse clone of this directory and `tools/`, with the root's
  files, as every VM's is.
- **The workflow** runs the same `run.sh` on GitHub's runner, by hand, with
  `RENOVATE_TOKEN` from the repository's secrets. The operator sets that
  secret too, for the fallback to work.
- **The gateway** routes nothing here, since this VM serves nothing. It
  lists the VM all the same, by `VM_RENOVATE_HOST`, the same in both `.env`
  files.
  - The Pi drops it from its sshd and wg-easy's API, and refuses it the
    recovery tools.
  - Uptime Kuma asks whether its SSH answers, which is what notices the VM
    off.
  - With `GATEWAY_STATUS_KEY` set, the dashboard reads this VM's state over
    SSH as `renovate-status`, whose one key runs `scripts/status.sh` and
    nothing else (docs/02-install.md, section 5). Its two Renovate tiles
    show the last run, the next, and the pull requests open, refreshed from
    GitHub every six hours by `renovate-status.timer`.
  - The dashboard's Updates group reads no `check-tags.sh` report from
    here: the pins are Renovate's and Trivy's, which Renovate proposes
    itself.
  - The VM resolves through the Pi's DNS, as every LAN host does, and may
    use its Squid for its own packages.
- **Proxmox** holds it as a guest beside the three others (the gateway's
  docs/08-proxmox.md, section 10, and docs/01-proxmox.md here).

## 5. Decisions already made: do not silently revert

[docs/decisions.md](docs/decisions.md) holds each decision in force, one
section each: what it is, why it stands and what a naive change would
break. Before changing a component, search that page for its name and read
every section that names it. A change to behaviour a section describes
updates that section in the same commit.

## 6. Conventions

- **Comments** convey intent. No narration of what a line obviously does.
- **Australian English**, with the estate's typography and writing rules
  (the estate's AGENTS.md, section 5). Write "section N", never a section
  sign. Wrap lines at about 76 to 78.
- **The pins** are Renovate's and Trivy's images in `compose.yaml`, by tag
  and digest. No page of current state names their versions
  (`../docs/facts.md` has them).
- **Option names** are verified against the pinned release's source or
  documentation, not memory: the token's permissions against Renovate's own
  list at its pin (docs/02-install.md, section 2).
- **Secrets** come from `.env` alone, never `compose.yaml`, a template or a
  script.
- **Scripts.** `setup.sh` is the install order and the only place it
  exists. A script is a step, a unit `schedule.sh` installs or a make
  target, which `validate.sh` checks of every one but `lib.sh` and
  `render.sh`.

### Workflow for any change

```bash
make validate     # the gate
make reload
make smoke
```

## 7. Known gaps

[docs/gaps.md](docs/gaps.md) holds the gaps still open, numbered, so a
reference to an item of section 7 reads there. Read them before changing
what they name.

## 8. What was run, and what it showed

[docs/records.md](docs/records.md) holds the latest run of each part of
this VM that no automated check repeats, with what it did not run.
