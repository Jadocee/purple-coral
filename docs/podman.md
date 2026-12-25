# Podman

Every host runs its stacks under Podman, from Debian 13's own packages
([decisions.md](decisions.md), "Podman, from Debian 13, with Quadlet").
[tools/quadlet.py](../tools/quadlet.py) reads each directory's `compose.yaml`
and `stacks/` as Compose would, and renders one Quadlet unit for each service.
Quadlet makes a systemd service of each unit, and systemd starts, restarts and
orders them.

## Where each host's stacks run

| Host | Podman | Units, as Quadlet reads them | Their environment | Started by |
|---|---|---|---|---|
| the Pi | root's | `/etc/containers/systemd/gateway/` | `/etc/selfhost-gateway/env/` | `gateway.target` |
| the Zero | root's | `/etc/containers/systemd/standby/` | `/etc/selfhost-standby/env/` | `standby.target` |
| the media VM | root's | `/etc/containers/systemd/media/` | `/etc/selfhost-media/env/` | `media.target` |
| the apps VM | the account `apps`, `PUID` | `/etc/containers/systemd/users/<uid>/` | `/etc/selfhost-apps/env/` | `apps.target`, the account's |
| the personal VM | the account `personal`, `PUID` | `/etc/containers/systemd/users/<uid>/` | `/etc/selfhost-personal/env/` | `personal.target`, the account's |
| the Renovate VM | the account `renovate`, 2000 | none: each run is one container, removed when it ends | `/etc/selfhost-renovate/env/` | `renovate-run.timer`, through `scripts/run.sh` |

- A unit is named for its container: `gw-traefik.service` runs `gw-traefik`.
- A rootless account keeps its images, containers and volumes under
  `/var/lib/selfhost-<host>/podman`, in a session that lasts without a login.
- Each environment file is its owner's alone, mode 0600. A unit's command line
  carries no secret.

## Commands

Each Makefile and `setup.sh` runs [tools/stack.sh](../tools/stack.sh), as root
or as the host's account, whichever the host's `scripts/lib.sh` says. It asks
sudo for root when the caller is not.

| Command | What it does |
|---|---|
| `make up` | brings the units up to date and starts the target. A unit that changed, or that started before a setting, a secret file it binds or a render it reads changed, restarts. Each is waited for until healthy, or until its container has run for 45 seconds where it has no health check, with a line every 30 seconds naming those still starting or not yet healthy, so that a first start's minutes of health checks never look like a hang. One that does not come up, or whose image cannot be had, is named and costs itself alone ([Running and restarting](#running-and-restarting)). On the media, apps and personal VMs it is setup's `stack` step, which first pulls or builds what is missing |
| `make down`, `make restart` | stops every service and returns once each has stopped, or restarts every unit |
| `../tools/stack.sh . check` | names each unit, environment file and running container that `make up` would change, and exits 1 where there is any. It changes nothing |
| `make ps` | shows each unit's state and its container's, health included |
| `make logs` | follows every container's log in the journal |
| `../tools/stack.sh . logs <service>` | shows one service's log from every container its unit has run. The last 100 lines unless `-n`, `-f` or `--since` say otherwise |
| `../tools/stack.sh . exec <service> <command>` | runs a command in the running container |
| `../tools/stack.sh . run <service> [command]` | runs the service once, in a container removed when it ends |
| `../tools/stack.sh . podman <arguments>` | runs Podman as the stacks run it, root's or the account's, such as `podman system df` |

Name a service as the stacks do, `traefik`, or as its container, `gw-traefik`.
Each unit runs its container with `--rm`, so `podman logs` shows the running
container alone. The journal keeps the rest:
`journalctl CONTAINER_NAME=gw-traefik`.

## How it differs from Docker

Each behaviour below was read in Podman's or netavark's source, or observed on
Debian 13's Podman under systemd.

### Running and restarting

- **systemd keeps the containers running.** A service's restart policy
  becomes its unit's `Restart=`. systemd starts a new container at each
  restart and counts them in `NRestarts`, which each `smoke.sh` reads. The
  count survives a `daemon-reload`, and resets when the unit is started by
  other means.
- **`make up` queues its starts, and waits itself.** A unit whose start never
  turns healthy is retried for good, and each retry queues again the starts of
  the units ordered after it, so a `systemctl start` of the target would never
  return. `make up` queues the starts with `--no-block` and says every 30
  seconds what it still waits for. A unit systemd has restarted twice, or five
  times where it has no health check, is given up with those that wait for it,
  and the rest are waited for until none has come up for 10 minutes. It then
  names what is not up, with the last lines of what each has logged, its
  secrets hidden, and fails ([decisions.md](decisions.md), A stack's start is
  queued, and its wait has limits).
- **An image that cannot be had keeps its service as it is.** `make up` pulls
  what is missing before it changes a unit. A service in place whose new image
  cannot be pulled or built goes on as it was, a new one is left out, and both
  are named at the end. An app of the media VM's whose first account could not
  be made is held the same way. So is a service of the personal VM's that would
  move to another image, while no archive can be made before it does, since most
  of them migrate their data as they start and none goes back
  ([personal/docs/05-operations.md](../personal/docs/05-operations.md),
  Updating). A second `make up` waits until the first has queued its starts
  ([decisions.md](decisions.md), One service that cannot start costs itself
  alone).
- **`../tools/stack.sh . up <service>` takes that service alone**, with those it
  waits for. Any other's change waits for the next `make up`.
- **A health check that hangs would be the last.** Podman 5.4.2 reads a
  check's `timeout:` once its command has ended, and starts no other until
  then. So each ends by itself: the units give curl and wget the `timeout:`,
  and any other program has a limit in the stack
  ([decisions.md](decisions.md), A health check ends by itself).
- **Dependencies.** A dependency the stacks mark `restart: true` restarts its
  dependents with it. Any other is wanted, not required, so one service's
  restart takes no other down. gluetun's members follow it, and
  `media-heal.timer` rejoins any left in an old namespace
  (media/docs/05-operations.md).
- **A stopped stack has no containers**, since each unit runs its container
  with `--rm`. With a stack stopped, `podman volume prune` and
  `podman system prune --volumes` would remove every named volume, and
  `podman image prune -a` every image. Never run the first two. Run the third
  only with the stack up.
- **A missing external volume stops its unit.** Podman would make a missing
  named volume, empty, as it starts the container. A lost `gw_authentik_db`
  would then come back blank, and the night's backup would keep that. So each
  unit checks its external volumes before it starts and fails naming the one
  missing.
- **A tmpfs starts empty**, as Docker's did. Podman would otherwise copy into
  it what the image holds at that path, with the image's owners.
- **Logs go to the journal**, each line tagged with its container's name. Every
  host keeps it on the disk, where `journalctl -b -1` reads the boot before
  ([decisions.md](decisions.md), The journal is kept on the disk on every
  host), and the Pi's is capped at 512 MB. A health check's run writes nothing
  there: its result stays in the container's state, which `podman inspect`
  reads (Health checks write nothing to the journal, in the same page).

### Networks

- **No network has a name service.** aardvark-dns answers NXDOMAIN for every
  outside name on an internal network, and on any other forwards from the
  host, where the firewall cannot tell which container asked. So every
  network is made with `--disable-dns`. A container asks its resolvers itself,
  from its own address. It finds a neighbour by a hosts line at the address the
  stacks fix for it. Each `validate.sh` holds every line to the stacks.
- **Nothing keeps one network from another but the estate's rules.**
  netavark drops nothing between networks, where Docker did. On the Pi, the
  Zero and the media VM, the host's nftables template drops what one bridge
  sends another. On the apps and personal VMs, a table inside the account's
  network namespace does it.
- **Published ports keep the client's address.** On a rootful host netavark
  translates each port in nftables. A connection from the host to its own
  address keeps that address too: from the Pi, Traefik sees `PI_LAN_IP`. On a
  rootless VM the account's relay takes each connection, so the host's table
  sees the client and the container sees the relay.
- **A container on two networks leaves by the first by name**, as the
  firewalls were written for. netavark gives every default route the same
  metric, so each network is made with a metric by its place among the
  host's (`stack_route_metric` in [tools/podman.sh](../tools/podman.sh)).
- **Every network has its gateway**, the subnet's first address, internal
  networks included. Without one, Podman's Docker API reports the gateway as
  `<nil>`, which Dozzle's Docker client cannot parse, so Dozzle stopped at
  start. An internal network still gives its containers no default route. The
  Pi's firewall drops what a container on an internal network sends to its
  bridge's address for a published port (gateway/docs/decisions.md).
- **Ports below 1024 are open to any account** inside a container's own
  network namespace, as Docker set them. Podman leaves the limit at 1024.
  [tools/podman.sh](../tools/podman.sh) sets it in every host's Podman
  settings, with `ping_group_range`. A container on the host's network keeps
  the host's own.

### Security and settings

- **Capabilities.** Every service drops all of them and adds back what a run
  of its start showed it needs, which each `validate.sh` holds service by
  service, and every set is part of Podman's default. wg-easy holds `NET_ADMIN`
  alone, for its tunnel, and gluetun `NET_BIND_SERVICE` with it, for its DNS.
  Podman's defaults leave out `NET_RAW`, `MKNOD` and `AUDIT_WRITE`, which
  Docker's held, and `DAC_READ_SEARCH`, which opens files past a container's
  mounts.
- **AppArmor.** Where the kernel has it on, as the media VM's has, root's Podman
  runs each container under a profile of its own, `containers-default-` and a
  version. Debian's profile for crun, which confines nothing, would come to
  stand beside it, and a container's processes could then not signal one
  another. The host step turns that profile off, and the health check fails a
  container that runs under any label but Podman's own (docs/decisions.md,
  Root's containers under Podman's AppArmor profile alone). Rootless Podman
  gives a container no profile.
- **The API the socket proxies read** is Podman's, from `podman.socket`, on the
  Pi and the media VM. It speaks Docker's. Unconfined, it would answer every
  read the proxies refuse, so each proxy's policy is what stands between a
  reader and the rest (gateway/docs/03-security.md).
- **No proxy variable reaches a container unasked.** Podman would copy the
  caller's proxy variables into the container. Every host's Podman settings
  turn that off.
- **The estate's Podman settings cannot be undone silently.** Podman reads
  each `.conf` in `containers.conf.d` in byte order, a later file winning key
  by key. The host step refuses each of the estate's keys that a later
  drop-in sets otherwise, naming the file (`stack_conf_refuse_undone`).
- **Every image names its registry.** Debian's Podman searches no registry
  for a short name. Every pin and every build's upstream stage names its
  registry, `docker.io/` for Docker Hub, and `tools/estate.py digests` fails
  one that does not. A pin names its digest as well, so a reload during an
  internet outage still runs.
- **NVIDIA's card** reaches Jellyfin through CDI. The toolkit's
  `nvidia-cdi-refresh` writes `/var/run/cdi/nvidia.yaml` at each boot and
  after each driver upgrade, and the unit, started after it, names the
  device from it. The spec's hooks write into each container's root, which
  Debian 13's crun has made read-only by then where the service asks for it,
  so such a service has a tmpfs wherever they write
  (media/docs/decisions.md, Ollama's read-only root with the card).
- **Podman's packages are Debian's**, at floors like the rest
  (`tools/host-packages.txt`). As root, `tools/host-packages.sh --check`,
  which `make smoke` runs, asks `podman info` whether the runtime, conmon,
  netavark, aardvark-dns and pasta are those packages' own. Podman looks under
  `/usr/local` first, so a newer build left there would otherwise run unseen.

### Rootless hosts

- A service the stacks run as a numeric user runs under `keep-id`, so that
  user is the account outside the container. Any other service runs with root
  as the account, and every other ID in the account's subordinate ranges.
- Rootless Podman cannot shift the owners of an image's files. So for each
  user a service runs an image as, it copies all of them once, as the first
  container starts, and the store holds the image twice. It flushes each file
  and keeps the store locked meanwhile, which on a hard disk outlasts the 300
  seconds a unit has to start. So `tools/stack.sh up` makes the copy before it
  starts any unit, and `stack_run` before a one-off. Each says so
  (`stack_copy` in `tools/podman.sh`).
- The host's table holds the account's egress by its UID.
- Each unit waits for `network-online.target`. Debian reaches it only when
  some unit asks, so the host step has the system ask at every boot.
- sudo leaves the caller's environment behind, so `tools/stack.sh` and
  `tools/images.sh` read the account's `PUID` from `.env` themselves.
