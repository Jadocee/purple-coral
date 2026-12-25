# Decisions across the estate

Each section is a decision in force for every host: what it is, why it stands
and what a naive change would break. Each directory's own decisions are in its
`docs/decisions.md`.

A change to behaviour a section describes updates that section in the same
commit. A decision that is reversed is replaced, with the reason, so the page
holds only what is in force.

## Layout

### One repository, a directory per host (2026-11-06)

The estate is one repository. Each host's stack is a directory of its own:
`gateway/`, `standby/`, `media/`, `apps/`, `personal/` and `renovate/`.

**Why.** A change across the Pi and a VM is one commit and one review. The
gateway's parity checks always find their sibling in a full clone. One CI
covers every directory.

**Do not** split a directory back out. Each change across hosts would need a
pull request per repository again, and a parity check that finds no sibling
only notes it.

### Each host checks out what it runs (2026-11-06)

The Pi holds a full clone at `/opt/selfhost`. The Zero and each VM hold a
sparse clone of their own directory and `tools/`, the scripts the hosts share.

**Why.** The Pi's checks and dashboard read every sibling. No other host needs
another's configuration, and none should hold it.

**Do not** give a VM a full clone to save a step. It would carry the Pi's and
the other VMs' configuration for nothing.

### What the hosts do alike is one file in tools/ (2026-12-25)

A script that several directories need keeps its path in each, since units,
Makefiles and pages name it there, and holds what is that host's own: its lists,
its paths, its reasons. The rest is in `tools/`, which every checkout holds. A
shell script sources it, by the `STACK_TOOLS` its `lib.sh` sets. Python imports
it, with `python3 -I -B` and `tools/` put first on its path, so root writes no
bytecode into the checkout. A script a container mounts by itself,
`scripts/render.sh` and Postgres's `start.sh`, is a link to the file in
`tools/`, as a container sees nothing beside what is mounted.

**Why.** Each directory held its own copy of the same thirteen scripts, about
6,000 lines alike. A fix made in one did not reach the others: by 2026-12-25
more than forty faults were differences between copies.

These stay copies, for a reason each:

- `gateway/scripts/proxmox-host.sh` and `proxmox-vm.sh` travel over SSH to a
  host with no checkout.
- The two Pis' `lib.sh`, `dns-health.sh` and Unbound's configuration, which is
  `unbound.conf` on the gateway and `gateway.conf` on the standby. The gateway's
  `validate.sh` compares each pair byte for byte, and keepalived and Unbound read
  the last two where they stand.
- The two Pis' `setup.sh`, `schedule.sh`, `alert.sh`, `heartbeat.sh` and
  `failover-setup.sh`, and the gateway's backup and restore, share a shape with
  the VMs' and little text.
- Each VM's model of its own firewall is the rule its ruleset is held to.

**Do not:**

- Add an argument to a shared function for one host's sake. A host that differs
  does its part in its own file.
- Name an image in a `.py` file. Renovate and `tools/estate.py` read pins in
  shell scripts, stacks, Dockerfiles and workflows.
- Give a unit a path in `tools/` that a directory's own script stood at. An
  installed unit keeps its path between a pull and the next reload.

## Images

### Every image pinned by tag and digest (2026-11-06)

Each stack and each Dockerfile's upstream stage names an image as
`name:tag@sha256:<index digest>`.

**Why.** A tag is a pointer its publisher may move, and some publishers move
theirs by design. The digest names the bytes of the multi-platform index, so
every host runs the same image whatever the registry later does. Every
`validate.sh` and `tools/estate.py digests` refuse an image pulled without a
digest. Each `check-tags.sh` reports a tag that now names another image as
`rebuilt`.

**Do not** drop a digest to save a step. The pin would then mean whatever the
tag names at the next pull.

### A public registry: this repository's packages on GHCR (2026-12-25)

CI builds the images made here from each directory's Dockerfiles, into this
repository's packages on GHCR. A host pulls the image built from exactly its
own files and domain, and builds it otherwise ([registry.md](registry.md)).
The packages are public, as the repository is, so a host pulls them without a
token. They were private while the repository was.

**Why.**

- Nothing in them is private any more. The Dockerfiles, the patches and the
  stacks that name each image are in the repository, and so is the set of
  them.
- No host needs a GitHub credential to deploy. A token in every host's `.env`
  would be one more secret to leak, for nothing while the packages are
  public. `GHCR_USER` and `GHCR_TOKEN` stay for packages made private: a
  classic token with `read:packages` alone, as the gateway setup's `registry`
  step holds it.
- Homarr's, BentoPDF's and Inbox Zero's images carry the household's domain,
  so the workflow builds them for the secret `ESTATE_DOMAIN` only while the
  repository is private. Otherwise the hosts build those three, and the domain
  is never published.
- CI publishes on a push to `main` alone, with the workflow's own token and no
  stored secret. A release candidate builds the same images and publishes
  nothing.
- An image's reference is a hash of its inputs: its files, its build
  arguments and its platform. No host runs an image built from other files,
  and CI never writes a reference twice.
- No signatures. Nothing on the hosts would verify one, and the reference
  already binds an image to its inputs.

**Do not:**

- Publish an image built for the household's domain while the packages are
  public. Anyone could read the domain from it.
- Give a workflow a repository variable. A run's log prints it, and the logs are
  public with the repository.
- Pull by tag alone. A host could run an image built from other files.
- Drop the local build. A host with the registry down, or meeting an image it
  has not published, could not deploy.
- Publish from every branch again. A reference is written once, so a branch
  that wrote it first, before the reviewed change merged, would be what every
  host ran.

### The images made here are published, not built on each host (2026-11-06)

CI builds each image made here once, from the reviewed files, and publishes it
to the registry above. A host pulls the image built from exactly its own
inputs, and builds it only when the registry has none or refuses it
([registry.md](registry.md)).

**Why.**

- **Checked once, before any host.** Each patch's build asserts what it
  changes and fails when upstream moves it. The Images workflow runs that on
  each release candidate, so a release that breaks a patch fails there, not on
  a host halfway through `make update`.
- **The same bytes on every host.** A reference names its inputs, and CI
  writes each once. Every host with the same files runs the same image, and an
  image a host ran before can be pulled again by its reference.
- **One source at deploy time.** A build fetches from npm, GitHub, Debian's
  archive and upstream's registry. A pull needs GHCR alone, so a host deploys
  while any of those is down or slow.
- **Less work on the hosts.** The Pi is the household's DNS, VPN and sign-in,
  and a build there takes the CPU, memory and storage those need.
  FlareSolverr's build upgrades Debian's packages over upstream's image and
  Inbox Zero's rewrites every page it serves. A pull writes the layers alone.
  CI builds the Pi's images for `linux/arm64` under QEMU.

**Weighed and set aside:**

- Each host building every image. Each would need every build's sources and
  time, and a broken patch would show first on whichever host built it.
- Sending every change upstream instead. Where a change fixes upstream's bug,
  [upstream.md](upstream.md) names what would retire it. The rest are this
  estate's own rules, such as no third-party fetch and no tunnel past the
  gateway, which an upstream serving everyone has no reason to take.

**Do not:**

- Give a host a token that can write packages. A reference is written once,
  so the first image pushed under it, checked or not, is what every host would
  pull.
- Drop a patch's assertion to make CI's build pass (the next section).

### Patched upstream images are kept (2026-11-06)

Fourteen of the sixteen images made here change upstream's image, and the other
two, the personal VM's household job and its Up fetch, are this tree's own. Nine
serve a file from the household's own origin that a page or job asked a third
party for. Beyond that, Homarr's runs Valkey in Redis's place and FlareSolverr's
runs Debian's current Chromium. Inbox Zero's and Audiobookshelf's run on a
read-only root. Aurral's leaves out its tunnel program and limits guesses at its
Subsonic API, and Traefik's carries its CrowdSec plugin. Each change is small,
and its build asserts what it changes ([upstream.md](upstream.md)).

**Why.**

- A page that asks a third party for a script, a font or an icon tells it the
  household's address and when the app is in use. A script it serves runs
  with the app's own session, so whoever controls that address controls the
  page.
- Some upstream images run what the estate refuses everywhere else: a
  Chromium months behind its fixes loading indexers' pages, a tunnel from the
  internet past the gateway, a start that fetches code from a plugin
  catalogue, or a root that must stay writable.
- Apps that need no patch were weighed against the two that need the most,
  changedetection.io and BentoPDF. Each patch is small, and its build fails
  when upstream moves what it changes, so a release cannot silently undo it.

One app's pages do ask third parties, and its image is not patched for it: a map
of the world is more than this estate can serve, so a browser fetches Dawarich's
from two sites. They serve it pictures and lettering, and no script. The policy
its route sends names those two and lets the page ask no other
(gateway/docs/decisions.md, Dawarich, and what its pages may ask of others).

**Do not** drop a patch's assertion to make a build pass. The patch would
then do nothing, unnoticed.

### Every Postgres starts through one start script (2026-12-09)

The eight Postgres servers, Authentik's on the Pi and seven on the VMs,
start through `config/static/postgres/start.sh`, on each host a link to
`tools/postgres-start.sh`, mounted read-only and run ahead of the image's own
entrypoint. It does three things the image does not.

It refuses a start that would make an empty cluster beside a full one. From
18 the image keeps its cluster in `/var/lib/postgresql/<major>/docker`, so a
new major's image on old data finds no cluster of its own and initialises
one, silently, and the app migrates it and looks like a working install with
every row gone. An older major beside a newer cluster is refused too, since
it would serve the data as it stood before the upgrade, and so is an image
older than 18, whose `PGDATA` is elsewhere. A directory below
`/var/lib/postgresql` that is not a major's number is not looked at, so a
cluster set aside is renamed out of the way.

It serves a cluster only once it is finished. The image runs initdb in
`PGDATA`, then makes the app's database in a temporary server, and at every
later start takes any `PG_VERSION` it finds there for a finished cluster. A
first start cut short between the two leaves a server without its app's
database, and one cut short sooner a server that never starts. So the script
has the image's own `docker-ensure-initdb.sh` make the cluster beside
`PGDATA`, in `docker.making`, and gives it the name `docker` once it is
finished. Whenever a start is killed, the next one finds a finished cluster or
none.

A cluster in `PGDATA` that was never finished, as the image alone leaves one,
is renamed `docker.unfinished`, in place of any before it, and a new one is
made. It has no `PG_VERSION`, no `global/pg_control` or, unless `POSTGRES_DB`
is `postgres`, no database of its own. Postgres numbers what is made after
initdb from 16384. A cluster that holds a database, a tablespace, a table or a
shared catalog's file of such a number, or whose `pg_database` names the app's
database, is never set aside, whatever it lacks, nor is one the server's
account cannot read whole. So where a damaged filesystem has lost the app's
database, the app fails in plain sight rather than start on an empty one. The
control file's next number is no such sign: a server left without its app's
database takes numbers past 16384 within a minute, for autovacuum's statistics
of the catalogs. What is set aside holds nothing an app wrote and can be
removed. A cluster that an earlier copy of the script left part way through
`CREATE DATABASE` holds `base/16384` and no database, and is taken for a full
one: its log says the database does not exist, and it is renamed by hand.

Each server's health check asks `pg_isready` over TCP. The image's temporary
server listens on its socket alone, and over the socket it would pass before
the app's database exists.

It sizes the server to its host. `PG_MEMORY_PERCENT`, set in each stack, is
the share of the host's memory, or of the container's limit where that is
smaller, the server plans for: a quarter of it as `shared_buffers`, three
quarters as `effective_cache_size`, a sixteenth as `maintenance_work_mem`,
and `work_mem` from what is left over 100 connections, each held within
bounds and never below the image's own default. The rest is the same
everywhere: `wal_compression=lz4`, `checkpoint_timeout=15min`,
`random_page_cost=1.1` and `jit=off`. A `-c` in a stack's `command` after
`postgres` still wins.

**Why.** Each server holds one app's database, tens of megabytes to a few
hundred, on a Pi's SD card or a VM's SSD, where the image's defaults assume
neither. On the Pi's settings, 19.0 under `pgbench` ran 2% more transactions
and wrote 205 MB of WAL where the defaults wrote 446 MB
(gateway/docs/records.md, PostgreSQL 19 on the Pi), and on an SD card the
writes are the wear. The queries are an app's short ones, where JIT's compile
costs more than it saves, and flash makes a random read nearly as cheap as a
sequential one. Planning by share keeps each server inside what its host
has, and `tools/estate.py postgres` fails a server that does not start
through the script, names no share or has its health asked otherwise, and a
host whose shares pass half its memory.

A name that only a finished cluster takes cannot be out of date. A marker
written before initdb and removed after it can: a start by the image alone, or
by a copy of the script from before the marker, finishes the cluster and leaves
the marker, and the next would set aside a cluster in use.
`tests/postgres.sh` kills a first start at six moments and tries each case above
on the pinned images, PostGIS's among them (personal/docs/records.md, Postgres's
start script).

A major moves with its data carried across: on the Pi by `pg-upgrade.sh`
(gateway/docs/decisions.md, Postgres 19, carried between majors by
`pg-upgrade.sh`), on a VM by a dump with the old major and a replay into the
new before its tag moves.

**Do not** mount a server's volume anywhere but `/var/lib/postgresql`, or
set `PGDATA`: the guard looks only there. Do not take the script out to get
past a refusal. The refusal is all that stands between a new tag and an
empty database that looks like a working one. Do not count more as unfinished
to repair more: a cluster in use that is set aside gives its app an empty
database just as quietly.

## Hosts

### Debian 13 (trixie) on every host (2026-11-23)

- **The VMs** run Debian 13's generic cloud image, which a script on the
  Proxmox host installs (the next decision). Root has a password that only
  the console takes. The operator is a member of `sudo`.
- **The Pis** run 64-bit Raspberry Pi OS Lite, which is Debian 13 with the
  Pi's own archive beside it.
- `tools/host-baseline.sh --check` fails a host on any other system.
- The estate moves to Debian 14 all at once, after 14's first point release
  and before trixie's full support ends on 2028-08-09. Once Debian names 14
  stable, `tools/estate.py floors` and the dashboard's Host packages tile say
  so.

**Why.** One system keeps one of everything: one archive for the floors, one
baseline and one Podman. trixie has full support until 2028-08-09 and LTS
until 2030-06-30. It packages NVIDIA's 550 driver, the last for the media
VM's Pascal card, which DKMS builds against trixie's own kernel. The root
password is the way back in through Proxmox's console when sudo or SSH fails.

**Weighed and set aside:**

- Ubuntu 26.04 LTS: a second system, with its own archive, Podman, snap,
  netplan and Pro's prompts.
- Fedora CoreOS and Flatcar: their own container engine, NVIDIA's driver only
  as a module built apart, and no apt for the baseline.
- Alpine: NVIDIA's driver is not supported on musl, and OpenRC runs none of
  the units.
- Proxmox's containers instead of VMs: they share the host's kernel and need
  a container engine nested inside.

**Do not:**

- Install a VM from another system. The floors and the baseline are trixie's,
  and `--check` fails it.
- Move one host to Debian 14 alone. The floors are read for one codename at a
  time.
- Give the media VM a kernel from trixie-backports. The 550 module does not
  build against it (media/docs/01-proxmox.md, section 3).

### The LAN VMs made by script from Debian's cloud image (2026-12-07)

- `gateway/scripts/proxmox-vm.sh` makes each of the four LAN VMs on the
  Proxmox host, from Debian 13's generic cloud image pinned by URL and
  SHA-512 (the gateway's docs/08-proxmox.md §10).
- Renovate proposes Debian's newest weekly build in a month's first week,
  and `tools/estate.py vm-image --write` sets the SHA-512 from Debian's
  `SHA512SUMS` on the move's branch. Each VM upgrades its packages on its
  first boot, so a newer build each week would buy little.
- cloud-init runs the first boot alone, from two files the script writes as
  snippets: the address on `ens18`, the operator with keys and a password,
  root's password, OpenSSH from trixie-backports and what `make setup` needs.
  The script checks the result through the guest agent, then turns cloud-init
  off for good and removes its drive.
- The generic image, not `genericcloud`, for Debian's full kernel.
- The network is the image's own: netplan, systemd-networkd and
  systemd-resolved. IPv6 keeps its link-local address and takes no router
  advertisement.
- Secure Boot is on, with Microsoft's keys enrolled in the EFI disk, as
  Proxmox's wizard sets it.
- No USB tablet (`--tablet 0`). It places a pointer on a graphical console,
  and the VMs have none, only a text console whose keyboard stays. Proxmox
  names the gain: a host of console-only guests saves "some context
  switches" (`qm(1)`, `tablet`). `qm set <vmid> --tablet 0` takes it out of
  a VM made before, at once where USB hotplug is on, as Proxmox has it by
  default.

**Why.** The clean install is run again and again until the estate is stable,
and the installer was the part of it done at a console by hand, a screen at a
time. The image needs no console. The script holds the settings each VM's
page sets out, so a VM is one command, and `tests/proxmox-vm.sh` boots the
script's own files on the pinned image under QEMU. With cloud-init off after
the first boot, nothing rewrites the VM at boot, as nothing did after the
installer.

**Weighed and set aside:**

- The netinst installer with a preseed file: the installer's boot line edited
  at the console or a remastered ISO, and the whole installer run each time.
- Proxmox's own cloud-init fields (`ciuser`, `ipconfig0`, `sshkeys`): they
  name the NIC `eth0` where the estate's pages and checks expect `ens18`, and
  cannot pin OpenSSH, install the agent or give root a password of its own.
- A template VM, cloned for each: a fifth disk to keep current, with one
  machine ID and one set of host keys in every clone until each is reset.
- `genericcloud`: its kernel is Debian's cloud flavour, cut down to virtual
  hardware, and the media VM holds a real card.
- cloud-init left on: it would look for a datasource at every boot, and a
  drive put back later with a new instance ID would rewrite the network and
  the accounts.

**Do not:**

- Leave the cloud-init drive or `cicustom` on a VM once it is made.
- Write a password into the snippets in the clear. They hold SHA-512 crypt
  hashes, and the passwords are shown once, at the end.
- Hand a VM over without the agent's check. A first boot that half failed
  would leave one with no operator, no agent or OpenSSH below its floor.

### The rootless VMs' bulk on a data disk from the HDD (2026-12-15)

- `gateway/scripts/proxmox-host.sh --hdd` makes the Proxmox host's second HDD an
  LVM thin pool, `hdd/hdd`, sized as Proxmox's own Disks > LVM-Thin sizes one,
  and adds it as storage `hdd`. It adopts a pool made there by hand. `--check`
  fails any thin pool missing, inactive or 90% full, and notes one its guests'
  disks overcommit (the gateway's docs/08-proxmox.md §6).
- `gateway/scripts/proxmox-vm.sh` gives the apps and personal VMs a data disk of
  64 GiB from it, as `scsi1`, wherever the host has the storage. The media VM
  keeps its library HDD whole.
- In each of the two, `tools/data-disk.sh`, the setup's `storage` step, gives a
  blank disk two ext4 partitions, `backup`, a fifth of the disk up to 200 GiB,
  and `podman`, the rest. It mounts each by label with `nofail`, at
  `BACKUP_DEST`'s parent and at the stack account's home, where Podman keeps its
  images and containers, and makes the account's `user@PUID.service` require the
  home's mount.
- A disk grown on the host by `qm resize` has `podman`, when it is the last
  partition, grown into the room by the next run of the step, its filesystem
  with it, both while mounted. Room past another partition is left unused, and
  said so.
- `CONFIG_ROOT` stays on the OS disk, on the SSD.
- The data disks are `backup=0`, left out of the host's weekly dumps.

**Why.** The SSD's thin pool, about 137 GiB, holds every guest's system, and
their disks already pass it on thin provisioning alone (the gateway's
docs/08-proxmox.md §10), while the second HDD held nothing of the estate's. The
apps and personal VMs' images, some 10 GB and 5 GB, and fourteen nights of
archives each, grew on the SSD. An image is read as its container starts and an
archive written once a night, so neither wants the SSD's latency, which
`CONFIG_ROOT`'s databases do. The archives on the HDD also outlive the SSD that
holds what they protect, which beside `CONFIG_ROOT` they did not. A thin pool
gives each VM a block device of its own, with nothing shared between guests to
guard, and takes from the HDD only what each writes. The account's manager
requires the home's mount, so a disk missing at boot keeps the stack down, where
Podman would otherwise start afresh on the OS disk and pull every image onto the
SSD. `nofail` keeps the VM booting to SSH either way. The images come back with
a pull, and the archives are a backup with a copy of their own off the host, so
a dump of either would double the dump for nothing. `podman` is the table's
last partition, so a disk that fills is grown in place, with nothing copied and
the stack up: ext4 and XFS each grow while mounted.

**Weighed and set aside:**

- The HDD passed through whole, as the media VM's library is: it would be one
  VM's, where two need it.
- A directory storage holding qcow2 files: a filesystem of the host's beneath
  each guest's, for nothing the thin pool lacks.
- ZFS: its cache wants memory the 16 GB host has given its guests.
- `CONFIG_ROOT` on the data disk as well: the databases would wait on the HDD.

**Do not:**

- Mount the data disk without `nofail`. A missing HDD would hold the VM at an
  emergency shell, reached through the console alone.
- Drop the drop-in that makes `user@PUID.service` require the home's mount. With
  the disk missing, the stack would start on an empty home on the SSD.
- Put a partition after `podman`. The step grows the last partition alone, so
  room the host adds would be left unused.
- Take `backup=0` off a data disk. Every dump would carry the images and the
  archives again.

### A VM's shared values come from the Pi, through a pipe (2026-12-11)

Each value a VM's `.env` shares with the gateway's reaches it from the Pi:
the gateway's `make vm-env VM=<the VM>` prints them, and the VM's
`make env-import` writes them, the two joined by a pipe on the admin machine,
which reaches both over SSH (`tools/vm-env.py`).

- Sent as they are: the zone, the Pi's and the VM's addresses,
  `ADMIN_SUBNET`, the time zone, `ALERT_URL`, `ADMIN_SSH_KEYS`, the backups'
  recipient, the registry and its account, and Dozzle's pair.
- Renamed on the way: the VM's seed as `SSO_SEED`, each client's secret as
  `<APP>_SSO_CLIENT_SECRET` and the VM's profiles as `COMPOSE_PROFILES`.
- Worked out: `DNS_SERVERS` from `DNS_VIP` or the Pi's address, and the
  Renovate VM's `GATEWAY_STATUS_KEY` from `make renovate-key`'s key.
- A key goes only where the VM's `.env.example` names it, and a value empty
  on the Pi is not sent. `COMPOSE_PROFILES` is set only over the example's
  value, since the VM's own is the one the Pi copies.

**Why.** Each VM's install had a dozen values copied by hand from the Pi's
`.env`, three of them secrets, and a seed mistyped by a character showed only
as `invalid_client` at the first sign-in. The admin machine already reaches
both hosts, and the Pi's sshd answers the LAN, or `ADMIN_SUBNET` alone once
  `TRUSTED_ADMIN_NARROW=1`, so the pipe opens
nothing new. No value lands on a disk on the way, in an argument or in a
terminal's scrollback: the export refuses a terminal, and the import reads
standard input. The import refuses input meant for another VM, cut short or
carrying a key the VM does not take from the Pi, and then writes nothing.

**Weighed and set aside:**

- The VM fetching from the Pi over SSH: a key of the VM's on the Pi, and an
  SSH path from a VM into the boundary host, which the firewall now refuses.
- The Pi writing to each VM: a key on the boundary host that can rewrite
  every VM's `.env`.
- A file copied with `scp`: the secrets would rest on the admin machine.
- Every value sent: `HOST_REBOOT_TIME`, `BACKUP_OFFBOX_REMOTE`, the heartbeat's
  values and `LAN_IF` differ by host on purpose, each off-box key above all.

**Do not:**

- Let the export write to a terminal by default.
- Write anything when the input is incomplete, another VM's or holds a key
  the VM's `.env.example` does not name.
- Set a VM's own `COMPOSE_PROFILES` from the Pi's copy once it differs from
  the example.

### One operating-system baseline for every host (2026-11-06)

`tools/host-baseline.sh` runs from each `host-prep.sh`, and each `smoke.sh`
reads it with `--check`. It sets:

- unattended-upgrades for Debian's security suite and point updates, and on
  the Pis for Raspberry Pi OS's archive, which alone carries the kernel and
  firmware
- a reboot at `HOST_REBOOT_TIME`: 01:30 on the Zero and the VMs, the
  operator's choice on the Pi, which also reboots once a week by its own
  timer (gateway/docs/decisions.md, The Pi reboots once a week, after the
  router)
- the SSH policy, sudo-rs, su for the group `sudo`, the kernel's settings and
  the journal kept on the disk, each a section below

**Why.** The containers were pinned and read release by release, while the
systems under them were patched when someone remembered. On 2026-11-05 an
OpenSSH advisory left nothing able to say whether any host still took
passwords.

The SSH policy is written only while an account that can sudo holds a key the
policy accepts, or while no SSH server runs. So the baseline never locks the
operator out, and the smoke test fails until it is written. `ADMIN_SSH_KEYS`
in `.env` installs the operator's public keys first, added and never removed.

The gateway's CrowdSec bouncer stays out of unattended-upgrades, held at its
pin. The Proxmox host gets the same baseline as steps
(gateway/docs/08-proxmox.md §6), with root's logins by key, since the VMs'
pages reach it as root.

**Do not:**

- Turn on the Pi's automatic reboots without choosing the time. Ingress,
  sign-in and the VPN stop with it.
- Write the SSH policy without the key check. A host set up with a password
  would lock its operator out.
- Add a vendor's repository to the origins. A night's upgrade would move a
  package nobody read.

### Each host's packages at versions the repository names (2026-11-07)

`tools/host-packages.txt` names every package a host runs outside its
containers. Each `setup.sh` installs them in its first step, `packages`, and
again at each `make reload` or the standby's `make setup`. Each `smoke.sh`
reads them.

- **The gateway's CrowdSec bouncer** is pinned exactly, from its vendor's
  repository, and held with apt-mark.
- **Debian's packages**, Podman's among them, have floors: the archive's
  newest build when last raised. `tools/estate.py floors` and the
  dashboard's Host packages tile report a newer build, and
  `floors --write` raises the floors (2026-11-20).
- **age**, where Debian builds no release the estate needs, is built from
  its Go module's source at an exact version and installed in
  `/usr/local/bin` (2026-12-07), and age-keygen, the module's other command,
  beside it on the Pi alone (2026-12-25). Renovate proposes each release.

**Why.**

- A host rebuilt today ran other packages than one built a month before,
  while the images were pinned to bytes. An exact pin, held, is what a person
  chose. Renovate proposes each bouncer release, and each host's next reload
  installs it once merged.
- The vendors' keys are committed and their fingerprints held by
  `tools/estate.py`, so no install trusts that day's download.
- Debian's archive keeps only the newest build of each package. An exact pin
  would stop installing at the next security release, and a hold would keep
  that release off the host.
- A floor still has to move, or a host that stopped updating would pass every
  check. `tools/estate.py` reads trixie, its point updates and its security
  suite, which Renovate's deb datasource cannot. It counts a build only once
  amd64 and arm64 both have it.
- A package newer than its pin is refused, not downgraded. A host with
  Docker's engine is refused, as its rules would filter the containers'
  traffic beside Podman's.

**Do not:**

- Pin Debian's packages exactly. A fresh install fails at the next security
  release, and a hold keeps the security updates off.
- Drop the bouncer's hold. An upgrade by hand would move it onto a release
  nobody read.
- Fetch the keys at install time. What is trusted would be whatever that
  day's download serves.
- Install a package by a vendor's script. It runs as root and installs the
  newest release, not the pin.
- Raise a floor to one architecture's build. The other architecture's hosts
  would stop at the packages step.

### Podman, from Debian 13, with Quadlet, on every host (2026-11-27)

Root's Podman runs the stacks on the Pi, the Zero and the media VM. A service
account's Podman runs them on the apps, personal and Renovate VMs. Each
container is a systemd unit that Quadlet makes from the directory's
`compose.yaml` ([podman.md](podman.md)).

**Why.**

- No daemon holds every container as root. systemd starts each unit at boot,
  restarts it and keeps its log in the journal. On three VMs nothing of the
  stacks is root at all.
- Podman's packages are Debian's and move with its security updates. Docker's
  engine was six packages from a vendor's repository, moved by hand.
- Every floor is raised to trixie's newest build as the archive moves on,
  Podman's dependencies have floors too since 2026-12-02, and
  `tools/host-packages.sh --check` fails a host whose Podman runs a binary that
  is not those packages' own.
- The stacks stay Compose files, read as Compose read them by
  `tools/quadlet.py`. Their syntax, Renovate's manager, every check and
  `docs/facts.md` stayed as they were.

**Weighed and set aside:**

- Podman 6, upstream's line. A static build or one made in CI is no package
  that Debian's security team patches.
- trixie-backports. It is outside the security suite.
- Docker rootless. It is still a daemon per account, from a vendor's
  packages.
- podman-compose. It reimplements Compose, with no units of its own.
- Kubernetes manifests for `podman kube play`. Every stack would be
  rewritten for nothing on a single host.
- k3s or Nomad. Each is an orchestrator, for hosts that each run alone.

**Do not:**

- Run Compose against Podman's socket. A long-lived service would hold every
  container's life again, and the units, their ordering and their restarts
  would be lost.
- Give a rootless VM's account a sudo rule. The stacks would be root's in all
  but name.
- Turn a network's name service back on. An internal network's containers
  would resolve nothing outside, and the rest would ask through the host,
  where the firewall cannot tell them apart.
- Install Podman from another repository than Debian's. The floors and the
  security updates would no longer cover it.
- Leave a newer Podman (or a helper of its) under `/usr/local`, or point a
  `containers.conf` at one. Podman looks there for netavark and aardvark-dns
  first, and `make smoke` fails the host.

### A stack's start is queued, and its wait has limits (2026-12-25)

`tools/stack.sh up`, which `make up`, `make update` and each setup's stack step
run, queues the target's start and each restart with `systemctl --no-block`,
then waits itself (`stack_wait`, tools/podman.sh). Every 5 seconds it reads
each unit's state, its queued job and its restarts in one `systemctl show`, and
its container's health from Podman. Every 30 seconds it says what it still
waits for. A unit systemd has restarted twice is given up, and with it each
that has not started and waits for it. The rest are waited for until each is
up, no unit has come up for 10 minutes or an hour has passed. A unit without a
health check is up once its container has run for 45 seconds, and is given up
at its fifth restart. A service named to `up` is waited for with those it
depends on, and a unit the operator masked is not waited for. Whatever is not
up at the end is named, and `up` exits 3 (the next section).

Each unit that keeps failing, has failed, is unhealthy or has been starting for
a minute is then named with the commands that show its logs, and with why, as
`tools/stack-why.py` finds it:

- the last ten lines of its container's log, and of its unit's journal, where
  Podman and crun say why a container never started
- what its container's last failed health check said
- one line on what AppArmor refused its container's processes, where the
  kernel's log holds any refusal of theirs

A line that repeats is shown once, with how often, and a long one loses its
middle. Every value that the units' environment files and `.env` hold under a
secret's name is printed as `[hidden]`, plain or escaped, and so is whatever
has the shape of a secret.

**Why.**

- A unit whose start never turns healthy times out, and `Restart=always`
  starts it again for good. Each retry queues again the starts of the units
  ordered after it, so the target's start job never ends, and a blocking
  `systemctl start` of it never returns. Under systemd 257, a stand-in for
  gluetun that never turned healthy, with two units after it, held
  `systemctl start` past 90 seconds while systemd restarted it 20 times
  (standby/docs/records.md, The stack's wait and its limits). A media VM's
  stack step was seen waiting there with nothing more printed.
- A restart queued finds its unit active until the job runs, so a unit with a
  job queued counts as not up. Otherwise the wait could end before a changed
  unit restarted.
- A changed unit that is still starting is restarted too. systemd joins a
  start queued for it to the one under way, so the container of its old
  definition would run on, and the next `up` would find nothing changed. One
  that is stopping starts again from the new definition without that.
- Every unit's start budget is 300 seconds but one on the personal VM, at 420.
  The longest chain of starts, each ordered after the one before, is also the
  personal VM's, at 1,320 seconds. Ten minutes with no unit coming up is longer
  than any one start systemd allows, and a slow chain that keeps coming up is
  never cut short.
- Twice rather than once, so that a single failed start is retried before the
  step gives up. gluetun's second restart comes about 10 minutes after the step
  starts it.
- A service without a health check that dies seconds after each start is
  running at most looks, so the wait took it for up. The 45 seconds count from
  when its container runs, and outlast the 30 that Decluttarr sleeps before it
  exits with every key refused. It has five restarts
  rather than two, as one that dies until its database answers is on its way
  up. They are counted whatever a look finds. Counted only where it found the
  unit running, a unit that would have lasted from its third start was given up
  when a look fell between two starts.
- The wait once ended at the first unit it gave up. What was still starting
  then went unwaited for and unnamed, and each setup stopped there, with no
  timer and no archive, on a VM whose other services were all up.
- A service named to `up` stays queued for one it depends on that keeps
  failing, or starts without it after a failed start. Waited for alone, it
  ended the wait after 10 minutes in the first case, with nothing on the
  failure, and passed it in the second.
- The operator of a failed step has its transcript, and shares that. The
  commands alone left the reason on the host.
- A service may log its own password, or its database's address with the
  password in it. The names in `.env` say which values are secret. The shapes
  cover what `.env` never held, such as a password an application makes up at
  its first start. The reader opens those files itself, so no value is on a
  command line.
- Podman removes a container as it fails, and its health log with it. So each
  look keeps the failed health checks of the units not yet up, and their
  processes, as AppArmor's lines name a process and not its container.

**Weighed and set aside:**

- One deadline for the whole wait, as the 600 seconds after the start were.
  One short enough to matter cuts a slow chain, and one long enough holds a
  broken start for as long.
- `JobTimeoutSec=` on the target. systemd would cancel the job, but nothing
  would say which unit held it.
- Stopping the unit that keeps failing. A tunnel that comes back on its own
  would then stay down. systemd goes on retrying, and the step names it.

**Do not:**

- Start a target, or a unit ordered after another, with a blocking
  `systemctl start`. Its job waits for every start ordered before it, which
  one unit that never turns healthy holds for good.
- Count a unit with a job queued as up, whatever its state.
- Have the wait print a line of a log but through `tools/stack-why.py`, which
  hides the secrets in it.
- Set the stall limit below the longest one unit's start budget, which that
  unit's own start would then trip.

### One service that cannot start costs itself alone (2026-12-25)

`tools/stack.sh up` exits 0 with every service up, 3 where all are but those it
names and 1 where it could put nothing in place, as when the stacks do not
render. It looks for each new image before it changes a unit. A service in
place whose new image cannot be pulled or built goes on as it was. A new one is
left out, and with it each that requires it. So is each container
`STACK_WITHOUT` names, or it goes on as it was where it runs. The media VM's
`stack` step names there each app whose first account it could not make. One
that `STACK_KEEP` names keeps the image it has. The personal VM's names there
each service about to move to another while it could make no archive first
(personal/docs/decisions.md, An archive comes before any service in place moves
to another image). `up` says which it left and exits 3. Those it names stay out of each later `up`, one
of another service included, until a run that sets it again. A service in place
that would newly wait for one left out goes on as it was, and a new one starts
without it. A service renamed counts as a new one, so the old one goes even
where the new one is left out.

An `up` of named services takes those and what they wait for. It leaves any
other's change alone, for the next whole `up` to take and restart.

One `install` or `up` of a stack runs at a time. A second says that it waits,
and goes on once the first has put its units in place and queued their starts,
not once they are up. What a run changed and was stopped before it restarted,
the next `up` restarts: a unit whose own files are newer than its container.

`tools/setup-vm.sh` drives each VM's `scripts/setup.sh`. A `stack` step that
exits 3 does not stop the run. Nor does a step in the directory's `LATE`, one
the timers do not rest on: the media VM's from `jellyfin` to `ollama`, the
personal VM's `household`, Renovate's `pull` and each VM's first archive. The
run names each as it fails, takes the rest, exits 3 and ends with a line for
each, saying what tries it again. Any other step that fails stops it, and it
exits 1. `tools/reinstall.sh` goes on from a 3 to the restore, and exits 3 too.

**Why.**

- The VMs' services are separate tools for separate people. A media VM's
  install was seen to stop at its stack step with 21 of its 24 units healthy.
  It had no archive, no alert and no timer for its backup, its healer or its
  smoke test, all for three services nobody had used yet.
- Podman pulls a missing image as its unit starts, for no longer than the
  unit's start budget, and systemd tries again for good. Left to that, one
  image a registry refuses holds the wait to its limit, and a service moved to
  an image it cannot have is stopped for nothing.
- A registry that refuses one image for its limit on pulls refuses the next as
  well, each after two minutes of Podman's own tries. So it is asked for no
  other in the same run, nor is one that does not answer, and no image twice.
- A pull never ends where the registry takes the request and then says nothing
  (observed, Podman 5.4.2), nor does a build whose base image comes from it.
  Each is ended at two hours.
- An `up` of one service once put every changed unit in place and restarted
  that one alone. The rest ran on under their old definitions, with nothing left
  to tell the next `up`.
- A run makes its units before it pulls. Two at once, and one that waited long
  for an image put its older units over those the other had just put there.
- An image made here can take 41 files from npm and GitHub, one by one. Podman
  asks again after a lost connection, and never after a 429 or a 503 (observed,
  buildah 1.39.4). So a build is tried three times, 10 and 30 seconds apart,
  and one that fails keeps none of the others from being made.
- The gateway's and the standby's setups still stop at their stack step. The
  steps after it configure the services it starts, and the household's DNS,
  tunnel and sign-in rest on them.

**Weighed and set aside:** the timers installed before the stack. A backup, a
healer and a smoke test would then run against a stack that is not there, and
alert on each run until it was.

**Do not:**

- Read a 3 as success where the caller goes on to use one of the services.
  `make` turns any of these into its own 2, so what needs the status calls the
  script.
- Start an app whose first account could not be made. It would give the account
  to its first visitor, and at the next boot too, so `up` takes away the unit of
  one that does not run.
- Keep a step out of `LATE` for the account it claims or the key it makes. A run
  that stops there leaves the account as open, and costs the timers too. `AGAIN`
  names what to run again for each step that reads the key.
- Call a step as a condition, in an `if` or before `||`. `set -e` is then off
  for the whole of it, so a command that fails part way through passes
  unnoticed. A late step runs in a shell of its own instead.

### sudo is sudo-rs on every host (2026-11-23)

`tools/sudo-rs.sh` puts Debian 13's sudo-rs in the original's place. The
baseline runs it at each `host-prep.sh`, so at a host's next `make reload` or
the standby's `make setup`.

- The original stays installed. dpkg diverts it to `sudo.ws`, and a
  `dpkg-statoverride` on `/usr/bin/sudo` holds it without its setuid bit.
- `/usr/bin/sudo` is a two-command wrapper. It adds 022 to the caller's
  umask, as the original does, then runs sudo-rs. `visudo` is visudo-rs.
- `selfhost-sudo-rs`, an empty package built on the host, depends on both
  and is protected, so neither apt nor dpkg removes either.
- Raspberry Pi OS's `010_global-tty` is set aside, and `sudoedit` is gone.
- `--undo` puts the original back and holds it there. `--release` ends the
  hold.
- The Proxmox host has no sudo to replace. Its shell is root's.

**Why.**

- The original is C and setuid root. Its memory errors have given ordinary
  accounts root before, Baron Samedit (CVE-2021-3156) among them. sudo-rs is
  memory-safe, reads the same `/etc/sudoers` and PAM files, and has Debian
  13's security support.
- Nothing changes until sudo-rs reads the host's policy without a warning and
  lets root, the group `sudo` and the setup account run commands as root. A
  later failure puts the original back, so the switch cannot lock the
  operator out (`tests/sudo-rs.sh`).
- The original stays because Raspberry Pi OS's `rpi-eeprom` needs it, and
  because its policy and PAM files are what sudo-rs reads.
- The override sits on `/usr/bin/sudo` because dpkg looks an override up by
  the file's packaged name. One on `sudo.ws` was undone by the original's
  first reinstall.
- sudo-rs 0.2.5 runs a command with its caller's umask, 002 on Debian 13, so
  root's files would be writable by their group, which logrotate refuses.
  The wrapper restores 022. From sudo-rs 0.2.7 it is redundant.
- The first sudo after the switch asks for the password again, since sudo-rs
  keeps its own record.

**Do not:**

- Remove the original. The Pi's bootloader updates go with it, and so do the
  policy and PAM files.
- Put the override on `sudo.ws`. The original's next upgrade would be setuid
  again.
- Link `/usr/bin/sudo` to sudo-rs while sudo-rs is older than 0.2.7. Every
  file root makes would be writable by its group.
- Take sudo-rs from trixie-backports. The security suite's updates would no
  longer reach it.
- Count on `sudoedit`, `--askpass` or I/O logging. sudo-rs 0.2.5 has none of
  them.

### su for the group sudo alone (2026-12-12)

The baseline makes `/usr/bin/su` root's, of the group `sudo` and mode 4750,
under a `dpkg-statoverride`. Only root and the group `sudo` can run it, and
dpkg gives the su each upgrade of util-linux unpacks the same owner and mode.
`make smoke` fails a su that any other account can run, or one no override
holds. The Proxmox host is run as root alone and takes no baseline, so its su
is as Proxmox ships it.

**Why.**

- A compromised service holds an unprivileged account: its container's, or on
  the apps, personal and Renovate VMs, rootless Podman's service account. su
  let that account try the operator's password, which guards sudo, with no
  limit but PAM's two-second pause after each failure. Now it cannot start su.
- The operator loses nothing. Every account that can sudo is in the group,
  and root passes any mode.
- How To Secure A Linux Server asks for the same (below).

**Weighed and set aside:**

- `pam_wheel` in `/etc/pam.d/su`, as the guide does it. The file is one of
  util-linux's configuration files, so once it is edited, an upgrade that
  changes it asks which to keep. unattended-upgrades leaves such a package for
  a person, and su's security updates would wait.
- Removing su. util-linux is essential to Debian, and root's own use of su is
  harmless.

**Do not:**

- Edit `/etc/pam.d/su` to the same end, for the reason above.
- Set su's owner or mode by hand. The next host step puts the override's back,
  and so does dpkg at util-linux's next upgrade.

### SSH hardened on every host, and installed where it is not (2026-12-02)

The baseline's SSH policy:

- Keys alone: ML-DSA-44 with Ed25519, Ed25519 or ECDSA in a file or on a
  FIDO key and RSA from 3072 bits, read from `~/.ssh/authorized_keys` alone.
- Logins for the groups `sudo` and `ssh-users` alone. `renovate-status` is in
  the second.
- Post-quantum key exchange alone: ML-KEM and sntrup761, each with X25519.
- AES-GCM alone, and no compression.
- The post-quantum host key, ML-DSA-44 with Ed25519, first, then Ed25519 and
  an RSA one of 3072 bits or more where a host already has it.
- Local forwarding alone. Three tries, 30 seconds to log in and each login's key
  in the journal.

A host with no SSH server gets Debian's, with the policy written before the
package is unpacked. With no key in place, on a terminal, the step asks for
one. From an SSH session, a changed policy is kept only once a fresh login
works, and is put back otherwise or at a hang-up
(gateway/docs/03-security.md, "SSH on every host", and `tests/ssh.sh`).

**Why.**

- Each VM's and the standby's firewall admits SSH from the admin range and the
  Pi alone. The Pi's own admits the LAN until `TRUSTED_ADMIN_NARROW=1` (the
  gateway's docs/gaps.md, item 10). The policy guards what they cannot: a key copied off a laptop, a session recorded now and
  decrypted later, and a LAN device's guesses.
- Post-quantum key exchange protects a recorded session from a later quantum
  computer. Every client the household uses speaks it: OpenSSH from 9.0 and
  PuTTY from 0.78.
- AES-GCM is out of the Terrapin attack's reach (CVE-2023-48795) whatever the
  client. ChaCha20-Poly1305 needs strict key exchange at both ends, which
  OpenSSH added in 9.6.
- Compression shares one dictionary across a session's channels, which
  OpenSSH 10.6 shows leaks one channel's secrets to another. A LAN link gains
  nothing from it.
- RSA under 3072 bits falls short of NIST's 128-bit strength.
- `AllowGroups` makes the group the grant, so a service account given a key
  by mistake logs in nowhere.
- A reload spares the session it runs in, so only a fresh login proves a new
  policy. `make smoke` reads `sshd -T` back setting by setting.

**Weighed and set aside:**

- curve25519-sha256 as a fallback. A recorded session would not survive it.
- An SSH certificate authority. It is a signing key to guard, for six hosts
  and one operator.
- A second factor through PAM. It is a second lock on a door that
  already takes a key alone.
- CrowdSec on `auth.log`. Every source that reaches sshd is whitelisted.
- Another port. It hides nothing on the LAN.

**Do not:**

- Add curve25519-sha256 back for an old client. Update the client.
- Add chacha20-poly1305. Clients before OpenSSH 9.6 would be open to
  Terrapin.
- Offer or make an ECDSA host key. It adds nothing that Ed25519 lacks.
- Set `AllowTcpForwarding no`. `ssh -J` through the Pi and `ssh -L` to the
  standby's AdGuard need local forwarding.
- Write the policy without the key check, or keep a changed one unconfirmed
  from an SSH session.

### OpenSSH from Debian's backports, pinned to it alone (2026-12-07)

Every host takes OpenSSH from trixie-backports, 10.6 or later, where trixie
itself has 10.0. The `packages` step writes the suite as an apt source and
pins `src:openssh` to it at 990 (`tools/host-packages.sh`), so OpenSSH's
packages come from there and nothing else does. Its floors are the suite's
newest build, which `python3 tools/estate.py floors` checks with the
release's, and unattended-upgrades takes the suite's OpenSSH as it does the
security suite.

**Why.**

- 10.6 signs with ML-DSA-44 joined to Ed25519, so a host's identity and a
  login key outlast a quantum computer as the key exchange already does.
  10.0 refuses the algorithm by name.
- 10.6 has fixes 10.0 lacks: compression's side channel between channels,
  usernames that reach a shell through `ProxyCommand` and a pattern matcher
  that no longer takes exponential time.
- Debian's own OpenSSH maintainers upload the backport, built from the same
  packaging as the release's, and the suite is signed by the archive's key.
- The pin names one source package. The suite's `NotAutomatic` keeps
  everything else in it out of apt's reach even so.

**Weighed and set aside:**

- trixie's 10.0 with the hardening it can take. It has no post-quantum
  signature.
- OpenSSH built from source, or Debian's unstable package. Neither has a
  maintainer's security updates for trixie.
- Every package from trixie-backports. The suite is outside the security
  suite, so only what needs its newer build comes from it.

**Do not:**

- Pin more than OpenSSH to the suite, or raise the pin above 1000, which
  would downgrade a package newer than the suite's.
- Leave the policy naming the post-quantum host key under an older sshd. The
  baseline leaves it out there, and `make smoke` fails until the `packages`
  step has run.
- Make ML-DSA-44 the only host key. Clients before OpenSSH 10.6 know Ed25519
  alone.

### The kernel hardened on every host (2026-12-11)

Every host's kernel takes the settings in `tools/kernel-hardening.conf`. The
baseline writes the file as `/etc/sysctl.d/zz-selfhost-hardening.conf` and
applies it with `systemd-sysctl`, the program that applies it at every boot. A
boot reads the files of every `sysctl.d` in the order of their names and keeps
the last value a setting is given. The name puts the estate's after each file
Debian 13, Raspberry Pi OS and Proxmox VE 9 ship. The Proxmox host's script
carries a copy, which `tools/estate.py check` holds equal to the file. The
settings:

- Kernel addresses hidden from every account, root's included, and the
  kernel's log from accounts without `CAP_SYSLOG`.
- Only errors and worse on the console, where an operator logs in. The journal
  keeps every line.
- ptrace of a process's own descendants alone (Yama's scope 1).
- No BPF without `CAP_BPF` until the next boot, its compiler hardened for
  every caller, and no perf events without `CAP_PERFMON`.
- No kexec until the next boot.
- No line discipline loaded, no userfaultfd and no keystroke pushed into
  another terminal (TIOCSTI) for an account without the capability.
- No core dump of a setuid program. Links, FIFOs and files in shared sticky
  directories followed or opened by their owners alone.
- No ICMP redirect taken or sent on any interface, SYN cookies, and RFC 1337's
  guard on sockets in TIME-WAIT.

`make smoke` reads each value back where the kernel keeps it. It fails one
that differs and notes one the kernel lacks, as Raspberry Pi's build of the
kernel may. It also reads the files as a boot does and fails a setting another
one sets otherwise, naming the file, before a boot undoes it. A container
shares its machine's kernel, so the sandbox's boxes and the tests' containers
neither write nor read the settings. `tests/kernel.sh` reads each back in a
guest with a kernel of its own, Debian's, after the media VM's host step and
after a reboot, beside the file Raspberry Pi OS ships.

**Why.**

- Each setting closes a step that code running as an unprivileged account
  takes towards root: a kernel address that defeats the kernel's own
  randomisation, a BPF or userfaultfd primitive for an exploit, a ptrace of a
  neighbouring process, or a file planted in `/tmp`. Every service here runs as
  an unprivileged account in a container, so that is the account a compromised
  service holds.
- kexec would let root replace the running kernel without a boot, and with it
  everything the boot verified.
- A redirect from the LAN can steer a host's traffic through another device.
  No host needs one: the Pi forwards into the DMZ and out of `wg0` through
  interfaces other than the one a packet arrived on.
- Debian's defaults leave several of these open: kernel addresses shown to
  root, Yama's scope 0, redirects accepted and `protected_fifos` and
  `protected_regular` at 1.
- The kernel prints its notices on the console too, each line the firewall logs
  and each AppArmor denial among them. On a VM they scrolled over the command
  and the password being typed there.
- No fault is hidden with them. A disk's errors still reach the console, and a
  kernel that panics or oopses raises the console's level itself, so all of it
  prints. A VM's first boot, whose console `gateway/scripts/proxmox-vm.sh`
  reads when it fails, comes before the host step that writes the file.
- Raspberry Pi OS sets the console's level too, in `98-rpi.conf`. Until
  2026-12-25 the estate's file was `60-selfhost-hardening.conf`, so each boot
  of a Pi undid that one setting and `make smoke` failed until the next host
  step. Of all the `sysctl.d` files the three systems ship, no other gave one
  of these settings another value after the estate's. The files the Pi's, the
  standby's and the apps VM's host steps write, which a boot reads before it
  too, give none of them.
- The values but the console's are the Kernel Self Protection Project's
  recommended settings (`https://kspp.github.io/Recommended_Settings`, read on
  2026-12-11), less those set aside below.

**Weighed and set aside:**

- The name `99-selfhost-hardening.conf`. Letters sort after digits, so a boot
  would read Proxmox's `pve-firewall.conf` after it.
- KSPP's `user.max_user_namespaces` 0. Rootless Podman on the apps, personal
  and Renovate VMs runs in user namespaces.
- KSPP's Yama scope 3, which blocks every attach. Scope 1 already keeps a
  compromised service from its neighbours' processes, and KSPP names it for a
  host that needs ptrace.
- KSPP's `kernel.modules_disabled` 1. WireGuard, nftables and Podman's
  networks load modules after boot.
- KSPP's `kernel.warn_limit` and `kernel.oops_limit` 1. A driver's warning
  would reboot the Pi, and with it the household's DNS and VPN.
- Strict reverse-path filtering. The Pi's firewall already drops a source that
  does not belong to the interface it arrived on, for `wg0` and the DMZ alike.

**Do not:**

- Change a value in `/etc/sysctl.d` by hand, or give one of these settings
  another value in a file of any other name. The next host step writes the
  estate's file again and leaves the other, and `make smoke` fails while either
  differs.
- Write or apply the settings from a container, the sandbox's boxes
  included. A privileged container's kernel is its machine's, and the BPF and
  kexec settings hold there until that machine's next boot.
- Change the file without the Proxmox host's copy in `kernel_text`, or the
  copy without the file. `tools/estate.py check` fails until both agree.

### Broadcast and multicast are dropped unlogged on every host (2026-12-25)

Each host's input chain ends by dropping the broadcast and multicast that no
rule above it accepted, without a line in the log. Only then does it log what
is left, at 5 lines a minute. `tools/estate.py check` fails a template whose
chain ends otherwise, or could once a render leaves a guarded block out
(`# block requires:` on the Pis, `#% if` on the VMs).

**Why.** The limit counts lines, whatever they say. A LAN's televisions,
phones and network devices announce themselves to every host at once, and those
packets took every line, so a connection refused at a port was not in the log.
A host needs none of them but those a rule above accepts.

**Do not** move the rule above an accept, or match a packet's type in one.
DHCP's answer and IPv6's neighbour discovery arrive by broadcast and multicast,
and the VMs accept both above it.

### A VM's own firewall lets its IPv6 check fail (2026-12-25)

Every VM's `smoke.sh` pings `ff02::1`, every host on the LAN, and fails if one
answers, which proves that Proxmox's firewall passes no IPv6. It can only fail
where the VM's own table lets an answer through. So each table passes three
things, on `LAN_IF` alone:

- in, an ICMPv6 echo reply, ahead of the drop of what conntrack calls invalid
- out, the kernel's neighbour advertisement
- in, a multicast querier's question, and out, the kernel's reports of the
  groups it hears (MLD)

The media VM's table drops nothing the VM sends, so there the two outward need
no rule. Each `validate.sh` fails a table that lacks one of them or widens it.

Little else opened, and that only while Proxmox's firewall is off. A LAN host
can ping the VM over IPv6, and root on the VM can open a connection to a host
that has just asked for its address, as root can over IPv4 at any time. The
account that runs any other VM's containers still sends no IPv6, and no VM
takes an address or a route from a router (`accept-ra: false`,
`gateway/scripts/proxmox-vm.sh`).

**Why.** Without any one of the three, the check passes whatever Proxmox does.

- Each host answers the ping from its own address. conntrack keeps no
  connection for a ping sent to a group, and starts none for an echo reply
  (`nf_conntrack_icmpv6_packet`, `nf_conntrack_proto_icmpv6.c`), so every
  answer is invalid. The kernel discards one that no ping asked for, so the
  rule opens nothing.
- A host that hears the ping asks for the VM's MAC address before it can answer,
  and the VM's kernel tells it. No socket sends that, so it has no UID, and no
  rule on a UID matches it, `meta skuid !=` included. Until 2026-12-25 the apps
  and personal VMs' tables accepted other accounts by such a rule and dropped
  all IPv6 below it. That took the kernel's answer, and the check could not
  fail on either.
- The host asks in a multicast group of the VM's. A bridge that snoops, as
  Proxmox's does, sends a group to every port until the LAN has a querier, and
  from then on only to a port that has answered it for the group.

**Weighed and set aside:** letting the kernel's neighbour solicitations out as
well. The VM needs none to be answered, and with them root on it could open a
connection over IPv6 to a LAN host that never asked for it
(apps/docs/records.md, The IPv6 check through the VM's own firewall).

**Do not:**

- Fold the echo reply into the chain's set of ICMPv6 types, which comes after
  the drop of what is invalid, or delete it as an accept nothing asked for.
- Ask for a UID in a rule for what the kernel sends itself. It has none.

### What was not taken from How To Secure A Linux Server (2026-12-12)

The baseline was read against How To Secure A Linux Server
(`https://github.com/imthenachoman/How-To-Secure-A-Linux-Server`) on
2026-12-12. su held to the group `sudo` came of it (above). The rest was in
place already: SSH by key for two groups alone, sudo for its group, security
updates unattended, which `make smoke` fails once they stop, a firewall that
drops by default on every host, CrowdSec, timesyncd and the kernel's settings.
The Pi's forward chain holds the ports its containers publish, which the
guide's Docker section asks of UFW. OpenSSH's `PerSourcePenalties`, on by
default since 9.8, does Fail2Ban's part for SSH. Each host's alerts do
logwatch's and MSMTP's.

**Weighed and set aside:**

- A TOTP code at each SSH login. It needs keyboard-interactive logins, which
  the policy refuses, and would stop renovate-status's forced command and
  every script that logs in by key. A FIDO2 key (`sk-ssh-ed25519@openssh.com`)
  is a second factor without PAM, and the policy takes one already.
- Short Diffie-Hellman moduli removed. The policy offers no key exchange that
  reads `/etc/ssh/moduli`.
- The guide's `UseDNS yes`, `Compression yes`, `MaxSessions 2` and
  `TCPKeepAlive no`. A reverse lookup at each login lets whoever answers it
  name the client in the log. Compression is refused for the reason in the
  policy. Two sessions would cut short a connection several logins share.
  `ClientAliveInterval` already ends a dead connection.
- `hidepid` on `/proc`, declined in gateway/docs/decisions.md for
  systemd-logind and polkitd.
- pwquality. Passwords here guard sudo alone, after a key has logged in. The
  VMs' are generated, and the Pi's is chosen as its card is written, where
  pwquality never sees it.
- A umask of 027 for every account. Debian 13 makes each home 0700
  (`HOME_MODE`), and every script that writes a secret sets 077 itself.
- FireJail. No host runs a desktop program, and each service runs in a
  container or under the units' sandbox.
- PSAD. The router forwards WireGuard's port alone, and WireGuard says nothing
  to a scan.
- AIDE, rkhunter, chkrootkit and OSSEC. Each keeps its database or signatures
  on the host it guards, where root, the account it would catch, can rewrite
  them. Every night's upgrades would also raise AIDE the next morning. dpkg's
  own checksums, read each week, do AIDE's part for the programs (below).
- ClamAV. Its daemon holds over a gigabyte of signatures in memory, and the
  files here are the household's own.
- A GRUB password. The Pis have no GRUB, and a VM's console is reached through
  Proxmox, whose administrator can change the VM's disk regardless.
- The guide's `accept_source_route` 0. It is the kernel's default for `all`
  already, and a source route needs `all` and the interface both.
- The guide's `log_martians` 1. It reports what reverse-path filtering finds,
  and the Pi's firewall does that filtering instead (the kernel section).
- The guide's `kernel.sysrq` 0. The keys work from a console alone: a Pi's
  keyboard or serial line, or a VM's console in Proxmox, each of which gives
  its holder the machine already.

**Do not:**

- Take the guide's kernel list whole. Its `net.ipv4.ip_forward` 0 stops the
  Pi routing and Podman's networks. Its `tcp_sack` 0 and `tcp_window_scaling`
  0 slow every transfer. Its `icmp_echo_ignore_all` 1 hides each host from a
  ping, its `accept_ra` 0 refuses the router's IPv6 advertisements and its
  `vm.mmap_min_addr` 4096 lowers Debian's 65536.

### Root's containers under Podman's AppArmor profile alone (2026-12-25)

Where root's Podman runs the stacks and the kernel has AppArmor on, as the
media VM's has, the host step turns off Debian's AppArmor profile for crun
(`stack_apparmor_prepare`, tools/podman.sh). It links the profile in
`/etc/apparmor.d/disable`, as `aa-disable` does, and takes it out of the
kernel. The stack step then makes again each container that has a process under
any other label than the profile Podman gave it, though its unit is still
starting, and no other container (`stack_stale`). `tools/host-health.sh` reads
the label of every process of every running container, and one with another
label is a breach that names the container. Its `--check`, which each smoke test
reads, also notes what AppArmor refused a container's process in the last hour.
A purge turns the profile on again.

**Why.**

- Debian's profile for crun confines nothing (`flags=(unconfined)`) and only
  gives crun a name. crun 1.21 takes any name for confinement. Under
  `no-new-privileges`, which every service here sets, it then stacks a
  container's profile on its own name, and the container's label is
  `containers-default-0.62.2//&crun`.
- Podman's profile lets a container's processes signal and trace only those
  under that profile by itself. Under the pair, every signal from one process
  of a container to another was refused. jellystat's Postgres hung in its first
  start on the media VM, and was killed at each stop.
- The half that confines nothing takes up any of the host's profiles that names
  the path of a program the container starts. FlareSolverr's Chromium ran under
  Debian's profile for Chromium as well, and could end none of its own
  processes. One container's processes can so have several labels, and the
  health check reads each.
- A running container keeps its second half when the profile goes, and can
  still take up another at the next program it starts. Only making it again
  puts it right. One that hung as it started may turn healthy in that state,
  since its signals then pass, so its unit is restarted without waiting for it.
- The link holds through a boot, a reinstall of Debian's apparmor and an
  upgrade of crun, since every load of the profiles passes over one linked
  there (media/docs/records.md, AppArmor under Debian's kernel).
- Podman's profile refuses a file or a mount without a line in the kernel's
  log. A line there is a signal, a trace or the like that a program expected to
  work. Ten of the media VM's services logged none under that profile alone, so
  a note of any names a fault that otherwise shows as a hang. It is no breach,
  as a program may also try what it need not have.
- Rootless Podman gives a container no AppArmor profile, so crun has nothing to
  stack, and the apps, personal and Renovate VMs are left as they are.
  Raspberry Pi builds its kernels with AppArmor off, so nothing is done on the
  Pis until one is started with it on.

**Weighed and set aside:**

- `no-new-privileges` left out, under which the label is right. A setuid
  program in an image could then raise a process above its account.
- `apparmor=unconfined` on the services that fail. It gives up what the
  profile denies a container, and the next service to fail would be found by
  its fault.
- A profile of the estate's own that admits the pair. It would have to follow
  Podman's at each release, and the half that confines nothing would still take
  up the host's profiles.
- Waiting for Debian or crun to change. On 2026-12-25 Debian's testing suite had
  the same profile, and by its source crun 1.32, the newest release, stacks as
  1.21 does.

**Do not:**

- Link or remove another of Debian's profiles this way because it confines
  nothing. Only crun's comes between Podman and a container.
- Judge a container by its first process. Chromium's label was another than
  that of the process that started it.
- Take a sandbox box's pass as proof. A box has no AppArmor, whatever its
  machine's kernel has. `tests/kernel.sh` runs on Debian's.

### The scheduled units that run no container are sandboxed (2026-12-11)

Each scheduled unit that runs no container carries `tools/unit-sandbox.conf`
in its `[Service]` section. Each host's `scripts/schedule.sh` reads the file
and writes its directives in. Sixteen units carry it:

- every host's alert handler, `<host>-alert@.service`
- the Pi's log prune, its wake on request and its weekly reboot
- the standby's heartbeat
- the media, apps and personal VMs' off-box push and its read-back.

The weekly reboot's unit adds one directory to write, `/etc/keepalived`, where
its handover sets keepalived's flag (gateway/docs/decisions.md, The Pi reboots
once a week, after the router). logind lets root reboot by its user ID, so the
set's missing `CAP_SYS_BOOT` costs it nothing.

The sandbox leaves each script its tree, its `.env`, `/var`, `/srv`, root's
home and the network. It takes away:

- `/usr`, `/boot` and `/etc` for writing, the host's `/tmp` and its devices
- the kernel's settings, modules and log, the control groups, the clock and
  the host name
- new namespaces, real-time scheduling, set-user-ID programs, new privileges
  and system calls outside systemd's `@system-service` set
- every capability but `CAP_CHOWN`, `CAP_DAC_OVERRIDE`, `CAP_DAC_READ_SEARCH`,
  `CAP_FOWNER` and `CAP_FSETID`.

`tools/estate.py check` fails a unit with the sandbox that runs Podman, in an
`Exec` line or in the script that line runs.

**Why.**

- These scripts run as root and talk to the network: a webhook, a heartbeat
  check, an off-box remote. Without the sandbox, code run through `curl`,
  `rclone` or what a remote answers would hold the whole machine. With it,
  that code can still read and write files, but cannot load a module, change
  a kernel setting, reach a device or gain a capability back.
- `systemd-analyze security` scores each such unit 2.6 with the sandbox,
  against 9.6 without it (gateway/docs/records.md).
- One file holds the set, so the six hosts cannot drift apart.

**Weighed and set aside:**

- The same set on the units that run Podman: the backups, the drills, the
  smoke tests, the resources check and the Pi's heartbeat. Podman needs new
  namespaces, devices, new privileges and the host's `/tmp`, and the Pi's
  units that report to Uptime Kuma run Podman after their script. A set they
  could all take would hold back little.
- `ProtectSystem=strict` with the paths each script writes. The paths differ
  by host and by script, and a path missed fails only at night.
- `ProtectHome`. rclone keeps its configuration in root's home and rewrites
  it when a remote's token renews.
- `MemoryDenyWriteExecute`. Not tried: the scripts start Python, whose
  `ctypes` callbacks can need writable executable memory.

**Do not:**

- Add `${SANDBOX}` to a unit that runs Podman. `tools/estate.py check` fails
  it, but not a call reached only through a library the script sources.
- Add Podman to a script whose unit carries the sandbox. Take `${SANDBOX}`
  out of that unit in the same change.
- Widen the set for one unit beyond a directory its script must write, named
  in that unit's `ReadWritePaths=`. Leave that unit out instead, and say why
  here.

### Root opens a container's files without following a link (2026-12-19)

A script running as root that opens a file in a folder a container writes does
so through `tools/nofollow.py`. It starts from a folder no container can
replace, a volume's mountpoint or a VM's `CONFIG_ROOT`, and opens each folder
beneath it and the file itself with `O_NOFOLLOW`, so a link anywhere below is
refused. Then it:

- reads a file only if it is a regular file, to the size it had when opened and
  no more than 64 MiB
- keeps a SQLite connection only if the file SQLite opened is the one it checked
- connects to a socket through its descriptor's path in `/proc`.

The gateway's `heartbeat.sh`, `backup.sh`, `wg-easy-config.sh`,
`wg-easy-totp.sh` and `smoke.sh` use it, as do the media VM's `setup.sh` and
`firstrun.sh`, the apps VM's `setup.sh`, the personal VM's `smoke.sh` and
`notices.py` and `tools/reinstall.sh`. A file root makes in such a folder is
made through the folder's descriptor, under a name that must not exist, and
given its owner and mode through its own.

**Why.**

- A container that writes a folder can put a link, a FIFO or another file there.
  Root follows a link by path wherever it leads, and an open of a FIFO waits
  until something writes to it.
- SQLite takes a path, and follows a link at the database's own name. It opens
  the journal, the WAL and the WAL's index with `O_NOFOLLOW`, but only as it
  first reads (SQLite 3.46.1). So the module compares the file SQLite opened as
  it connected with the one it checked, before any query runs.
- A socket's path is followed at each connect. The descriptor's path reaches the
  socket checked, whatever has been put at its name since.
- `install` sets a new file's mode by its path once the file is made (coreutils
  9.7), so a link put in its place meanwhile takes the mode to the file it
  names.
- One module holds the walk for every host. Run with `python3 -I -B`, it writes
  no bytecode into the checkout as root.

Each host's records show its reads before and after the change.

**Do not:**

- Open a file in a container's folder as root by its path, or hand the path to
  a tool that does: `open()`, `sqlite3.connect()`, `cp`, `install`, `chmod` and
  a socket's connect each follow a link.
- Test the name with `-f` or `-S` and then open it, since both follow a link. A
  test that decides whether to open uses `-e` or `-L`, so a link reaches the
  refusal rather than being passed over.
- Start the module from a folder a container can replace. It opens that one by
  its path.

### Every host's health checks run every two minutes (2026-12-12)

Every container's health check, on every host, runs every 120 seconds, with a
`start_interval` of 5 seconds. `tools/quadlet.py` writes `start_interval` as
Podman's startup check: the same command, run every 5 seconds from the start
until it first passes, which marks the container healthy and hands over to the
regular check. The gateway set this first (gateway/docs/decisions.md, Health
checks start fast, then run every two minutes), and the VMs and the standby
follow it.

`tools/estate.py check` fails a check without a `start_interval` from 1 to 10
seconds, or one run more often than every 120 seconds. A check that never
passes holds its container at starting, never unhealthy, so each host's
`make smoke` fails a container that reads starting 15 minutes after its start.
The media, apps and personal VMs' fail one that reads starting at all.

**Why.**

- Each run is a `podman healthcheck run`, a process of Podman's and an exec into
  the container, which took 91 to 118 ms of CPU on four x86 cores however
  small the command (gateway/docs/records.md, Health checks at two minutes).
- The VMs and the standby ran 47 checks, 43 of them every 30 seconds and
  gluetun's every 5: about 1.7 runs a second, some 170 ms of CPU each second,
  all day, each run waking the host's cores. At 120 seconds it is 0.4 runs, or
  some 40 ms.
- The startup check marks a service healthy within seconds of its start rather
  than a whole interval later, so a unit that waits for another, such as each
  of gluetun's members, starts sooner.

**Weighed and set aside:**

- The VMs at 30 seconds, as x86 cores make each run cheaper than the Pi's.
  The runs still cost the CPU above, and gluetun's alone ran 17,280 times a day.
- No health checks on the VMs. Units wait on them, gluetun's members and each
  Postgres's clients among them, and `make smoke` reads them.

**Do not:**

- Shorten an interval to notice a failure sooner. Nothing restarts a container
  on the label. A failure that needs telling at once belongs in Uptime Kuma or
  the host's own resources check.
- Drop `start_interval`. The service then reads starting for two minutes after
  each start, and what waits on it waits too.

### A VM's nightly jobs wait for its stack after a boot (2026-12-25)

`tools/schedule-vm.sh` has each VM's backup and smoke test run
`tools/stack.sh settled` first. In a boot's first half hour it waits until
every service is up or has had its time, 15 minutes at most, and past that it
returns at once. Its status is always 0, so what is still down is named by the
job's own check.

**Why.** The host sleeps some nights, and `Persistent=true` starts a missed job
with the boot, ahead of the stack it dumps or judges. Each then failed and
alerted, on a VM with nothing wrong.

### A reinstall with its backup put back ends with a reload (2026-12-25)

`make reinstall RESTORE=1` runs `setup.sh --reload` after the restore, on the
VMs that keep one.

**Why.** The install before the restore gives `.env` the empty apps' keys, and
the restored apps hold their own. Every step then meets the restored apps and
adopts or makes each key again.

### A health check ends by itself (2026-12-25)

Every health check has something of its own that ends it when its server takes
the connection and never answers. `tools/quadlet.py` gives curl and wget the
check's own `timeout:` as it writes the units, `--max-time` to the one and
`-t 1 -T` to the other, ahead of the options the stack gives, whose last word
counts. Any other program has its limit in the stack: `timeout 8` ahead of
`valkey-cli` and `ollama`, and `AbortSignal.timeout(8000)` in node's `fetch`.
CrowdSec's asks its LAPI's `/health` through wget. `tools/estate.py check` fails
a check with a program not known to end, a script whose request names no limit
and `timeout` ahead of a program not tried with it.

A service whose stack declares no check has none, whatever its image declares:
Podman reads an image's own from Docker's format alone, and these are OCI's.
`HEALTH_NONE` in `tools/estate.py` names each with its reason, and a service
missing from it fails.

Dozzle's alone has nothing to end it. Its `healthcheck` command waits for its answer for
good, and its image holds nothing else that could end it.

**Why.**

- Podman 5.4.2, Debian 13's, ends no check that hangs. It runs the command,
  and only once that has ended does it fail a check that took longer than its
  `timeout:` (`runHealthCheck`, `libpod/healthcheck.go`). The next is due an
  interval after that, so a check that hangs is the last its container has.
  Podman ends one itself from 5.6.0 (its release notes, 26086).
- It hid the fault it was there to show. A container whose server went mute
  still read healthy 16 minutes later, and that is all `make smoke` asks. One
  whose server was mute from its start still read starting a minute after the
  server answered again, and a stack step waits on that. Each check that hung
  held some 50 MB as well, most of it Podman's own process, a tenth of what the
  standby has.
- Each could hang. curl waits for good, and GNU's wget 15 minutes a try for 20
  tries. Of the clients the stacks run, against a server that never answered
  (gateway/docs/records.md, Health checks at a server that never answers),
  `valkey-cli`, `cscli`, `ollama` and Dozzle's were still waiting when the run
  ended, and node gave up after five minutes. Traefik's, gluetun's, Uptime
  Kuma's, `pg_isready` and `drill` ended by themselves within 30 seconds.

**Weighed and set aside:**

- A limit for Profilarr's check alone, the one seen to hang. The other checks
  through curl and wget hung alike, and the renderer's rule holds for one added
  later too.
- `timeout` ahead of every command, by the renderer. An image without one, as
  Dozzle's, would then fail every check.
- `timeout` ahead of `cscli` for CrowdSec. BusyBox's hands its timer process to
  the container's PID 1, which there is CrowdSec, and CrowdSec collects none.
  Ten checks left ten processes, 720 a day, so its `pids_limit` of 2048 would be
  spent in three days. Every exec into it then fails, and it was seen to abort
  as it could start no thread (gateway/docs/records.md, Health checks at a
  server that never answers).

**Do not:**

- Take `-t 1` from wget. GNU's tries 20 times, so `-T` alone let one run on
  for minutes.
- Add a program to `HEALTH_ENDS` in `tools/estate.py` before it has been run at
  a server that takes the connection and says nothing, or to `HEALTH_TIMED`
  before its container has been read for processes left in state Z.

### Health checks write nothing to the journal (2026-12-12)

The estate's Podman settings set `healthcheck_events = false` under `[engine]`
on every host, rootful and rootless (`stack_containers_conf`,
`tools/podman.sh`). Podman then logs no `health_status` event for each check it
runs. Each result is kept as before, in the container's state, which
`podman inspect`, `podman wait --condition=healthy` and each host's `make smoke`
read.

**Why.**

- Each check run wrote one line to the journal, and only that (observed on
  Podman 5.4.2: seven lines in 20 seconds at a 2-second interval with the
  events on, none with them off). At two minutes, the media VM's 22 checks
  wrote some 15,800 lines a day, the personal VM's 17 some 12,200 and the Pi's
  11 some 7,900. The journal keeps each on disk, and on the Pi each takes room
  under its 512 MB cap from the containers' own logs.
- Nothing reads them. Dozzle, the one reader of Podman's events here, takes a
  container's health only from Docker's `health_status: healthy` or
  `health_status: unhealthy` (Dozzle 11.6.3, `store_events.go`), and Podman's
  Docker-compatible API names each one `health_status` alone (observed). Vector
  asks for starts, deaths, pauses and resumes alone (Vector 0.64.0,
  `src/sources/docker_logs/mod.rs`).
- `podman wait --condition=healthy`, which each unit that waits on another runs
  (`tools/quadlet.py`), reads the container's state, not the events. With them
  off it returned as the container turned healthy, and timed out on one that
  never did, as before (observed).

**Weighed and set aside:**

- `events_logger = "none"`. It drops every event, the starts, stops and deaths
  that Dozzle and Vector follow among them.
- Longer intervals. The section above weighs what a check costs against how
  soon a failure shows.

**Do not:** turn the events back on to watch health from `podman events`.
`podman inspect` holds each container's last results, and `make smoke` reads
them.

### The journal is kept on the disk on every host (2026-12-25)

`tools/host-baseline.sh` sets journald's `Storage=persistent` in
`/etc/systemd/journald.conf.d/zz-selfhost.conf`, restarts journald where it
wrote that, and has it flush, which moves the lines since the boot to
`/var/log/journal`. `--check`, and so each host's `make smoke`, reads which
file journald has open and fails one in memory. Each Pi's host step caps the
journal, at 512 MB on the gateway and 32 MB on the standby. The VMs keep
journald's own cap, a tenth of the disk and at most 4 GB.

**Why.**

- Raspberry Pi OS ships `Storage=volatile` (raspberrypi-sys-mods,
  `40-rpi-volatile-storage.conf`), which keeps the journal in memory. So a Pi
  that crashed came back with nothing of what led to it, though
  gateway/docs/failure-modes.md sends the operator to `journalctl -b -1`.
- Neither Pi's cap did anything. `SystemMaxUse` counts on the disk alone, and
  on the standby the journal took its room from 512 MB of memory.
- The cards can take it. On an ext4 disk of its own the journal wrote some
  0.5 GB a day at five lines a minute, 1.2 GB at 60 and 5.7 GB at 600
  (gateway/docs/records.md, The journal kept across a boot). At 60 a year
  writes some 14 times a 32 GB card. The firewall logs at most five lines a
  minute from each of its two chains and health checks log none (above), and
  the gateway's card takes every container's lines already, in Vector's
  archive.
- Debian's own default, `auto`, keeps the journal on the disk where
  `/var/log/journal` exists. Debian's systemd makes that folder on a new
  install, and Proxmox's build of it does the same, so the VMs and the Proxmox
  host had theirs. One setting on every host that runs the baseline holds each
  to it, and one check reads them all.

**Weighed and set aside:**

- `Storage=persistent` in each Pi's own file, beside its cap. The VMs'
  journals would still rest on a folder that nothing looked for.
- log2ram, or `/var/log` on a tmpfs, which spares a card by writing the logs
  out once a day and at a clean shutdown. What led to a crash is just what it
  loses. The check fails a `/var/log` in memory.
- A shorter `SyncIntervalSec`. A reset loses about the last half minute
  (gateway/docs/records.md, The journal kept across a boot), as the kernel
  holds a written page that long. journald writes one of priority `crit` or
  above out at once, and doing so for every line would write the card once a
  line.

**Do not:**

- Take a Pi's cap away. journald would then fill a tenth of the card.
- Turn to raspi-config's own menu for it (Advanced Options, Logging). Its file
  is read before the estate's, which wins.

### Resources checked every five minutes on every host (2026-11-06)

`tools/host-health.sh` runs from each host's `<host>-health.timer` and alerts
through the host's own `alert.sh`. Its thresholds are in `.env`:

- each filesystem's space or inodes past 85 %
- memory available under 10 %
- a container past 75 % of its PID limit (2026-11-16)
- a Pi's SoC at 80 °C, or throttled by its firmware
- a filesystem `/etc/fstab` mounts at boot, not mounted (2026-12-15)
- a container of root's Podman with a process under any AppArmor label but that
  of Podman's profile alone (2026-12-25)

**Why.** Status was up or down, so a disk filling or memory running out first
showed as an outage. A host whose disk is mounted with `nofail`, as the media
VM's library is, boots without it and says nothing (media/docs/decisions.md).
Every host already alerts on a failed unit, so the check is a unit that fails.
`alert.sh` holds the first failure, reports the second with the breach named,
and reminds hourly. On the Pi each success also reaches Uptime Kuma, so a
stopped timer pages there. On the other hosts, `make smoke` fails while the
timer is not running.

A push to Uptime Kuma from each VM was weighed and left. It needs an
unauthenticated route and a token on each VM, for what the VM's own alert
already says. The Proxmox host's temperatures stay unwatched, since no guest
can read them.

**Do not:**

- Give each resource its own timer. It is five times the units for one
  decision.
- Alert at the first breach. A library scan would page the household.

### Every file dpkg installed under /usr read each week (2026-12-12)

`tools/host-health.sh` reads each package's files under `/usr` with
`dpkg --verify`, against the checksums dpkg recorded as it installed them.
Each run of `<host>-health.timer` reads packages in order for about 20
seconds and keeps its place in `/var/lib/selfhost-health/packages`, so a
sweep ends within a few hours of its start, and the next starts a week after.
A file whose checksum differs fails the unit, which alerts as any breach does,
naming the file, its package and the reinstall that puts it back. The package
is read again at every run, so the breach stands until then. A file that its
own package's script writes into as it installs passes while undoing that
write gives dpkg's checksum back. `STAMPED` in the script names each such file
and its undoing. `make smoke` reads the last result without reading a
package. The Proxmox host runs no health check, so its files go unread.

**Why.**

- Nothing checked that a host's programs were still the ones Debian shipped.
  A program an intruder altered, or a library a failing card corrupted, ran
  on unnoticed.
- dpkg brings its checksums up to date at every upgrade, so the read needs no
  database of its own and raises nothing after the nightly upgrades.
- A few packages a run keep the health unit inside its two minutes, the Zero
  included, and need no unit of their own on any host.
- How To Secure A Linux Server asks for AIDE to this end (above).
- rpi-usb-gadget 1.0's postinst writes the Pi's serial number into
  `/usr/lib/modprobe.d/g_ether.conf`, so every Pi failed the read from its
  first sweep. A reinstall writes the number again, and 1.1 ships no such
  file.

**Weighed and set aside:**

- AIDE. Its database needs rebuilding after each night's upgrades, or it
  raises them every morning.
- Every package in one run, or a weekly unit of its own. The first could
  outlast the health unit's two minutes on the Zero. The second is a unit on
  six hosts for one read.
- `/etc`, `/var` and `/boot`. A host's configuration and state live there and
  change on purpose. Debian keeps `/usr` read-only.
- Missing files. dpkg's path-exclude leaves files out by design, and a program
  that lacks one fails where it is used.
- Passing over a file its package's script writes into, whole. Any other
  change to it would go unseen.

**Do not:**

- Count on it against an intruder who holds root and knows of it. Root can
  rewrite dpkg's checksums as well.
- Raise `SWEEP_BUDGET` past a minute. The rest of the check and one large
  package share the unit's two minutes.
- Add a file to `STAMPED` that its package's own script does not write.
  Anything else that changes a file under `/usr` is what the read looks for.

### Each off-box copy read back twice a month (2026-11-06)

`tools/offbox-verify.sh` runs from a `<host>-offbox-verify.timer` beside each
host's push. It reads every byte of the newest off-box copy and compares the
size and SHA-256 its push recorded.

**Why.** The push checks only the size the remote reports. An object expired
by a lifecycle rule, replaced or truncated, or a key that can no longer read,
would otherwise show only on the day the archive is needed. One script serves
the four hosts that push, since their markers share a format. It streams, so
it needs no room. Twice a month shows a bad copy within about a fortnight.

It cannot show that a copy decrypts. No host keeps the private key, so that
drill stays the operator's
([operator-checklist.md](operator-checklist.md)).

**Do not:**

- Read back monthly. A bad copy could go unseen for a month.
- Decrypt on the host. The private key would sit beside what it protects.

### Off-box copies tried again (2026-12-22)

Each host's push unit tries a failed copy again 10 minutes on, four tries
at most within three hours (`Restart=on-failure`, `RestartSec=10min`,
`StartLimitBurst=4`). `RestartMode=direct` keeps the alert for the try that
ends it.

**Why.** The pushes start between 03:30 and 04:35, and the router reboots
itself at 04:00 on Sundays (`ROUTER_REBOOT`). The Pi's own reboot follows at
`WEEKLY_REBOOT`, and a home connection drops now and then. Each cut a copy
short, which left the host's newest off-box copy a day older, with an alert
that needed nothing done. A try that is waiting stays activating, so the
Pi's weekly reboot waits for it as for a running copy. Under systemd 257 on
Debian 13, a unit that failed twice and then succeeded raised no alert, and
one that always failed ran four times and raised one.

**Do not:**

- Move a push off the router's reboot instead. The VMs' pushes are spaced
  around one another on a shared uplink, and a reboot can still run long.
- Drop `RestartMode=direct`. Without it the same two units raised two alerts
  and five, as `OnFailure=` fires on every failed try.
- Raise the tries past four. A copy still failing after 40 minutes has a
  cause someone should hear about.

### Backups encrypted to post-quantum age alone (2026-12-07)

Each host that backs up encrypts `.env`, and every off-box copy, with age to
`BACKUP_AGE_RECIPIENT`, and that recipient is age's post-quantum one alone:
ML-KEM-768 joined to X25519, `age1pq1` and 1952 more characters. Each
`validate.sh` asks `tools/age_recipient.py`, which refuses an X25519
recipient, a plugin's, a private key and a mistyped one by its checksum. The
`packages` step builds age at v1.4.0 from its module's source
(`tools/host-packages.txt`, `tools/go/Containerfile`), and on the Pi
age-keygen with it, for [the key pair its setup
makes](#the-pis-setup-settles-the-backups-key-pair-2026-12-25).

**Why.**

- An archive copied from the bucket today could be opened by whoever breaks
  X25519 later, and the archives hold every credential the hosts have. SSH,
  TLS and WireGuard already hold against that.
- Debian's age, 1.2.1, in trixie and its backports alike, has no
  post-quantum recipient. age 1.3 added it, and 1.4 makes it age-keygen's
  default.
- The build trusts little beyond Debian: Debian's Go from trixie-backports,
  signed by the archive's key, fetches the module through Go's proxy and
  checks it against Go's checksum database, a log kept apart from the
  module's host, so a release changed after publication fails the build. It
  runs in a throwaway container, and only the static binary leaves it.

**Weighed and set aside:**

- age's release archives. Their checksums come from the same page as the
  archives.
- An X25519 recipient beside the post-quantum one. age encrypts to each, so
  the X25519 one would still open every archive.
- Debian's age until a release of it carries 1.3. Every archive made before
  then stays exposed.

**Do not:**

- Encrypt to anything but the one post-quantum recipient.
- Keep the private key on a host. It opens every archive and every `.env`.
- Merge a move of age's pin before `tests/sandbox.sh build` has built it. A
  release whose `go.mod` asks for a newer Go than trixie-backports carries
  fails there first.

### The Pi's setup settles the backups' key pair (2026-12-25)

While the Pi's `.env` holds no `BACKUP_AGE_RECIPIENT` the backups take, the
gateway setup's `agekey` step asks for one on a terminal, or makes the key
pair with age-keygen and shows its private half once
(`gateway/scripts/age-key.sh`, `make age-key`). `make vm-env` carries the
public half to every VM that backs up, so one pair serves them all.
`make proxmox-vm` asks again, before its other questions, when the personal VM
is to be made and neither the Pi nor that VM has one, and leaves that VM out
without it.

**Why.**

- The personal VM alone requires the recipient, for what its `.env` opens.
  The Pi, where its value comes from, shipped it empty as optional, never
  asked for it and passed `make validate` in silence, so an install from the
  Pi stopped at that VM's validate step, long after its questions.
- The step comes before every step that reads the value, and apart from the
  `env` step, which an existing `.env` skips, so a second `make setup` asks
  too.
- It blocks nothing. Enter, or a run off a terminal, leaves `.env` as it was
  and says what that costs. So does an answer the script cannot carry out, as
  on a terminal that cannot take a key off its screen. age-keygen comes from a
  registry, Debian's archive and Go's proxy, and where one of them refuses,
  the `packages` step names it and goes on. `make smoke` fails until it is
  built.
- The operator answers everything else on the Pi. Asking for a public half
  alone would send them off to find an age-keygen new enough, as Debian's
  makes an X25519 pair, which every `validate.sh` refuses. This one comes from
  age's own source, pin and build, so it adds nothing to trust, and it holds
  no secret.
- The script writes the private half nowhere but the terminal. It comes from
  age-keygen through a pipe, shows once on the alternate screen, which the
  scrollback leaves out, and is overwritten there. The public half goes in
  `.env` only once the operator has given the private half back, so nothing is
  ever encrypted to a key nobody stored.

Three things it cannot rule out. Until the key is given back, a Pi short of
memory may swap the script's out to its disk. A session that is recorded or
shared keeps what it shows, which the script says before it shows the key. And
tmux keeps what is copied with its own copy mode, which the script says on
tmux's terminal. It does not empty that buffer itself, as the operator may give
the key back from there.

**Weighed and set aside:**

- age-keygen run in a container and removed with it. Podman writes a
  container's output to its log unless told not to, and the run needs root.
- age-keygen built only when a pair is asked for. The build takes minutes in
  the middle of a question, and what it left would be outside the list each
  smoke test holds.
- A pair for each host. No host holds a private half either way, so more pairs
  would protect nothing, and each is one more to store and to lose.
- The personal VM's requirement made a note, as on the other VMs. Its archives
  would then lack the keys that open Ghostfolio's and Inbox Zero's data.

**Do not:**

- Put the private half in a file, an argument, the environment or a log.
- Write the recipient to `.env` before the private half has been given back.
- Replace a recipient that is set without asking. What is encrypted to it
  opens with its own private key alone.

### Every timer keeps `TZ`'s time (2026-11-28)

Each `OnCalendar=` that a host's `schedule.sh` writes names `${TZ}` from the
host's `.env`, whatever zone the host itself keeps. Renovate's run alone
names Sydney's.

**Why.** Nothing in the estate sets a host's own zone. The test hosts kept
UTC, where the Pi's 03:00 backup would run in Sydney's afternoon. systemd
refuses a timer whose zone it cannot read, so each `schedule.sh` refuses such
a `TZ` before it writes a unit, and each `validate.sh` asks
`systemd-analyze`.

`TZ`'s clock changes still apply. On the night Sydney's clocks go forward, no
time from 02:00 to 02:59 exists, and systemd skips a timer set there. The apps
and personal VMs' backups are set there, so each timer runs
`backup.sh --nightly` again an hour later (2026-11-29). That run does nothing
when tonight's archive exists. When the clocks go back, such a timer runs
once.

**Do not:**

- Write an `OnCalendar=` without `${TZ}`. `tools/estate.py check` fails it.
- Give `TZ` POSIX's `:Area/City` or a rule string. systemd refuses both.

`systemctl list-timers` shows each time in the host's own zone.

## Optional hosts

### The standby is optional (2026-11-19)

With the gateway's `DNS_VIP` and `STANDBY_LAN_IP` empty, as `.env.example`
ships them, failover is off. The Pi then reads, runs, monitors and waits for
nothing of `standby/`, the parity check included.

**Why.** The Zero buys one thing: the LAN's DNS while the Pi's AdGuard is
down. It costs a second host to patch, power and watch. The parity check runs
again as soon as failover is turned on, before anything takes the address.
CI runs the gateway both ways, the off run without `standby/` beside it.

**Do not:**

- Read `standby/` from the gateway with failover off. A Pi without a Zero
  would come to need one.
- Drop the failover-on run from CI. The two would drift unseen until the day
  the Zero takes over.

### The Proxmox host is optional, and each of its guests (2026-11-20)

With the gateway's `PROXMOX_HOST`, a VM's `VM_*_HOST`, `DMZ_WEB_HOST` or
`DMZ_API_HOST` empty, as `.env.example` ships them, the Pi routes to,
watches, tiles and compares nothing of that guest. Authentik keeps every
provider and client ready.

**Why.** A Pi installed before its Proxmox host answered the guests' routes
with 502, and Uptime Kuma paged for some thirty monitors until the host came.
Each address now guards everything that names it: a route file, a tile, a
monitor, a firewall set and a parity check. Guests can come one at a time.
Authentik's side stays declared, so a guest added later needs its address and
`make reload` alone (gateway/docs/08-proxmox.md §13). CI runs the gateway with
every address empty, beside the full run.

**Do not:**

- Require an address again. A Pi with no Proxmox host could not be installed,
  and CI's `gateway-pi` run would fail.
- Gate Authentik's providers on the guests too. Adding a guest would then
  change Authentik as well, and its routes would answer 404 until the
  `authentik` step ran.

### A cold spare Pi, not a warm standby (2026-11-06)

A second Pi is kept imaged, current and powered down. The switch onto it runs
`setup.sh` around `restore.sh`, as gateway/docs/01-install.md, "A cold spare",
gives.

**Why.** Nothing takes over Traefik, Authentik, WireGuard, Squid or the DMZ's
routing when the Pi stops. A warm standby for all of that, with keepalived on
443 and 51820 and Authentik's database replicated, is a large change for an
uncommon failure.

**Do not** count on the spare before its switch has been rehearsed and timed.

## Updates and CI

### Renovate, self-hosted, on a VM of its own (2026-11-19)

Renovate runs weekly from `renovate/`, on Monday mornings at 04:47 in Sydney
in either season. Its timer is written in Sydney's zone. The workflow
`.github/workflows/renovate.yml` is kept, started by hand alone, as the
fallback. Placement is argued in renovate/docs/decisions.md.

**Why.**

- It runs from its own image, pinned by digest and moved like any other pin,
  so no third party holds a token to this repository.
- It runs `tools/estate.py` after each move, which keeps the built images'
  tags at their upstream release, and `docs/facts.md` and the image scan's
  list current. The hosted app's sandbox would not.
- Its rules are the estate's: three days' age, the holds each `check-tags.sh`
  keeps, shared pins moved in one request and digests refreshed weekly.
- Its one secret, `RENOVATE_TOKEN`, pushes to the branch every host deploys.
  It lives in the `.env` of a VM that runs nothing else but a weekly scan of
  the estate's images, which is given no secret. It is handed to Renovate's
  container for one run.
- It merges nothing. From 2026-12-03, `renovate/`'s `validate.sh` fails a
  `renovate.json5` that would merge, wait less or pin by tag alone.

**Do not:**

- Run it from `GITHUB_TOKEN`. That token may not change a workflow, and
  Renovate moves the Actions' pins.
- Give the workflow a schedule again. Two Renovates would push over each
  other's branches.
- Move the VM's run off Monday in Sydney. The week's
  digest refresh, scheduled there, would never be proposed.
- Move it onto another host. The token would sit beside services that fetch
  untrusted content, or beside the boundary.
- Merge without reading. A security release's notes and a patched image's
  assumptions still need a person.

### CI on a release candidate alone (2026-12-25)

CI runs on a release candidate, a pull request from `dev` into `main` that is
not a draft, and the images are built there. They are published on a push to
`main`. Any other pull request runs nothing. Each workflow can also be started
by hand.

**Why.** Every push to every branch once ran CI's jobs, and the month's
Actions minutes were spent by 15 November, after which no job started at all.
CI then ran on each pull request into `main` (2026-11-17), where changes went
straight from their branches, a run for every push. `main` is the branch
`dev` is released to, so every check is kept for the release.

- A pull request into `dev`, Renovate's included, is proved by
  `tests/validate.sh --strict` and `python3 tools/estate.py check`, run
  locally (AGENTS.md §4).
- A release runs only what its changes reach. `tests/validate.sh --since`
  gives each path the runs that read it, and a page outside the hosts'
  directories reaches none. ShellCheck and the estate's own checks always run.
- One job runs every check. GitHub rounds each job's time up to a whole
  minute, so the nine jobs a pull request once started, each under a minute,
  cost nine minutes for five minutes' work.
- Standard runners cost nothing while the repository is public, and count
  against the account's minutes while it is private. The rule holds either
  way, since visibility can change and a release is what needs proving.
- The hosts deploy `dev`, so a merge reaches them before CI has run. A
  release that breaks an image's patch shows when a host builds it, and
  `make update` stops before anything is replaced.
- Publishing from `main` alone ties the registry to what CI checked. A host
  on `dev` builds any image whose inputs `main` has not published.

**Do not:**

- Start CI on a push again. The minutes would go on every branch.
- Split the job into a matrix again. Each run would cost a minute of its own.
- Merge into `main` from any branch but `dev`. Nothing would check it.
- Keep a release candidate open. Each push to `dev` would run CI on it again.
  Open it when `dev` is to be released, or keep it a draft until then.

## Testing

### Each host's `validate.sh` also runs on the `.env` its install leaves it (2026-12-25)

After the fixtures, `tests/validate.sh` runs each host's `validate.sh --install`
in the checkout that host has, on the `.env` its install has written by its
validate step. `tests/install-env.sh` makes each with the programs that write
it on a host: the Pi's and the standby's `setup.sh`, the Pi's `make vm-env`
into each VM's `make env-import` and each VM's `setup.sh`. It answers what an
install requires from the fixtures and presses Enter at every other question.
One run turns on every profile the media VM has, since later steps make the
keys some of them read. `tests/sandbox.sh fresh --install` gives a box the same
`.env` for the steps after validate ([sandbox.md](sandbox.md)).

**Why.** A fixture sets nearly every value, so that each rule has something to
read, and an install leaves many of them empty. The apps VM's fixture turns the
`omada` profile on. With it off, as shipped, that VM's install stopped at
validate over an empty `OMADA_DEVICES`, and would have stopped again at its
firewall step, while every fixture's run passed.

**Do not:**

- Give an install's `.env` here a value that no program and no operator gives
  it on a host. The next rule to want one would pass here and stop a host.
- Take a pass here as proof of the steps after validate. `fresh --install`
  runs those.

### Each check of a `validate.sh` is proved by a fault it fails (2026-12-25)

`tests/faults.sh` plants a fault in a scratch copy for each of its rows and
holds that the host's `validate.sh` fails. A new check brings its row.

**Why.** A check that has stopped reading what it guards passes every good
tree. The gateway's recovery flow read as having no stages while its mail was
off, and passed so. Only a bad tree shows it. Seventeen faults take about a
minute and a half, four at a time.

**Do not:**

- Keep a fault as a diff. Its context lines go stale with each edit beside it.
  A row names one text, and says so when that text has gone.

### The sandbox: each host a box of root's Podman (2026-12-02)

`tests/sandbox.sh` makes each host a box: Debian 13 with systemd as PID 1,
every package `tools/host-packages.txt` names, and Podman inside, root's or
the host's account's as on the host. A box holds the synced working tree and
the host's fixture as `.env`. Its LAN interface has the name the host's
`LAN_IF` gives. It is kept, snapshotted and restored with its volumes. `check`
runs `tests/validate.sh --strict` in a box of its own, and `fresh` installs
hosts from nothing, a line for each step ([sandbox.md](sandbox.md)).

**Why.** Each round of testing built its test host by hand, and the next round
could not start where one left off. A box runs a host's own `setup.sh`, units
and timers under the hosts' systemd and Podman, so what passes there is what
a host would run. A snapshot taken before a risky step is restored in a
minute.

**Do not:**

- Run a box's commands with `podman exec` rather than `run`. On cgroup v1,
  logind refuses them a session, and a container they start loses its
  `conmon` when they end.
- Point `--env` at a real `.env`. A box is not a host, and its values are
  copied into it.
- Answer the gateway's firewall step for the operator in `fresh`. It asks
  whether a new SSH login from another host still gets in, and only someone
  who made one can say.
- Set `LAN_IF` over a fixture to suit a box. The box takes the fixture's name,
  so a preflight that fails there fails on a host too.

### The installers' progress bar prints whole lines (2026-11-19)

`tools/progress.sh` gives each step's heading its number among the run's, a
bar of the steps done and the time taken. The run ends with the bar full, short
by each step it went on without, or where it stopped.

**Why.** A footer pinned to the screen's last line, as apt draws one, needs a
scrolling region. A run killed part way leaves the region set, a pager resets
it, and not every terminal keeps it in the scrollback, where a failed step is
read. Whole lines leave a step's output, its prompts and sudo's question as
they were, and a log reads the same. Steps differ too widely to estimate the
time left, so the bar shows the time taken.

**Do not:**

- Pin the bar with a scrolling region. The scrollback that failure messages
  rely on may go with it.
- Estimate the time left from the step count. The gateway's stack step alone
  can take most of a run.

### The media VM under Debian's own kernel, in QEMU (2026-12-25)

`tests/kernel.sh` boots the sandbox's box image in QEMU with Debian's kernel
and AppArmor added, runs the media VM's host step and two of its units, and
holds what a container gets of that kernel, again once Debian's apparmor is
reinstalled and after a reboot ([sandbox.md](sandbox.md), What a box cannot
show).

**Why.** Every other test runs on its machine's kernel. A fault that needs
AppArmor passed all of them, then held the media VM's stack at its first start
(Root's containers under Podman's AppArmor profile alone, above). It is the
media VM that boots, since it alone runs root's containers on a kernel with
AppArmor on. The box image serves both tests, so one list of packages does.

**Do not:**

- Give the guest a network. Its units would then reach for what their fixture's
  `.env` names.
- Add a case that a box can show. A box shows it in seconds.

## Looks

### The looks are written for a current browser (2026-12-14)

The stylesheets the estate gives its apps assume a current browser. They use
`@property`, `color-mix()`, `:autofill` and the unprefixed `backdrop-filter`,
`mask`, `background-clip: text` and `hyphens`, with no `-webkit-` copy and no
`@supports` fallback. A prefixed property stays only where no standard one
exists, as `-webkit-text-fill-color` and `-webkit-font-smoothing` do.

**Why.** The estate's pages are opened in current browsers alone. Each
fallback doubled a rule, or kept a second look that no run tested, for a
browser that never opens them. Chromium parsed each stylesheet without its
fallbacks to the same rules as before, less those.

**Do not:**

- Add a prefixed copy of a property current browsers read unprefixed, or an
  `@supports` fallback for one. It is a second rule that nothing exercises.
- Drop a prefixed property with no standard form. Current browsers still read
  it under the prefix alone.
