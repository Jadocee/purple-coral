# 8. What was run, and what it showed

The latest run of each part of the media VM that no automated check repeats:
when it ran, what ran, what it showed and what it did not run. A new run
replaces its part's entry. Earlier runs, each pin's earlier releases among
them, are in this page's history up to commit 6e0eafe. `make validate` and
`../tests/validate.sh` repeat the rest on every change. How far the install
has gone on the VM itself is in docs/gaps.md, item 48.

Runs dated before 2026-11-27 used Docker, before the estate moved to Podman
(the estate's docs/podman.md). Later runs name their engine.

## The install

### Under Podman, in a test host (2026-11-28)

Each piece the move to Podman rests on ran on Podman 5.4.2 in a Debian 13
test host under systemd.

- Quadlet's units and their wait for health, fixed addresses and hosts lines
  on networks with no name service, netavark keeping a client's address, the
  API the socket proxy answers, `podman network reload --all` after a flush
  and a missing bind source refused.
- Under the real `tools/stack.sh`, with stand-ins for the services: a
  restart of gluetun reached its member through systemd,
  `podman restart media-gluetun` was answered the same way and a service's
  health was waited for.
- Dozzle's agent answered through its proxy's policy on the stack's five
  networks as the host step makes them, and a hub read it. It could not
  while an internal network had no gateway.
- gluetun, Jellystat, Dispatcharr, Profilarr and Tdarr each ran with the
  stack's own capability flags over Podman's defaults, which leave out
  `MKNOD` and `AUDIT_WRITE` as well as `NET_RAW`, beside the same with
  Docker's set restored. Each behaved alike under both and refused nothing.
  gluetun set up its firewall and WireGuard, and Jellystat reached for its
  database.

Not run: the stack's own services on their units, heal's repair of a member
stranded otherwise, the GPU and gluetun's tunnel with its health check
(docs/gaps.md, item 48).

### AppArmor under Debian's kernel (2026-12-25)

In QEMU guests made from the sandbox's box image, their CPU emulated, with
Debian's kernel 6.12.122, apparmor 4.1.0-1, Podman 5.4.2 and crun 1.21.

- `../tests/kernel.sh` on this tree: each of its 47 cases held, in 663
  seconds beside other work, and again with the day's other changes merged
  in. In the shell it leaves, `make purge YES=1` put Debian's profile for
  crun back and took its link away.
- The same script on the tree before the host step turned that profile off:
  9 of 15 cases failed, and it ended after its third section. Each container
  ran as `containers-default-0.62.2//&crun`, a program at Chromium's path ran
  under Debian's profile for Chromium as well, and signals were refused.
  jellystat's Postgres was stopped at its start's limit of 300 seconds, never
  healthy, and took 92 seconds to stop.
- What this VM met. From an empty folder on that older tree, jellystat's
  Postgres hung in its first start, its unit still starting after 150
  seconds. The host step and the stack step then ran from the changed tree,
  with the `start.sh` of the same day, which sets an unfinished cluster
  aside. They made its container again, and it turned healthy under Podman's
  profile alone. Hung once more under both, with no unit changed, it was
  made again for its label and turned healthy.
- Ten of the stack's services, with their units' own options but no network,
  under Podman's profile alone: jellystat's Postgres, Dispatcharr's Valkey,
  gluetun, qBittorrent, Sonarr, autobrr, qui, Dozzle's agent and its socket
  proxy, and FlareSolverr. Each of their processes had that label, and the
  kernel logged no refusal between their starts and their stops. gluetun ended
  for want of a tunnel, and FlareSolverr once its test of its browser ran out
  of time. Its Chromium, started by hand under the same options, ran as 12
  processes with that label. qui and Dozzle's agent stayed unhealthy there,
  which was not looked into.
- With the profile off, a new container's label was right and its processes
  signalled one another after Debian's apparmor was reinstalled, after
  `systemctl reload apparmor`, after crun went from Debian 12's 1.8.1 to 1.21
  and after a reboot.
- The step in each of its cases: a profile that confines was left as it was,
  with a note. A parser that failed stopped the step with its reason. A second
  run, AppArmor off, no parser and no such profile each did nothing, in
  silence. A purge left a link that `aa-disable` had made.
- The health check's read named a container under both profiles, one whose
  other half was `unconfined` once crun's profile had gone, and one started
  with no `apparmor_parser` on the host. It passed over a privileged container
  and one run with `apparmor=unconfined`, and named none wrongly in 20 reads
  beside a constant `podman exec`.
- Rootless, a container had no profile of Podman's. Its processes signalled
  one another and programs at Chromium's and pasta's paths ran, with Debian's
  profile for crun on or off.

Not run: this VM itself, a guest under KVM, the gateway's or the standby's
purge with AppArmor on, or a Raspberry Pi started with it on.

### Renders and their readers (2026-12-05)

`stack.sh up`'s restart of a reader whose render changed (`STACK_RENDERED`,
tools/podman.sh), with `stack_stale` stubbed, then in the sandbox's media box
on Podman 5.4.2 under systemd, built from this tree, with `unpack` on and the
host step run.

- Before it, a render changed at an `up` never restarted its reader:
  Unpackerr, Decluttarr, slskd, soularr and Janitorr each kept its old
  configuration until something else restarted it.
- Stubbed: without the setting, nothing was counted. With it, only a read-only
  bind of a directory under `rendered` holding a file newer than the start
  was. `config-render`'s own read-write bind, an older render and a read-only
  bind elsewhere were not.
- In the box, two `up unpackerr` with nothing changed kept the render and
  Unpackerr's start. A new `SONARR_API_KEY` restarted Unpackerr once, and the
  next `up` nothing. With the setting removed from `lib.sh`, a new key rewrote
  the render and left Unpackerr running on the old one. Put back, the next
  `up` restarted it.

Not run: the other readers under the stack's units, or this VM.

### Setup from nothing, and after a purge (2026-12-24)

On 2026-12-24, `fresh` ran preflight, validate, host and firewall again,
each step as `estate` under the `PATH` OpenSSH's server gives an account
but root on Debian, without `/usr/sbin`. Each passed, as did the login, the
baseline's check, the purge and the host step and its check again. Before
`scripts/lib.sh` added `/usr/sbin` to that `PATH`, preflight on the real VM
named `nft` as missing. `host-packages.sh --check` failed one line: the
image's sudo, built before sudo's floor last moved, which the packages
step, not taken, upgrades. The run of 2026-12-14 follows.

By `tests/sandbox.sh fresh` (`../docs/sandbox.md`), in a new isolated box,
Debian 13 with OpenSSH 10.6p2 from the backports and Podman 5.4.2, with the
fixture's `.env` and the run's own Ed25519 key set over it as
`ADMIN_SSH_KEYS`.

- `make purge YES=1` on a box no install had touched found nothing and
  exited 0.
- `setup.sh` ran packages, preflight, validate, host and firewall from
  nothing. Preflight found `ens18`, the fixture's `LAN_IF`, holding the VM's
  address. The host step made the account, the trees, the 5 networks and the
  secret files, put sudo-rs in place and applied the SSH policy. The firewall
  step applied `table inet media` and kept it.
- `estate` then logged in over SSH by the key from the admin's address on
  the box's stand-in LAN, through that table, and `host-baseline.sh --check`
  and `host-packages.sh --check` passed with no FAIL line.
- `make purge YES=1` then removed the 5 networks and `CONFIG_ROOT`, and
  exited 0. The host step ran again from there, and the baseline's check
  passed again.
- Not run: the stack and the steps after it, which the next entry ran.

### Setup past a step that fails (2026-12-25)

`../tests/setup-vm.sh` ran this VM's `setup.sh`, and the other three's, in a
Debian 13 container, with a stand-in for each script their steps run.

- Before the change, a failing `sso` ended the run there, before the timers.
- Each of the eleven late steps, failing alone and all at once, left every
  step after it run, the timers and the archive among them. The run exited 3,
  and its last lines named each with what tries it again. A step before them
  that exits 3 stopped the run, which exited 1.
- With an image that could not be had, or `up` exiting 3, the run took every
  step after `stack` and exited 3. With `up` exiting 1 it stopped there.
- With one of the scripts that come before a unit's start failing, `up` was
  told to leave out that script's app and no other.
- Under Debian's sudo on a terminal, Ctrl-C stopped the run in `sso`, which
  sudo runs, and in `downloads`, which the operator's account runs.
- `../tools/reinstall.sh --restore` from the oldest of fourteen archives, with
  the prune of `backup.sh` itself, came to the restore with that archive
  already deleted by the backup setup ends with. So it did from the newest
  with `BACKUP_KEEP` at 1. Both are now refused before anything is removed,
  and each was restored with the number the refusal gives.

Not run: the steps themselves, which the other entries hold.

### The whole install in a box (2026-12-25)

`setup.sh` ran as the Pi calls it, in the sandbox's media box, with the `.env`
and profiles that an install from the Pi leaves and the real images at their
pins. A WireGuard relay for gluetun, Mullvad's API, Authentik's discovery
document, five torrent sites and what the steps download were answered there.

- From nothing, before the mends below, every step passed in five minutes but
  `ollama`, which had no card. A second run changed no container.
- From a first install stopped at `stack` (commit 57d02e42), with Jellystat's
  database half made and hung and Ollama failed, all 24 services were healthy
  after 2:22, 90 seconds of it the hung database's stop. The run took 5:38,
  with `ollama` alone left to do. A second restarted no container.
- `make validate` and each timer's service but smoke's passed, and all came
  back healthy from a reboot. `make smoke` failed on the missing card and the
  test machine's full disk, and twice on a service restarted in the last five
  minutes, which passed later.
- Found and fixed: as it starts, Jellyfin 12.4.0 answers its health check from
  a setup server, then nothing listens for some seconds. The `jellyfin` step
  failed in 13 of 16 tries, and in none of ten with the check mended.
- Found and fixed: Bazarr 1.6.3 drops one provider `downloads.yaml` declared
  and renames another, so smoke failed from Bazarr's next start on.
- Found and fixed: `start.sh` kept a half-made cluster that autovacuum had
  analysed, a minute after its start, as its next OID was past 16384.
- Not run: a card, AppArmor, the library disk, the real sites or the VM.

### A clean install (2026-12-01)

`make purge` and `make reinstall`, by `../tools/reinstall.sh`, ran in the
test host of the personal VM's record. `tools/stack.sh install` rendered
this VM's units on root's Podman, and a container, a volume, a network, a
timer, data in `CONFIG_ROOT`, a film in `DATA_ROOT` and the VPN's key were
planted.

- The purge removed the first five and the units, and kept the film and the
  key.
- `CONFIG_ROOT` set to `/srv` was refused as too near the root. Set to
  `/srv/media`, which holds `DATA_ROOT`, it was refused, naming it.

Not run: the whole of this VM's `setup.sh` after a purge.

### The library disk and the card, by script (2026-12-25)

`tests/media-vm.sh` ran the `storage` and `gpu` steps in a privileged
container of the pinned `debian:trixie` image, with trixie's own archive, on
kernel 6.18: 109 passed, 0 failed, 0 skipped. The container's sources were
the cloud image's, naming the archive in mirror lists.

- `storage`, on loop disks. With no disk it changed nothing and said so. A
  blank 20 GiB disk took a GPT table of `backup`, a fifth of it, and
  `media`, the rest, ext4 with nothing reserved for root and an inode per
  MiB, both mounted by label from `fstab` with `nofail`, under one marker. A
  second run changed nothing, and an unmounted library was mounted again
  from `fstab`.
- With both unmounted, `backup.sh` and `restore.sh --drill` refused,
  naming `/srv/backup`, and nothing was written beneath it. Lines without
  `nofail` failed `--check`, and the next run added it to both, their
  columns kept.
- Refused untouched: a disk under 16 GiB, one with another filesystem, one
  with a partition table and no filesystem, a `media` label on neither ext4
  nor XFS, a partition, an `fstab` mounting the label elsewhere and a mount
  over files. A whole-disk XFS labelled `media` was adopted as it was.
- On kernel 6.18, sfdisk's re-read of a loop device's table added no
  partition, with partscan on, and `partx -a` added both. The step falls
  back to it.
- `gpu`, on a stand-in PCI bus. No card, a card of no maker it knows, two
  makers' cards with `GPU` empty and `GPU` naming another maker were each
  noted or refused, and `COMPOSE_FILE` lost the GPU file. `.env` kept its
  mode, 0600.
- Intel's card: `non-free-firmware` joined `main` in each of the release's
  stanzas, the original kept, and `firmware-intel-graphics` 20250410-2 was
  installed. With no render node it asked for a reboot, and with one it
  named `compose.gpu-intel.yaml`. Another process held dpkg's and apt's locks
  for eight seconds as the step began, which named it, waited and went on.
- NVIDIA's card: `contrib` and `non-free` joined the sources, and the
  driver's packages were installed at 550.163.01-2. DKMS 3.2.2 built the
  module for `linux-headers-amd64` 6.12.122-1. With Secure Boot on, DKMS's
  key was queued with a one-time password given twice and printed, and the
  step stopped. `nouveau` holding the card and a module that would not load
  were each refused, the second showing what DKMS built. NVIDIA's
  repository was written with the key kept here, and
  `nvidia-container-toolkit-base` was installed at its pin, 1.20.3-1, held,
  with `nvidia-cdi-refresh`'s service and path, which the step enabled and
  ran. A second run installed and changed nothing. `--check` failed a
  missing spec and a refresh disabled, and the step refused a refresh that
  failed.
- The driver's install failing three ways first. With `nvidia-smi` held back
  from apt, the step stopped on apt's own words. With a `make` that fails it
  named the log DKMS left, which held why. With apt then failing for another
  reason, that log stayed there and was not named. The run after built the
  module.
- `gpu.sh` as it was before gave up at once on the held lock, and blamed DKMS
  for each of the three failures.
- The toolkit wrote its own spec from those packages, and Debian's Podman
  5.4.2 and crun 1.21 made a container on it with the root options of each
  unit given the card. NVIDIA's hooks did their work on each: the writable
  roots of Jellyfin, Tdarr and Dispatcharr, and Ollama's read-only one.
  Without any one of Ollama's four tmpfs, a hook was refused by the
  read-only root and crun made no container. Without `dev` on `/dev/dri`'s,
  nothing could open the card's nodes. `libEGL_nvidia.so.0` answered
  Vulkan's loader with no library of X11's.
- On 2026-12-15, `nvidia-container-toolkit-base` 1.20.3-1, taken before the
  three days the estate waits, installed in a Debian 13 container from
  NVIDIA's repository with the key kept here. It gave its version, 1.20.3,
  and holds the same refresh units. Its changes fix CDI's refresh for a
  device group other than 0 and an iGPU's device beside a card, and limit
  the GDS udev mount to the device database.
- Not run: a card. `modprobe`, `nvidia-smi`, `mokutil` and systemd were
  stood in for, and so were the card's nodes and NVML's answers, from which
  `nvidia-ctk` wrote the spec (docs/gaps.md, item 5).

### The card at the VM's start (2026-12-24)

The operator's first run of the gateway setup's `vms` step, on the real
host, made the media VM with NVIDIA's card, which `vfio-pci` held after the
host's restart.

- The VM's second start took the card as `hostpci0`. `qm start` warned
  that writing `1` to the card's `reset` failed with "Inappropriate ioctl
  for device", then "failed to reset PCI device", and the VM ran.
- Read in qemu-server's `PCI.pm`: `prepare_pci_device` binds the card's
  group to `vfio-pci`, then writes `1` to its `reset` where sysfs has one.
  A failure there is a warning, and the start goes on. A card whose header
  then reads `0xff` stops the start, "is not responding". pve-common's
  `file_write` prints the first line of the warning.
- Read in Linux's `drivers/pci/pci.c`: a function's reset methods are
  probed as it is added, so a card's first function, alone on its bus then,
  lists the bus reset. At a reset, the bus reset gives `-ENOTTY` while
  another function shares the bus, as the card's sound function does, and
  with no other method left the write fails with `ENOTTY`. That fits the
  warning, and the VM's start shows the card answered.
- On 2026-12-25 the operator's `make proxmox-vm VM=media` stopped at the
  `gpu` step: apt offered none of NVIDIA's packages. Debian's cloud image
  names its archive in mirror lists that apt reads by `mirror+file:`, and
  the step took no such source for Debian's, so it added `contrib` and
  `non-free` nowhere. It now reads the lists, which `tests/media-vm.sh`
  gives the image's sources to.
- The same run printed `Could not execute systemctl` as apt set up
  `nvidia-persistenced`. Its package starts the daemon before DKMS has built
  the module, and the daemon reaches the card through `libnvidia-cfg`, so it
  stayed stopped until a reboot (read in Debian's 550.163.01-1 packaging and
  the daemon's source). The step now starts it once `nvidia-smi` names the
  card, and `--check` fails while it is stopped. The test started it once
  over two runs, and refused a start that failed.
- A run later that day passed the `gpu` step on the card and brought
  Jellyfin up from the spec. `media-ollama` failed five times within three
  seconds, each with crun's ``error executing hook
  `/usr/bin/nvidia-cdi-hook` `` and status 126, and systemd stopped
  restarting it. Ollama's unit on the card's spec, below, finds the cause.
- Not run: `make transcode` and `make ollama` on the card, which the install
  takes next (docs/gaps.md, item 5).

### Jellystat's Postgres, left unfinished (2026-12-25)

`tools/stack.sh`'s `up` over the stats stack, with Jellystat 1.1.12 and
Postgres 19.0 at their pins, in boxes of the sandbox's image
(`../docs/sandbox.md`) on Podman 5.4.2, with no internet. The database's
first start had been killed in the image's temporary server, which left
`base/1`, `base/4` and `base/5` alone. Its unit then ran from the stacks as
they were before `start.sh` knew such a cluster, its server stopped by
SIGSTOP in place of AppArmor's refusals, and `up` ran from this tree.

- The unit went round as it had on the VM, 300 seconds starting and 90
  stopping, and Jellystat's started as the first round failed. Jellystat
  crashed where the database refused its connection, and waited where the
  database took the connection and never answered.
- `up` then returned 0 after 102 and 103 seconds, 90 of them the old
  container's stop. The cluster was set aside as `docker.unfinished`, the new
  container's health check asked over TCP, `jfstat` held Jellystat's 19
  tables and Jellystat answered 200 on 3000.
- The same held after 103 and 104 seconds where `up` ran 20 seconds into the
  unit's first start. A second `up` restarted nothing.
- It held too where `up` met the unit as it stopped, in its first round and
  in its second, with its start budget cut to 40 seconds until then. systemd's
  own restart took the new definition, `up` returned 0 after 79 and 90
  seconds, and Jellystat answered 3 and 8 seconds later.
- With `tools/stack.sh` as it was before, an `up` 20 seconds into the first
  start joined that start. Where the old server went on 25 seconds later,
  `up` returned 0 after 37 seconds with the old container still up: its
  health check passed over the socket, `jfstat` did not exist and Jellystat
  answered nothing. A second `up` changed nothing. Where the server never
  went on, `up` took 380 seconds.
- systemd started Jellystat again behind the database's start. On Podman
  4.9.3 its container was gone half a second after a crash where DNS
  answered, and 9 seconds after one where it did not, held by npm's lookup of
  its own newest release.

Not run: on the VM, under AppArmor or beside the other stacks.

### sudo-rs in sudo's place (2026-11-23)

The host step's OS baseline puts sudo-rs in sudo's place once it reads this
VM's policy cleanly (`../tools/sudo-rs.sh`), and `make smoke` fails until it
does. A command run as root through it gets the original's umask, so the
files the steps write keep their modes. Run in a Debian 13 container, as
docs/01-proxmox.md, section 1, records.

Not run: on this VM.

### `.env`'s mode (2026-12-03)

`validate.sh` fails a `.env` that any account but its owner can read.
Through `../tests/validate.sh` on a copy of the tree, the fixture installed
at mode 600 passed, and at 644, 640 and 604 each failed, naming the mode.

Not run: on this VM.

### The config tree's owners (2026-12-19)

`host-prep.sh`'s trees step, cut out and run as root on scratch trees under
Podman 4.9.3, then the whole script in the sandbox's media box on Podman
5.4.2, built from this tree.

- A bind follows a link. A container run as `PUID`, with the folder above an
  app's mounted, renamed the app's folder and put a link to a host folder in
  its place. A later container binding the app's folder read the host
  folder's file.
- Before the change, a link to a root-owned folder put at `sonarr` by a
  container run as `PUID` was handed to `PUID` at 750 by the next run.
- After it, a tree laid out as before took `CONFIG_ROOT`, `decluttarr`,
  `janitorr`, `tdarr` and `rendered` as root's, group `PGID`, at 750. Each
  app's folder stayed the account's at 750, `rendered`'s five at 700 and
  `.empty` at 555, with every render kept. The data tree stayed the
  account's at 2775. A second run changed nothing, and an empty tree came
  out the same.
- With links to root-owned folders put at `sonarr` and `tdarr` as `PUID`,
  the run failed naming both. It changed neither target and still gave every
  folder above an app's to root. A container run as `PUID` could then read
  the tree and write within `rendered/unpackerr`, but put no link in
  `CONFIG_ROOT`, `rendered` or `decluttarr`, and rename nothing in
  `rendered`.
- `render.sh` as `PUID` wrote all five trees into the new `rendered`, each
  file the account's at 600. A sixth tree without its folder stopped it with
  "Permission denied".
- A restore's own steps, `config.tar` unpacked as root, `chown -R` and the
  trees step, on a backup of each layout: the smoke check passed after both.
- The smoke check passed on the new tree. It failed on the old one, naming
  the five folders the account owned, and on the tree with links, naming
  both.
- `validate.sh` failed Tdarr binding `CONFIG_ROOT/tdarr`, `RENDER_TREES`
  naming a tree with no folder and Unpackerr binding a folder inside
  qBittorrent's.
- In the box, every step of a run from nothing, and again after a purge,
  passed but `packages` and `packages-check`, which could not reach Debian's
  mirror. `CONFIG_ROOT`, `tdarr` and `rendered` were root's, group `media`,
  at 750, `rendered/slskd` `media`'s at 700, `sonarr` `media`'s at 750 and
  `.empty` at 555. With the old owners put back and links to `/etc` and
  `/root` put at `sonarr` and `tdarr` as `media`, the script failed naming
  both and left `/etc` and `/root` root's at 755 and 700. It gave
  `CONFIG_ROOT`, `rendered` and `decluttarr` back to root, and `media` could
  then put no link in `CONFIG_ROOT` or `rendered`.

Not run: on this VM, a whole `restore.sh` with the stack, a bind through a
link under Podman 5.4.2, or a race against the walk, which opens each
folder as the data tree's did when it was raced (docs/decisions.md, the
section on that walk).

### The data tree's owners (2026-12-19)

`host-prep.sh`'s trees step, cut out and run as root on scratch trees under
Podman 4.9.3, with the line of Tdarr's start that owns `/temp` run from its
image at 3.14.00, then the whole script in the sandbox's media box on
Podman 5.4.2, built from this tree.

- Before the change, a container run as `PUID` with `DATA_ROOT` mounted, as
  an \*arr has it, renamed `transcode` and put a link to a root-owned folder
  in its place. Tdarr's line (`find /temp ... -exec chown`), run as root
  with `CHOWN` over the bind, then gave the folder and its file to `PUID`.
- After it, `DATA_ROOT` was root's, group `PGID`, at 2755. `media`,
  `torrents`, `usenet`, `usenet/complete` and `soulseek` were root's at
  3775, the folders below them root's at 2775, and `transcode` and
  `recordings` `PUID`'s at 2775. A second run changed nothing. A tree laid
  out as before came out the same as an empty one, and the config tree as
  it was.
- In it, as `PUID` with `DATA_ROOT` mounted, these were refused: renaming
  `transcode`, a link or a folder made in `DATA_ROOT`, renaming
  `torrents/aurral`, `usenet/complete`, `usenet/complete/aurral`,
  `media/music` or `soulseek/downloads`, removing `torrents/manual`, and a
  chmod of `torrents` or `media/tv`. Making and removing its own entries in
  `torrents`, `media` (a `leaving-soon` with a link in it) and
  `usenet/complete` worked, as did renaming one, and writing in `transcode`
  and `recordings`. A hardlink and a move from `torrents/tv` to `media/tv`
  worked, the files in the group `PGID` and the folders setgid.
- Tdarr's line over the new tree left a root-owned folder root's, though a
  link to it had been put in `transcode`.
- With a link put at `torrents/aurral` as `PUID` in a tree laid out as
  before, the run failed naming it, left the folder it named root's and gave
  every other folder its new owner. Put back, the next run passed.
- A race: a container run as `PUID` with a second group, as linuxserver's
  account in Sonarr's image has (`users`), swapped `transcode/x` between a
  file in that group and a link to `/data/media`, while Tdarr's line ran
  again and again with `media` and `transcode` mounted as in the stacks. The
  seventh run gave `media` to `PUID`. With `CONFIG_ROOT/.empty` bound
  read-only over `transcode`, as the stacks now have it, each of the
  racer's writes failed with "Read-only file system", and 300 runs left
  `media` root's.
- Tdarr renaming a file from `/temp` into `/data/media` failed with
  `EXDEV`: two mounts of one filesystem, so a finished transcode is copied.
- The smoke check passed on the new tree and on one brought from the old
  layout. It failed on the old layout, naming each folder and the link, on
  `media` given to `PUID` and on a missing folder.
- `validate.sh` failed Aurral mounting a folder below `torrents/aurral`,
  `media_dirs` without `usenet/complete/aurral`, Tdarr mounting a folder in
  `DATA_ROOT` that `media_dirs` does not name, Aurral mounting one in
  `soulseek`, Radarr without `.empty` over `transcode`, Sonarr's writable
  and Janitorr's at another path.
- In the box, every step of a run from nothing, and again after a purge,
  passed but `packages` and `packages-check`, which could not reach Debian's
  mirror. The tree was as above. With the old owners put back and links to
  `/etc` and `/root` put at `transcode` and `torrents/aurral` as `media`,
  the script failed naming both and left `/etc` and `/root` root's at 755
  and 700. `media` could then rename nothing in `DATA_ROOT` or `media`. Put
  back, the next run through `sudo` passed with the same tree. A container
  run as 2000 with `.empty` over `transcode` saw it empty and could not
  write it, and wrote `torrents/tv`. A container binding a folder that one
  run as 2000 had replaced with a link read the root-only file the link
  named: Podman 5.4.2 follows the link too.

Not run: on this VM, the stack on the new tree, linuxserver's and
Dispatcharr's starts over it (their scripts were read), or Tdarr's whole
start rather than its line.

### Root's reads and writes in the apps' folders (2026-12-19)

The changed code of `firstrun.sh`, the `env` step, `seed.sh`,
`dispatcharr-db.sh` and `restore.sh`, cut out and run as root on scratch
trees, then `dispatcharr-db.sh`, the `env` step, `backup.sh` and
`restore.sh` whole in the sandbox's media box on Podman 5.4.2, built from
this tree.

- Before the change, `firstrun.sh`'s read of Seerr's and Bazarr's settings
  read a root-only file through a link at the file and through one at
  `bazarr/config`. It waited on a FIFO until it was killed and ran out of
  memory on a link to `/dev/zero` under a memory limit. After it, each was
  refused, the FIFO in 29 ms, and plain files were read as before. Bazarr's
  adoption, run with the script's own code, put a plain file's key in `.env`
  and failed naming the path for each link.
- Before, the `env` step's reads followed a link at `config.xml` and one at
  `qBittorrent`. A FIFO held them until they were killed at 5 s. After, each
  failed naming the path, and plain files gave Sonarr's key, SABnzbd's NZB
  key and qBittorrent's API key through the step's own parsing.
- `seed.sh`'s read, before, waited on a FIFO at `qBittorrent.conf` until it
  was killed at 5 s. After, it failed in 19 ms naming the path. A plain
  file, a link and a missing file were read, refused and passed over as
  before.
- `dispatcharr-db.sh`, before, wrote Django's secret through a link at
  `jwt.new` into the root-owned file it named and set that file's mode to
  600. After, that file kept its text and mode 644, and `jwt` was made
  `PUID`'s at 600. Each was refused: a link at `jwt`, a FIFO there, a folder
  there and a link at `dispatcharr`. An empty `jwt` was replaced. The web's
  own file, root's at 644, became `PUID`'s at 600 with its text kept, and a
  second run kept the same secret.
- `restore.sh`'s placement, with a link in a folder's place: `cp` refused,
  and the new code failed with "Not a directory". With a link at a
  snapshot's name, `cp` wrote the snapshot through it into the root-only
  file it named, and the new code failed with "File exists", the file
  untouched, as it did with a file there. A plain tree came out as `cp` left
  it: files at 644 with the same contents, existing folders' modes kept and
  a missing folder made at 755.
- In the box, `host-prep.sh` through `sudo` left `CONFIG_ROOT` root's, group
  `media`, at 750. The old `dispatcharr-db.sh`, with a link at `jwt.new` to
  `/etc/victim` put there as `media`, left `/etc/victim` root's at 600
  holding the secret. The new one left it at 644 with its text and made
  `jwt` `media`'s at 600. A second run kept the secret. A link at `jwt` and
  a FIFO there each failed the script, and the web's file, root's at 644,
  became `media`'s at 600 with its text kept.
- The `env` step, through `sudo` as the operator, adopted `SONARR_API_KEY`
  from a plain `config.xml`. With a link there to a root-only file, it
  failed naming the path and put no key in `.env`. A FIFO at `sabnzbd.ini`
  failed it at once.
- `backup.sh`, with the `stats` profile off, snapshotted three databases,
  and `restore.sh` through `sudo` put the three back: `sonarr/sonarr.db`,
  `radarr/radarr.db` and `jellyfin/data/data/jellyfin.db`, each `media`'s at
  644 with its rows, with `CONFIG_ROOT` root's, group `media`, at 750 after
  `host-prep.sh`.
- The same day, with the reads of `firstrun.sh` and the `env` step moved to
  `../tools/nofollow.py`, in Debian 13's image: a plain file, a link at it, a
  link in a folder's place, a FIFO, a link to `/dev/zero`, a file of 64 MiB
  and a byte and a missing file each gave what the code before the move
  gave.

Not run: `firstrun.sh` against Seerr and Bazarr themselves, which the box
has no images for, and the restore's last step, the stack's start, which
waited on those images until it was stopped.

### The secrets setup writes (2026-10-08)

`setup.sh --only env` as the operator, on an `.env` with every secret empty,
while a second account polled `/proc/*/cmdline`.

- With each value passed to Python in its environment, the second account
  saw none of the eleven generated secrets. In the command line, it had read
  them all.
- With an old Sonarr `config.xml`, a `qBittorrent.conf` and a Jellystat
  cluster in place and `sudo` failing, the step had read each as absent and
  generated every secret over them. It now stops at the first, saying it
  could not tell, with `.env` unchanged.
- A migrated `qBittorrent.conf` without an API key has a key adopted or
  made, which the seed step converges into it.
- Each step runs under `set -e` and stops at its first failure, naming the
  step to resume from. Run as an `if` condition, as it once was, the step
  had met an `.env` it could not write with eleven tracebacks and then said
  it was done.

## The tunnel and the firewall

### The stand-in house (2026-10-08)

A test host played the VM. A switch in its own network namespace held the
Pi, a television and a router, and beyond the router were a userspace
WireGuard server as the provider, a resolver at 1.1.1.1 and an address echo
at 1.1.1.4. The stack ran with one override file, for a plain DNS upstream,
a plain health target and no public-IP lookup, since the stand-in internet
has no DNS over TLS and no Cloudflare. `validate.sh` fails that file once
`COMPOSE_FILE` names it.

- The Pi reached every published port, and the television none.
- The namespace left by the tunnel's address, and the direct network by the
  VM's.
- With the provider stopped, the namespace had no way out.
- With gluetun's firewall policies set to ACCEPT and flushed and its tunnel
  rule deleted, the namespace's traffic left by the VPN bridge, and the VM's
  forward chain dropped every packet.
- Sibling names resolved inside the namespace, and external names through
  the tunnel.
- Sonarr's qBittorrent client signed in with the seeded password and was
  refused with a wrong one. Prowlarr's sync tests to Sonarr, Radarr and
  Lidarr passed with the `.env` keys.
- The port-forward hook returned in 82 ms, and qBittorrent took the port.
- `docker restart media-gluetun` stranded seven members, and `heal.sh`
  recreated exactly those. A second run did nothing.
- Dispatcharr's Postgres refused `secret` and took the generated password.
  After gluetun's post-rules, it and FlareSolverr were refused from
  `media_apps`.

Not run: a provider's own tunnel, and any of it under Podman (docs/gaps.md,
item 48).

### gluetun's keys (2026-12-01)

The private key as a file ran on 2026-10-17, on gluetun v3.41.3.

- With the key in the bound file alone, gluetun used it. With another key in
  its environment as well, it still used the file's, and with neither it
  stopped, "private key is not set". Its container showed the bound path,
  read-only, and the key in no variable.
- `host-prep.sh` wrote the file root's, 0600, and wrote nothing on a second
  run. A new key, a link in its place and a file of another owner were each
  replaced, and no key removed the file.
- `smoke.sh` failed the key at 0644, another key in the file, the key in
  another container's environment and a key newer than gluetun.
  `validate.sh` failed nine breakages, each with its own message.

The preshared key ran on 2026-12-01, in Docker in the sandbox. gluetun
v3.41.3 with an empty preshared key file listed none and set the tunnel up,
and with a key listed it. `make validate` failed the file unbound, and a key
that is none.

Not run: a tunnel up on either key, which needs the provider's account.

### Mullvad's device (2026-12-25)

On 2026-12-25 `scripts/mullvad.sh --replace` ran against a stand-in for
Mullvad's API on the loopback, over plain HTTP, through a copy of the script
pointed at it, on Python 3.13.18 and OpenSSL 3.0.13. It held two accounts,
one listing a device with the public half of the key `.env` held.

- Given that account's number, it registered a new key, wrote it over the old
  with the device's address, and removed the old key's device, which the
  account then no longer listed.
- Given the other account's, it registered the new key there and said the old
  key's device stays on the account it was registered on, for that account's
  page to remove.
- Given no number, it kept the key `.env` held, saying so. Without
  `--replace`, the key held registered nothing. An unknown argument printed
  the usage and exited 2.

On 2026-12-23 the relay and port checks ran in a container whose resolver
was AdGuard Home v1.0.3 with the default set's lists, which refuse
`mullvad.net`. AdGuard answered `api.mullvad.net` with `0.0.0.0` and `::`,
and each check said so, naming the gateway's `VM_MEDIA_HOST` and
`make reload` as the way through. With the gateway's exception written for
the container's address the name was not refused. With no upstream in the
test it then failed as an unresolved name, which the checks report as they
did before. The step exited 0 both times, since those checks only report.

On 2026-12-15 `scripts/mullvad.sh` ran against a stand-in for
`api.mullvad.net`, a TLS server under a test CA in a scratch network
namespace, serving Mullvad's relay lists as fetched that day, with 512
active WireGuard relays. It ran again in a Debian 13 container, on Python
3.13.5 and OpenSSL 3.5.10. Each run passed 23 checks.

- With a 16-digit number, spaced as Mullvad shows it, it registered the
  key's public half with `hijack_dns` false and wrote the key and the
  device's address to `.env`, which stayed 0600. The public key sent was the
  one openssl derives from the key written. Neither the key nor the number
  was printed.
- A second run, with the key in `.env`, registered nothing. An unknown
  account, a malformed number and an account at its limit each stopped with
  `.env` untouched, the last naming each device with its date. A device
  given no address was removed again.
- `Amsterdm` failed, and so did Australia with Amsterdam, listing
  Australia's five cities. `australia` with `sydney` passed, as gluetun
  matches in any case. Port 60001 failed with Mullvad's ranges, and a relay
  list answering 500 was noted.
- On a terminal it asked without echoing, refused a short number and asked
  again.

Mullvad's own API answered `INVALID_ACCOUNT` for a number no account has and
`INVALID_ACCESS_TOKEN` for a made-up token, in the form the step reads.
OpenSSL's X25519 gave RFC 7748's public key for its test vector's private
key, in the DER the step takes apart, on 3.0.13 and 3.5.10. `validate.sh`
failed a short key, an IPv6 address, an address with a netmask, port 4000
for Mullvad and the provider pia, each with its own message.

The relay check then ran against Mullvad's live list the same day, 564
WireGuard relays. Sweden with `OWNED_ONLY=on` counted 31 of Mullvad's own,
and Malmö alone 9. Australia with it on failed, saying Mullvad owns none
there, and with it off counted 18. Sweden with Amsterdam failed, listing
Gothenburg, Malmö and Stockholm.

Not run: a real account, and a tunnel on the device it registers.

### table inet media (2026-10-10)

In scratch network namespaces with `/etc` overlaid, and nft 1.0.9.

- `firewall.sh` refuses, before anything is rendered, values that `nft -c`
  would have taken: `VPN_ENDPOINT_PORT` at `1-65535` or 53, a second host in
  `PI_LAN_IP`, `ADMIN_SUBNET` at `10.0.0.0/8` and ten more. Nothing was
  loaded or written, and `validate.sh` printed the same line for each, both
  taking the rules from `firewall_values` in `scripts/lib.sh`.
- After a kept apply, `nftables` disabled fails `--check`, naming it. So do
  its drop-in removed or altered and an apply cut short between installing
  `/etc/nftables.conf` and writing the drop-in. A rerun writes the drop-in
  and enables the unit without asking for `keep`, and a masked unit is
  named.
- With the Pi inside `ADMIN_SUBNET`, nft refused the file for conflicting
  intervals until `ssh_from` took `auto-merge`. It then loaded as one range,
  admitting the Pi and the range alone.
- In a namespace standing for the VM, with the five bridges, Docker's
  default bridge and an undeclared one, nine flows from containers opened a
  port published at the VM's address before the forward chain dropped a
  DNAT'd connection. With the drop, all 37 flows came out as intended. The
  Pi still opened the published ports, and every container's connection to
  one timed out. The default bridge reached the internet's 80 and 443 and
  the Pi's 53, and nothing else. `firewall.sh` refused the drop removed,
  moved above the Pi's accept, narrowed or made an accept.
- The same readings with nft 1.1.3, Debian 13's, passed the tree and failed
  each crafted change, naming it.

Not run: on the VM, or under Podman, whose default bridge is `podman0`.

### The IPv6 check through the VM's own firewall (2026-12-25)

This VM's table and `smoke.sh`'s lines, in the guest and beside the stand-ins
that the apps VM's docs/records.md describes under the same title.

- With Proxmox's firewall off, the check failed under the table as it was
  before 2026-12-25, naming `vmbr0` and the LAN host, and passed with it on.
  Under the table as it is it does the same.
- On a LAN with a multicast querier, with Proxmox's firewall off, it passed
  under the table as it was, which left the querier unheard. Under the table
  as it is it fails there too, and passes with that firewall on.
- `validate.sh` failed the table as it was, and six of seven faults planted
  in its input chain: the echo reply's or the querier's line missing, widened
  or moved. It passed the seventh, `ct state invalid drop` gone, which the
  chain's policy makes good.

Not run: on the VM, or behind Proxmox's own firewall.

### Proxmox's firewall around the VM (2026-10-08)

`make proxmox-firewall` printed the file from the test `.env`.

- `validate.sh` passed it, walked over 923 flows with the test `.env`'s
  profiles, with none and with every profile but janitorr. Twenty-six
  crafted files each failed it, among them each option turned, the ipfilter
  set widened or emptied, a private range let into the internet, IPv6
  granted out and either closing drop removed.
- Proxmox's own code read the printed file: pve-firewall 6.0.6 and
  pve-common 9.2.3 from their GitHub mirrors, its cluster, Corosync, SDN and
  QEMU modules stubbed. Its parser read every line with no warning. Out, the
  compiled chains hold the MAC filter, the ipfilter set, the grants, the 51
  public ranges and the closing drop. In, they hold the Pi, `ADMIN_SUBNET`'s
  SSH and ping and the closing drop. Its simulator walked 3,268 flows, and
  no verdict differed from the walk's.
- Crafted files through the same code: without the closing drops,
  `policy_out: ACCPT` was read as ACCEPT and opened 472 flows. With them, a
  garbled policy, both policies deleted and either closing drop removed each
  changed no verdict, and `pve-firewall compile` named each unreadable line.
  The daemon logs none of this, so docs/01-proxmox.md says to run
  `pve-firewall compile`.
- `smoke.sh`'s block on a kernel, a bridge's nft table standing for the
  file: off, it failed on the Pi's 80, and on, it passed. With IPv6 on,
  under QEMU on Ubuntu's 6.8 kernel, it failed with the file off, naming the
  Pi and the bridge that answered `ff02::1`, and passed with it on.
- The VM's VLAN tag: a port given pve-common's commands for a device with no
  tag reached a host on VLAN 20 through a sub-interface. Given tag 1's, the
  same sub-interface reached nothing.
- The copy from an admin machine, as docs/01-proxmox.md gives it: printed to
  a file and checked first, it wrote nothing with the VM unreachable or the
  printing cut short, and with the VM up it wrote the printed file byte for
  byte.
- Grants on a port or protocol the walk did not probe each passed. The walk
  now takes each end of every port span a rule names and the port either
  side, over TCP and UDP. It takes every protocol a rule names too, and
  fails each grant.

Not run: the compiled rules around a running VM, and Proxmox's nftables
backend (docs/gaps.md, item 27). pve-firewall 6.0.7's changes were read on
2026-11-07, not run.

## The services

### Jellyfin 12.4 (2026-12-23)

Its build `12.4ubu2604-ls65`, on 2026-12-23 and taken before the three days
the estate waits. Against `ls64` its package list moves Ubuntu's apt, dpkg,
GnuPG and jq alone (apt 3.2.2ubuntu0.1, dpkg 1.23.7ubuntu1.1, GnuPG
2.4.8-4ubuntu3.2 and jq 1.8.1-4ubuntu2.2), and Jellyfin's own packages are
`ls64`'s, jellyfin-server 12.4 and jellyfin-ffmpeg 8.1.3. Under Podman 4.9.3
with no network and the stack's capabilities, from an empty `/config`, it
answered `/health` with `Healthy` in a second, gave 12.4.0 with its wizard not
done, logged no error and left every file under `/config` `PUID`'s.

Its build `12.4ubu2604-ls63` of 2026-12-08, under Podman 4.9.3 with the
stack's flags. Against `ls62` its Kerberos, libexpat, SQLite, nghttp2,
util-linux and CA certificates had moved, and Mesa had gone from 26.0.8 to
26.2.4 on LLVM 22, with its VA-API drivers added. jellyfin-ffmpeg 8.1.3
was kept.

- From an empty `/config`, it passed the stack's check in 1 second, while
  its own check still said degraded, and logged its start complete in 6.3
  seconds, its 61 migrations applied and every file under `/config`
  `PUID`'s. It ran as `PUID`, logged nothing as an error, and stopped in
  3.6 s with exit 0.
- Over the `/config` that `ls62` had made from empty, it was healthy in
  1.4 s and logged its start complete in 4.4 seconds, with no migration
  left to apply. Every file stayed `PUID`'s, it logged nothing as an error,
  and it stopped in 3.4 s with exit 0.
- With Intro Skipper 12.0.8.0 in its plugins, on 2026-11-27, the plugin
  loaded, its `meta.json` written as Active with targetAbi 12.4.0.0.

Not run: on this VM, its card or a library.

### Jellyfin's first run (2026-12-05)

`jellyfin-setup.sh` against Jellyfin 12.4.0 on its pinned image from an empty
`/config`, with the `janitorr` profile on, on Podman 4.9.3 in a test container
without systemd, its health checks run by hand.

- It made the administrator `admin` with a generated password, set the
  metadata to `en` and `US`, added Movies, Shows and Music, completed the
  wizard and wrote `JELLYFIN_API_KEY`. It then made Janitorr's account
  `janitorr` and set its policy, in 2 minutes 16 seconds, most of them waiting
  for Jellyfin's health.
- Signed in as Janitorr signs in, `janitorr` took a token and read `/Users/Me`
  and `/Items`. A download was refused with 403, and a static stream answered
  200: playback off makes `GetPlayAccess` None, which Jellyfin's apps honour
  and no endpoint checks (`BaseItem.cs` at v12.4).
- `DELETE /Items/{id}` as `janitorr` passed authorisation, removed the item
  and then failed with 500 on its folder, which Jellyfin reads read-only. With
  the folder gone first, as Radarr leaves it, the item went.
- On 2026-12-04, without Janitorr: run again with `.env`'s values, it changed
  nothing. With the key refused and the administrator's password right, it
  made another and revoked the two older keys named `estate`, leaving one.
  With the password wrong too, it failed, naming the remedy, and exited 1.
  Once the wizard was complete, `GET` and `POST /Startup/User` answered 401
  without a session.
- On 2026-12-05, as root under the stack's unit in the sandbox's media box, on
  Podman 5.4.2 under systemd: from an empty `/config` with an earlier
  install's key left in `.env`, it called that key accepted, since Jellyfin
  answers anyone before its wizard completes, and completed the wizard holding
  no key `.env` named. It now makes another in that case, and did, and a
  second run changed nothing.
- On 2026-12-09, against the pinned `12.4ubu2604` build on the test host's
  Podman, from an empty `/config` each time. A run that stopped after the
  account step had left a wizard the next run refused as begun by hand, as
  Jellyfin answered that step 403. It now signs that account in with
  `.env`'s password, signs the session out and carries on, and did: it set
  the metadata from `.env`, added the libraries, completed the wizard and
  made the key. A wizard begun by hand with another password was refused,
  the step exiting 1 with `.env` unchanged, and that wizard kept its own
  country and language where `.env` named others: the account step now
  comes before the metadata. A run from empty set both, and a second run
  changed nothing.

Not run: this VM.

### The other apps' first runs (2026-12-05)

`firstrun.sh` against Seerr v3.5.2, Jellystat 1.1.12 with its Postgres and
Janitorr v1.8.0 on their pinned images, and Bazarr 1.6.2, Dispatcharr v0.34.1
and Tdarr 3.11.00 on the upstream images the VM's builds start from, beside
the Jellyfin above, with every key empty at the start. Podman 4.9.3 in a test
container without systemd, with a stand-in for `stack.sh`'s `up` of Janitorr
and empty stand-ins for Sonarr and Radarr.

- Before it, the smoke test's new block failed Seerr (`initialized` false),
  Jellystat (state 0) and Dispatcharr (`superuser_exists` false).
- From empty, it exited 0. Seerr's setup was owned by `admin` with Movies and
  Shows, and `SEERR_API_KEY` adopted. Jellystat took its account and Jellyfin
  by the key Jellystat, and `JELLYSTAT_API_KEY` was made, named `estate`.
  Dispatcharr's administrator was made, `BAZARR_API_KEY` adopted and Janitorr
  started.
- Read back from each API: Seerr's user 1 was `admin` with the administrator's
  permission, its Jellyfin `jellyfin:8096` and both libraries enabled.
  Jellyfin held the keys `estate`, Seerr and Jellystat. Each key and password
  in `.env` was accepted, and a wrong one refused.
- Jellystat's page, in Chromium: `JELLYSTAT_USER` with the password as typed
  signed in, so the hash made with Jellystat's own crypto-js matched the
  page's.
- Tdarr, from an empty database, took Movies and Shows with the cache at
  `/temp`. Each held every setting its page gives a new library, differing
  only in name, folder, cache and time, and its page listed both, unscanned
  and unwatched. A first run that sent `getAll` a null `docID` was refused
  with 400, and now sends none.
- Janitorr's render held the three keys and its account. It started, ran its
  clean-up against the stand-ins and logged no error from Jellyfin, Seerr or
  Jellystat.
- Run again: every app OK, the render kept, Janitorr not restarted and `.env`
  byte for byte the same. After it, the smoke block passed for all three.
- Faults, each put back after. A refused `SEERR_API_KEY` or `BAZARR_API_KEY`
  was noted and the app's own adopted, exit 0. A refused `JELLYSTAT_API_KEY`
  was replaced, the older key `estate` removed and Janitorr restarted, its
  render changed. With that key empty and `JELLYSTAT_PASSWORD` wrong, it
  failed, and Janitorr waited.
- A changed Dispatcharr password met its limit of three sign-ins a minute: the
  step waited the 27 seconds Dispatcharr named, then noted that `.env`'s no
  longer signed in, exit 0.
- A fresh Seerr with the administrator's password wrong failed and was left
  uninitialised. With it right, Seerr was set up, its old key noted and its
  own adopted, and Janitorr restarted.
- A Jellystat whose account another had made, with no Jellyfin, took
  `JELLYSTAT_USER` in its place, and the other account's sign-in was then
  refused. Jellystat started before its fresh database answered exited, as the
  unit's restart covers on a host.
- Three Jellyfin keys named Seerr, two left by resets and still valid, became
  the one Seerr holds, and Seerr then listed Jellyfin's users by it.
- Tdarr with a refused key failed with 401 and exit 1. With one library
  removed, it noted the other folder and exited 0, and with both removed, the
  smoke test noted it and the step added both again.

Not run: these under the stack's units, Janitorr deleting anything, or this
VM.

### Seerr's setup with a stranger there first, and an app not running (2026-12-25)

`firstrun.sh` against Seerr v3.5.2 and Jellyfin 12.4.0 on their pinned images,
in one network namespace with no way out, Podman stood in for. A server that
says yes to every sign-in stood for a stranger's Jellyfin, and logged what it
was sent.

- Before this, with the stranger's sign-in first and the setup left open, the
  step had Seerr send that server `JELLYFIN_ADMIN_USER` with its password. It
  said the setup was owned by that account, adopted Seerr's key and exited 0.
  With the setup completed by the stranger it said all was well, and so did
  the smoke test.
- Now each exits 1 and names the address, and the stranger's server was sent
  nothing by the step. The same with the stranger's sign-in made between the
  step's read of Seerr's settings and its own, which Seerr then refused, and
  with a setup its settings marked as begun with Plex. The smoke test fails a
  Seerr complete at that address, and one whose key `.env` does not hold.
- With nobody there first the setup was done, its owner `admin` and Movies
  enabled, and the smoke test passed it. A second run changed nothing. A
  refused `SEERR_API_KEY` was replaced by Seerr's own, and a password Jellyfin
  refused left the setup open.
- A setup begun by hand by Jellyfin's second administrator, at
  `jellyfin:8096`, was finished by Seerr's own key with that owner, and one at
  the VM's own address the same way. Neither run sent a password.
- A stranger who then gave Seerr the address `jellyfin:8096` was refused, as
  Seerr first asks the new address with the key it holds.
- `tests/media-firstrun.sh`, the same against stand-ins, passed 24 of 24, and
  16 of them failed on the scripts as they were. Among them is Jellystat not
  running, or its hash of the password failing: it is named and the run exits
  1, with Seerr set up and Bazarr's key adopted all the same. Before, the step
  ended there and left Seerr's setup open.

Not run: this VM, or Jellystat down under its unit.

### Jellyfin's sign-in through Authentik (2026-12-05)

In the sandbox's media box: Jellyfin 12.4.0 under its unit, on Podman 5.4.2
under systemd, behind the gateway's rendered routes on its Traefik, against
Authentik 2026.11.0 with the gateway's blueprints, over TLS under the run's
CA. CrowdSec's plugin and this VM's firewall were left out, and the plugin's
release came from a copy, as the box has no internet.

- `jellyfin-sso.sh` matched the release's SHA-256, installed plugin 4.0.0.4,
  set the provider and the button and read Authentik's discovery document
  through the gateway, in 40 seconds. `--check` then changed nothing.
- In Chromium, a member of `jellyfin-users` signed in through Authentik by
  password and TOTP, and stopped on the plugin's page: the gateway's
  `X-Frame-Options: DENY` refused the frame of Jellyfin's web client that the
  page waits on. With Jellyfin's route framed by its own origin, the same
  sign-in reached Jellyfin's home as `sso-quinn`, not an administrator (the
  gateway's docs/decisions.md, Jellyfin is framed by its own origin).
- That account held no password, was marked the plugin's and refused an empty
  one, with one device. `systemctl start media-sso.service` gave it a random
  password and signed its device out, the account still the plugin's.
  `make smoke` then passed every Jellyfin line, and the member's next sign-in
  reached the same account.
- A member of `jellyfin-admins` came back an administrator, `sso-sam`. Fifteen
  minutes after the run by hand, `media-sso.timer` started the service on its
  own, which sealed `sso-sam` and signed its device out, and left the first
  account and its new device as they were.
- With Jellyfin's route put back on `chain-internal` for a run, `--check`
  failed on the frame, naming the chain, and exited 1, and `make smoke` failed
  its single sign-on line with it. On the variant both passed.
- On 2026-10-08, against Authentik 2026.8.3 and Jellyfin 10.11.11: a second
  run and `--check` changed nothing, and a rotated secret was reported, then
  applied with an account's link kept. A user in neither group was refused,
  and no account was made. A television's Quick Connect code, approved from an
  ordinary user's session, signed it in.
- On 2026-10-08, the accounts the plugin makes refused a password. A save on
  the dashboard's user page, a rename, a local `sso-` account or a password
  set otherwise each failed `--check`, and a converge set a random password
  where Jellyfin's database held none and marked the account the plugin's.
  Where `jellyfin.db` was missing, locked, a link, a pipe or a directory, both
  failed and changed nothing. So they did with its `-wal` or `-shm` planted as
  a link to a root-only file.
- On 2026-10-08, the plugin page's three "(Insecure)" switches, a second
  provider, a second local administrator and a login page offering the button
  twice each failed `--check`. Jellyfin's fixed address opened the Pi's 443
  through this VM's firewall. A neighbour did not, nor did the Pi's 80 or
  another host's 443.

Quick Connect and an account in neither group ran on 2026-12-09 (below).
Not run: a rotated secret on these releases, or any of it on this VM
(docs/gaps.md, item 18).

### Jellyfin, Seerr and the admin routes through Authentik (2026-12-09)

Under Podman on the test host, not in a box: Authentik 2026.11.0 with the
gateway's blueprints, its Postgres, and the gateway's rendered routes on
Traefik 3.8.1 over TLS under the run's CA. Jellyfin on its pinned
`12.4ubu2604` build and Seerr v3.5.2 ran with their stacks' flags. Chromium
trusted the run's CA from a certificate store holding it alone, so no
certificate error was set aside. Departures from a host:

- CrowdSec's plugin was left out, its middleware a pass-through.
- Jellyfin and Seerr shared one container's network, standing in for the
  VM's address, with the names `jellyfin` and `seerr` its own.
- Neither was given the test host's proxy, and Jellyfin trusted the run's
  CA beside its image's own.
- Their health checks were run by hand, as the test host has no systemd.
  So `jellyfin-sso.sh`'s first run installed the plugin, then could not
  restart Jellyfin's unit. Jellyfin was restarted by hand and the step run
  again.
- `firstrun.sh` ran with the `requests` profile alone.
- For the admin routes, the test host's address took `ADMIN_PEERS`'s place
  in Traefik's rendered `admin-only`, and a stand-in at Sonarr's port
  answered with the headers it was sent.

What it showed:

- `jellyfin-sso.sh` found the pinned plugin, set the provider, the button
  and Quick Connect, and read Authentik's discovery document through the
  gateway. `--check` then changed nothing.
- `firstrun.sh` completed Seerr's setup as Jellyfin's administrator, with
  Movies and Shows, and adopted `SEERR_API_KEY`. A second run changed
  nothing.
- In Chromium, quinn, a member of `jellyfin-users`, pressed "Sign in with
  Authentik" on Jellyfin's login page. Authentik asked for a password and
  TOTP code, then offered a passkey, which was put off. Jellyfin opened at
  its home as `sso-quinn`, not an administrator.
- In a second browser, Seerr's login offered Quick Connect and showed a
  six-digit code. Entered on Jellyfin's Quick Connect page in quinn's
  session, it was authorised, and Seerr signed in as `sso-quinn`, a
  Jellyfin user with the request permission alone. It did so again for the
  account Seerr then held.
- olly, in no group, met Authentik's "Permission denied", and Jellyfin
  made no account: it held `admin` and `sso-quinn` alone.
- Seerr's backdrops, the posters its pages load from TMDB and its check of
  GitHub for a newer release failed, the test network refusing them. Its
  proxy of quinn's avatar failed too, as the account has no picture.
- With Jellyfin replaced and back, the gateway answered 503 for it until
  its 30-second health check saw it again.
- At `sonarr.${DOMAIN}`, the embedded outpost sent sam, a member of
  `gateway-admins`, to Authentik, which asked for a password and TOTP code.
  Back at Sonarr's address, the stand-in was given sam's username, name,
  email, groups and JWT, from the provider Sonarr and the outpost at
  2026.11.0. quinn met Authentik's "Permission denied", and nothing reached
  the stand-in. With `admin-only` as rendered, the route answered 403 before
  Authentik.

Not run: any of it on the VM, through CrowdSec's plugin or the VM's
firewall, a sign-in by passkey, a television's app and the real apps behind
the admin routes.

### Jellyfin's plugins (2026-10-23)

- Intro Skipper's release matched the MD5 in its manifest and the SHA-256
  pinned here, and loaded after one restart, Active with its two tasks and
  `autoUpdate: false`. Another version in its place was replaced, and a
  download that did not match installed nothing.
  `JELLYFIN_INTRO_SKIPPER=false` removed it.
- On 2026-10-09, on 12.2, nine things planted in the plugins directory as
  Jellyfin's account were each named within a second, and nothing was
  removed: a third plugin, an assembly at the top, links out of the tree, a
  named pipe and old versions beside the pins, with an assembly and a link
  in `configurations`. Nothing was opened through a link.
- On 12.2 with 12.0.5.0, and on 12.3 with 12.0.6.0, Intro Skipper found the
  intros of generated episodes sharing a 25-second melody, at 7.3 to 36.3
  seconds against the 8 to 38 they were made with.

Not run: detection on real episodes (docs/gaps.md, item 7).

### Transcoding, with a stand-in card (2026-10-08)

Against Jellyfin 10.11.11 and 12.2, the stand-in an `nvidia-smi` and a
wrapper around jellyfin-ffmpeg that answers NVENC and CUDA calls.

- A converge proved the GTX 1070 Ti's codec lists and HDR tone mapping and
  set them. A second run and `--check` changed nothing, and a change made
  through the API failed `--check` until a converge put it back.
- A codec the decoder or encoder refused, a failed tone map, a driver that
  did not answer, a container without `nvidia-smi`, a probe killed part-way
  and a refused API key each failed, with Jellyfin left as it was.

Not run: a card (docs/gaps.md, item 5).

### Trickplay's settings, against Jellyfin 12.4 (2026-12-12)

`jellyfin-transcode.sh`'s API part run against the pinned
`version-12.4ubu2604` image (12.4.0), its first run done through the API,
with no card and no library.

- `--check` failed both the transcoding and trickplay's two settings,
  which 12.4 leaves off. A converge set both and said so. `--check` and a
  second converge then passed, changing nothing.
- With trickplay's two settings put back off by hand, a converge turned
  them on. Every other key of the server's configuration, and of
  `TrickplayOptions`, read the same before and after.
- `system.xml` held both settings, and after a restart `--check` passed.
- Against a stand-in API: a server that does not keep trickplay's settings
  failed the run, naming them. One that does not keep the transcoding was
  failed, and trickplay was left as it was.

Not run: trickplay's task on a card, so neither the time saved nor the
pictures themselves were seen (docs/gaps.md, item 5).

### Ollama's step, on the CPU (2026-12-25)

On 2026-12-25, 0.40.26, read at its tag, commit e26e8ad7, against 0.40.25,
and taken before the three days the estate waits. The server's routes,
`envconfig/config.go`, `discover/cuda_compat.go` and the default context by
the card's memory in `server/routes.go` are as they were. What changed in
its chat handler concerns hosted models and parsers the pinned model does not
use, and its new agent runs from the command line alone.

It moves llama.cpp to b13665, and 28 of the 171 commits between change the
Vulkan backend the card runs on. On NVIDIA's driver it no longer optimises
the shaders it compiles (`GGML_VK_SPIRV_OPT=1` has it do so), and on every
card it replays the commands it recorded for a graph it has met before
(`GGML_VK_DISABLE_GRAPH_REPLAY=1` stops it).

Under Podman 4.9.3 as the stack runs it, as `PUID` with no capability, it
gave 0.40.26 at `/api/version`, logged the same 30 settings as 0.40.25 with
Ollama's cloud disabled, listened on `0.0.0.0:11434` and found the CPU
alone. `ollama list`, the health check, answered. `scripts/ollama.sh` ran
against it with a model of 92 MB in place of the pinned one. `--check` named
the model as missing. The converge pulled it through the second server, held
it to its digest, made `inbox-zero` with the context asked for and had an
answer from it, then failed for want of a card, as it must. A chat, a reply
held to a JSON schema and a `keep_alive` of 0 went as on 0.40.25.

On 2026-12-15, Ollama 0.40.22's image under rootful Podman on a test host
with no card, run as `PUID` on a read-only root with no capability and
`OLLAMA_NO_CLOUD` set, against `scripts/ollama.sh` and the API it calls.

- The pinned model pulled from ollama.com, and `/api/tags` gave it the
  pinned digest. A pull by digest was refused as an invalid name, so the
  step holds the tag to its digest after the pull.
- A second server on another network, over the same directory, pulled a
  small model, and the first listed it at once, as the step's pull needs.
- `/api/create` made `inbox-zero` from the model, with the model's own
  parameters and `num_ctx` 16384. Loaded, it took 5.1 GiB, 2304 MiB of that
  its context's cache.
- The server logged Ollama's cloud as disabled and asked ollama.com for
  nothing. `ollama list`, the health check, answered with `OLLAMA_HOST` at
  `0.0.0.0:11434`.
- With `OLLAMA_NUM_CTX` at 8192, `--check` failed the alias of 16384 tokens,
  naming `make ollama`. The converge made it again at 8192, then failed the
  answer, as it must with no card: 2.4 of its 4.0 GiB on the card by
  Ollama's count, which reads the CPU's share wrongly. A second `--check`
  passed the model and the alias. Each run left the model unloaded.

Not run: the card, so neither Vulkan, its changes in 0.40.26 among it, nor
the answer's speed was seen, the gateway's route, and Inbox Zero against it
(docs/gaps.md, items 5 and 59).

### Ollama's unit on the card's spec (2026-12-25)

The real unit ran in the sandbox's media box (`../docs/sandbox.md`), on
Podman 5.4.2 and crun 1.21. The toolkit, at 1.20.3, wrote the spec from
Debian's packages of the driver, 550.163.01-2. NVML's answers, the card's
nodes, the module's file under `/proc/driver` and the socket of
`nvidia-persistenced` were stood in for.

- With its read-only root and no tmpfs but `/tmp`, the unit failed as the
  operator's had, to the same lines of the journal.
- Each of the spec's six hooks was run alone on a read-only root. Three
  failed with "read-only file system": `create-symlinks`, `update-ldcache`
  and `disable-device-node-modification`. On a writable root all six ended
  well, the last of those three only with the module's file there.
- crun's source at 1.21 makes the root read-only at the end of
  `libcrun_set_mounts` and runs the createContainer hooks next. On the same
  options, crun 1.31 and runc 1.1.15 made the container.
- With the four tmpfs, `../tools/stack.sh . up ollama` took the unit from
  failed to healthy in 13 seconds. Its root was read-only, `PUID` could
  write files in `/tmp` and `/ollama` alone, and it held no capability. With
  the VM's firewall loaded, its port answered the Pi's address and dropped
  another on the LAN.
- As the server started, the loader dropped the driver's own ICD,
  "libXext.so.6: cannot open shared object file", and opened the EGL library
  the estate's names. Called by a small program in the same image, that
  library looked for the module and for a card on the PCI bus, and gave up
  for want of both. The server ran on the CPU.
- `scripts/ollama.sh`, with a model of 270 MB pinned in `.env`, passed the
  model, made the alias and failed the answer, as it must with no card. On a
  container made before the VM had the EGL library, it stopped at once and
  named `make gpu`.
- Without `compose.gpu-nvidia.yaml`, or with Intel's file, every unit
  rendered as before. Without either, Ollama's was healthy, had no node of
  the card's and answered on the CPU.
- `make validate` failed each fault planted: the four tmpfs taken out, one
  of them, its mode or `dev`, and `read_only` set on Jellyfin.

Not run: the card, so neither Vulkan finding it nor the model in its memory
was seen (docs/gaps.md, item 5). The box's kernel has no AppArmor, which the
VM's has.

### Ollama's pull over a registry that stalls (2026-12-25)

`scripts/ollama.sh`'s pull on Ollama's pinned image under Podman 4.9.3, from
a stand-in registry with one model of 52 MB, the two in a network namespace
with no way out, driven on a terminal of its own.

- As it was, a registry that sent 1 MiB of the model and then nothing left
  the terminal at the pull's first line. Ollama asked for the same bytes
  again every 31 seconds. Ctrl-C at 100 and 110 seconds ended nothing, and
  the container, killed, had kept nothing.
- Now the same registry was asked again each 20 seconds, from the MiB that
  came before, with a line for each half minute. Whole, slow at 4 MB/s or
  with every connection frozen for 70 seconds in the middle, the pull ended
  with 0. Frozen, it went on from the 17 MB that had come, where the pull as
  it was asked for all of it again.
- With the registry gone for 40 seconds it waited and went on. Gone for
  good, it ended with 1, the last failure and how much was there, and the
  next pull went on from there. A refusal ended it after 30 seconds, Ollama's
  own limit, with "403: no" from the server's log, and a killed server at
  once.
- Ctrl-C at five moments, `podman stop` and the terminal's loss each ended
  it with 130 within three seconds, the part file saying how much came.
- A part file cut short, left by a container killed as Ollama wrote it,
  failed each pull with "EOF" as it was. Now the model's parts were cleared
  and it was pulled afresh.

The limits of five minutes and two hours were cut to seconds here.
`../tests/media-ollama.sh` repeats the rest against a stand-in for the server.

Not run: ollama.com's registry or the pinned model, and nothing on the VM.

### Jellyfin moved across a release (2026-10-08)

10.11.11 moved to 12.2 on its own tree of six accounts, the provider's links
and both plugins. 12.2 migrated the database as it started, loaded the SSO
plugin and refused the old Intro Skipper, which `jellyfin-plugins.sh` then
replaced. Every account was kept. 10.11.11 on the migrated tree passed its
healthcheck and failed its queries, and the archive `backup.sh` wrote before
the move brought it back whole.

Not run: a library's items migrated.

### Seerr v3.5.2 (2026-11-30)

- v3.5.1 from empty, then v3.5.2 over its configuration, on 2026-11-13:
  healthy, as 2000 with no capability, nothing logged as an error or a
  warning.
- Signed in by Jellyfin's administrator, Seerr was given Radarr and Sonarr
  by the converge, which turned its local sign-in off (the download side,
  below).
- On 2026-10-08, v3.5.0 signed alice in by Quick Connect against Jellyfin
  10.11.11 and 12.2, and answered every call Homarr and Janitorr make that
  needs no TMDB. It no longer returned a requester's notification tokens
  from a request, as v3.4.1 had.

Not run: TMDB, which the test network refused.

### Homarr v2.17.1 (2026-12-22)

Later on 2026-12-22, with Valkey 9.2.2 rebuilt for Debian 13 on 2026-12-21,
the image was built with no network as below and passed its own checks. From
an empty `/appdata`, with the stack's flags, Homarr was live in 6 seconds.
Valkey's server ran as `PUID` with no capability and answered. A key it
saved to `valkey.rdb` was there after a restart. An icon was served from
Homarr's own origin as `image/svg+xml`. Nothing was logged as an error.

On 2026-12-22, under Podman 4.9.3 on a test host, with the stack's flags and
secrets: `homarr.sh`'s own API code against Homarr, and stand-ins for the
five integrations the `homarr` profile keeps, each refusing a request without
its key. A one-off with the credentials provider made the account, as an
install's does. Nothing stood in for Authentik, so its discovery document was
not read.

- Both images, v2.16.0 from the committed tree and v2.17.1 from this one,
  built with no network, each icon fetched beforehand and checked against the
  sum its `ADD` pins, as Podman 4.9.3 refuses `ADD --checksum`. Each passed
  its own checks.
- v2.16.0 from empty: the bootstrap and the converge made everything, and a
  check passed.
- v2.17.1 over that data: live in 3 seconds, with migrations 0057 to 0059
  applied, a board's container opacity, an instance ID on each item, which
  the 13 items made before do not hold, and the table and trigger of a
  board's save receipt. A check before any converge passed, and a converge
  and a check changed nothing.
- v2.17.1 from empty: the bootstrap and the converge made everything in 18
  seconds, and a second converge and a check changed nothing. The stand-ins
  answered every test with its key.
- next-server, nginx and Valkey's server ran as `PUID` with no capability
  left, and `/appdata` was `PUID`'s. An icon was served from Homarr's own
  origin as `image/svg+xml`.
- v2.17.1 ships DOMPurify 3.5.1, whose SVG element list no longer holds four
  attribute names 3.4.17 listed there, and `homarr.sh`'s list follows it. It
  still ships Redis 8.8.4, whose channel now sets its keys with `PXAT`, which
  Valkey 9.2.2 serves. Its seeds, its Dockerfile but Node 24.24.0 and every
  integration the estate uses, slskd's test among them, are as they were.

On 2026-12-06, at v2.16.0, in the sandbox's media box, on Podman 5.4.2 under
systemd: Homarr under its unit with the stack's flags and `homarr.sh` as an
install runs it. Stand-ins stood at the stack's pinned addresses for the
five integrations the box's profiles keep, each checking its key, and for
Authentik's discovery document under the run's CA. The box has no pids
controller, so the run's override turned Homarr's PID limit off.

- Both images, v2.15.0 from the committed tree and v2.16.0 from this one,
  built with the hosts' Podman and passed their own checks: no file named
  jsDelivr, nginx's template passed `nginx -t`, and Valkey's server took
  Redis's place.
- v2.15.0 from empty: the converge made the account, the header, the
  settings, five apps and their integrations, the groups and both boards,
  and `--check` passed.
- v2.16.0 over that data: healthy after its unit's restart, with migration
  0056 applied, which remakes each integration's link to its app so that
  deleting the app clears the link. Every integration kept its app. A check,
  two converges and a check changed nothing.
- v2.16.0 from an empty `/appdata`: the converge made everything in 39
  seconds, and a second converge and a check changed nothing. The stand-ins
  answered every test with its key, and Homarr read the discovery document.
- Every process ran as `PUID` with no capability left, Valkey's among them,
  and `/appdata` was `PUID`'s. An icon was served from Homarr's own origin. A
  key Valkey saved was there after a restart.
- On 2026-12-09, Valkey 9.2.2's server and client over v2.16.0's image, the
  rest of the image unbuilt: no library was missing, and the server started
  as `PUID` with no capability on `valkey.conf`. A key it saved to
  `valkey.rdb` was there after a restart. Redis 8.8.4's dump, RDB format 14,
  still made 9.2.2 exit.
- v2.16.0 ships Redis 8.8.4 and DOMPurify 3.4.17, as v2.15.0 did. At v2.15.0
  on 2026-11-30, on a test host's Docker: Redis's dump, RDB format 14, made
  Valkey 9.2.1 exit, hence `valkey.rdb`. `interact` on a qBittorrent
  stand-in, granted to a group holding alice and not bob: bob's list and
  pause were refused 403, alice's answered, and with no session the list was
  refused 403 and the pause 401. An SVG banner with attributes the sanitiser
  drops, or drawn with `<use>`, was refused at upload, and a `javascript:`
  link was gone from the served file. On a one-off, `reset-password` as
  `PUID` gave a password that signed in.
- On 2026-12-14, `custom.css` in a stand-in page, in a `<style>` in its
  head as v2.16.0's root layout puts it, in Chromium, light and dark. A
  pane brightened over 0.45 seconds, past half its lift after a tenth of a
  second, and its sheen's box stayed still, with no outline inside the
  pane. The file before it snapped the fill at once and moved the sheen's
  box 9.2 by 7.8 pixels, whose edge showed inside the pane. At rest the two
  drew alike.

Not run: v2.17.1 under its unit or with Authentik's discovery document, on
this VM or against a real \*arr, Jellyfin, Seerr or Authentik.

### Homarr's declaration and sign-in (2026-11-16)

- With stand-ins answering as the seven integrated services and as
  Authentik's discovery document, `homarr.sh` set v2.12.0 up from empty in
  23 seconds, and its `--check` passed. On v2.13.1 the check passed on
  v2.12.0's data, and two converges changed nothing. From empty, v2.13.1
  took the whole declaration in 24 seconds.
- On 2026-10-08, against Authentik 2026.8.3 with the gateway's blueprints
  and Traefik serving the gateway's routes under a test CA: anonymous, every
  page ended on Authentik's sign-in form. A member of `jellyfin-users`
  landed on the media board and was refused the admin board and its calls. A
  member of `gateway-admins` landed on the admin board, whose pause reached
  qBittorrent. An account in neither group was refused by Authentik.
  Homarr's Log-out landed on Authentik's page for it.
- On 2026-10-11, Chromium 141 drew the banner at 390, 844, 1280, 1920 and
  2560 pixels wide, its edges and corners the cards'.

Not run: Homarr's integrations against the real services and a sign-in
through Authentik itself. Nor was the banner seen in another browser or
through the gateway (docs/gaps.md, item 39).

### Dispatcharr 0.35.1 (2026-12-24)

On 2026-12-24, 0.35.1, read at its tag, commit 58da2fdf, against 0.35.0 and
taken before the three days the estate waits, under Podman 4.9.3 in modular
mode beside the pinned Postgres and Valkey, with the stack's capabilities.

- Its 16 commits fix the live proxy's stops and failover, the guide's choice
  among sources sharing a `tvg-id`, the DVR's file names when two recordings
  start together and M3U streams with unusable hash keys. They add no
  migration.
- Its init now also gives `PUID` the EPG and M3U caches under `/app/media`,
  in the container's own layer here. A warning of a small `/dev/shm` runs in
  the all-in-one mode alone.
- Of the files the estate cites, only `apps/channels/tasks.py` changed, and
  its DVR still writes under `/data/recordings`.
- From empty it answered, refused its API without a session with 401 and
  applied its 191 migrations. Six processes ran as root with the five
  capabilities the stack grants and fifteen as `dispatch` with none. It
  stopped in 4 seconds with exit 0 and answered again after a start.

On 2026-12-22, 0.35.0, read at its tag, commit 6e9e7420, against 0.34.1,
under Podman 4.9.3 on a test host, the all-in-one image alone, as its own
Postgres and Valkey run it.

- 0.34.1 from empty, given an account, three channel groups and five
  channels, then 0.35.0 over the same `/data`: it answered in 8 seconds and
  applied two migrations, a sort order for each channel group, left empty for
  the three, and the guide's compact dates, with no row to change. 191
  migrations were applied and none left. The account signed in through the
  API and its five channels came back.
- Its nginx is 1.28.3-2ubuntu1.16, whose changelog holds Ubuntu's fixes from
  1.13 to 1.16, so the image no longer lags Ubuntu's security updates, and
  gap 47 is closed.
- Every file the estate cites is as it was but `entrypoint.sh`, which exports
  `SAFE_MODE`, off unless set, and `03-init`, whose IPv6 probe reads
  `/proc/net/if_inet6`. Sign-in stays limited to 3 a minute, and the schema's
  route gains a limit of 50. The guard on a stream's address now lets `HEAD`
  through and still dials the address it checked.

On 2026-12-09, at 0.34.1 in modular mode, in a media box, Debian 13 with
Podman 5.4.2 and no network, each container started with the flags
`tools/quadlet.py run-args` renders from the stack, in a stand-in for
gluetun's namespace. The box's cgroups have no pids controller, so
`--pids-limit` was left out.

- The all-in-one image at 0.34.1 made its cluster, PostgreSQL 17, and an
  account and five channels were added to it. With that container still
  running outside a unit, `scripts/dispatcharr-db.sh` stopped before it
  changed anything, and said why.
- With it stopped, the carry dumped 63 tables, replayed them into
  PostgreSQL 19.0 in one transaction and found each table's rows alike, in 10
  seconds. A second run did nothing.
- That first carried cluster was made with `/dev/shm` writable, so initdb
  chose POSIX shared memory, and under the stack's read-only root the server
  stopped at its first start: `could not open shared memory segment`,
  `Read-only file system`. The carry now makes its cluster under the stack's
  read-only root, where initdb chooses System V, as it does for a cluster the
  stack makes from empty.
- Celery, as `PUID`, read an empty Django secret: the web makes `/data/jwt`
  as root, mode 0600, and Celery waited on `migrate --check` until it gave
  up. The script now makes the secret, or hands it to `PUID`, before every
  start.
- Then all four started. start.sh sized Postgres at 8 per cent of 16087 MiB
  (`shared_buffers` 321MB), the web answered through nginx in 7 seconds and
  Celery a ping in 23. The carried account signed in through the API and its
  five channels came back, with 189 migrations and none unapplied, over TCP
  to 127.0.0.1. Celery's DVR address was `http://127.0.0.1:5656`, and Valkey
  held 24 keys. The database, the cache and Celery ran as 2000, and the web's
  uWSGI and Daphne as `PUID`'s account.
- Postgres refused a loopback connection without its password, `no password
  supplied`, and Valkey answered `NOAUTH`, so both of `make smoke`'s checks
  passed. Planted, a cluster made without `--auth-host` answered without a
  password and Valkey without `--requirepass` answered `PONG`: smoke fails
  each.
- `backup.sh`'s `pg_dump` ran in `media-dispatcharr-db`, the drill's
  `pg_restore` read the dump whole, and `restore.sh`'s load into a fresh
  server on an empty directory brought back the account and the channels.
  The web and Celery started on it.
- Planted: without `dispatcharr-db`, Podman refused to start the database
  (`statfs`, `no such file or directory`). A carry stopped by TERM while it
  replayed left no `dispatcharr-db`, no staging directory and no one-off
  container, and the next run completed. A link in the secret's place was
  refused, its target untouched. `--drop-old` removed the old cluster and the
  dump. With no old cluster, the script made an empty directory, and
  Dispatcharr migrated from empty, 189 migrations.
- On 2026-11-30, its recordings on the HDD: with `DATA_ROOT/recordings` at
  `/data/recordings`, owned by `PUID` and setgid as `host-prep.sh` makes it, a
  file written there as `PUID` landed in it. Podman 5.4.2 mounted the two in
  either order alike.
- On 2026-11-30, a dump from before a move: 0.32.0's, with an account and a
  channel, loaded into 0.34.1's emptied schema, and after its restart 0.34.1
  migrated it with both kept. A dump cut in half failed and left the database
  as it was.
- Later on 2026-12-22, the cache the stack gives Dispatcharr, Valkey 9.2.2
  rebuilt on Alpine 3.25.1, with its flags and password as 1000:1000 on a
  read-only root with no capability: it answered `PING` with the password
  within a second and kept its 300-second idle limit. It refused a request
  with no password as `NOAUTH` and one with a wrong password as `WRONGPASS`.

Not run: 0.35.0 in modular mode, with the estate's Postgres and Valkey. On
this VM, gluetun's own namespace, the stack's units starting the four in
order, or a stream or a recording through Celery's DVR queue.

### Tdarr 3.14.00 (2026-12-18)

Read against 3.13.00 from both images and taken before the three days the
estate waits for a release. The first nine of their sixteen layers are the
same, and so are their 431 packages and their init scripts, on Ubuntu
24.04.5 with jellyfin-ffmpeg8 8.1.2-5 and HandBrake 1.10.2. Only Tdarr's own
layers differ. Its page still takes monaco-editor 0.36.1, and the settings
it gives a new library are 3.13.00's, setting for setting. The server's
string tables still hold `create_seeded_api_key`, `seededAdminPassword` and
`auth/reset-password`.

As built here under Podman 4.9.3, whose builder refuses `ADD --checksum`, so
for this run alone the same tarball, checked against the same sha256, was
copied in its place: the build's own checks passed. Its page,
`main.5f821762.js`, asks `/monaco/vs` and no jsDelivr, and Tdarr answered
Monaco's `loader.js` as JavaScript.

- From empty with the stack's environment and a key of the form `setup.sh`
  makes, it refused anonymous calls to the data API with 401 and took the
  key. `admin` signed in with `TDARR_ADMIN_PASSWORD` and was refused with
  the key, and a registration was refused 403. The MCP endpoint refused a
  call without the key with 401 and answered one with it 503, as it is off
  until turned on. Neither the password nor the key reached the log.
- A key without the `tapi_` prefix was refused, and the data API refused
  it 401, as 3.13.00 did. `validate.sh` already holds the key to that form.
- The internal node registered within 12 seconds.
- `firstrun.sh`'s Tdarr step signed `admin` in with the password and added
  Movies and Shows, with the transcode cache at `/temp`, unscanned. A second
  run found both libraries and changed nothing.

Not run: on this VM, a server made before 3.12.00 moved to the password,
`smoke.sh` whole or a transcode.

### Unpackerr (2026-12-14)

On 2026-12-14, 1.1.1, read against 1.1.0 and taken before the three days
the estate waits for a release. It changes ntfy's hooks and the hooks'
help, adds an Arabic translation and moves its base to Alpine 3.25. The
files the stack and `validate.sh` cite are unchanged. Under Podman 4.9.3
it started as v1.1.1 and logged no error.

On 2026-12-02, 1.1.0 on the rendered file, against stand-ins for Sonarr and
Radarr each holding one finished download, on a test host's Docker.

- Both were extracted within 15 seconds, at 664 and 775 under `UMASK` 002
  and at 644 and 755 under 022, every file `PUID`'s.
- It ran as `PUID` with no capability and `no_new_privs`, listened on
  nothing and wrote nothing in `/config`. It asked the stand-ins only for
  their queues with the right key and logged no error.
- It refuses a Starr app's archive that would unpack to more than 7.5 times
  its size, a cap no setting changes for them. Archives of text packed some
  50 to 1 were refused, and archives of random data, which pack as video
  does, were not.

Not run: against the real Starr apps.

### The \*arrs and qBittorrent (2026-12-25)

Each from an empty `/config`, with the stack's capabilities, account and Forms
authentication, on a test host's Docker unless a line names Podman.

- On 2026-12-25, qBittorrent 5.3.2's build ls496, read against 5.3.1 and run
  beside it under Podman 4.9.3, taken before the three days the estate
  waits. Three of its 2,815 regular files changed: `qbittorrent-nox`, the
  build's version and the package manager's log. Its 71 packages are the
  same. From an empty `/config` it was healthy in under 2 seconds, and
  `seed.sh`, `downloads.sh` and `qbittorrent-seeding.sh` each set what is
  qBittorrent's and passed `--check` on it.
  Over 5.3.1's `/config`, with one torrent finished and one waiting for
  peers, it changed none of 241 preferences and left the converge nothing to
  do. 5.3.1 then took the same files back, both torrents as they were. On
  each, the seeded password signed in and a wrong one was refused with 401.
  Behind the trusted proxy, the fifth wrong password banned the client the
  proxy named and no other. A LAN address that named a new client with each
  password was banned by its own address. 5.3.1 did the same.
- On 2026-12-25, what 5.3.2 changes for Decluttarr v2.2.0. In its Web API
  `completed`, `amount_left` and `progress` now count whole pieces alone.
  Decluttarr's slow-download job takes a torrent's speed from `completed`
  every ten minutes and removes the torrent at its fourth cycle in a row
  under 100 KB/s. Peers held both versions to a set speed, with cycles and
  pieces at a sixteenth of the real ones, and the speed was worked out as
  that job does. At 123 KB/s, with pieces standing for 16 MiB, 5.3.2 gave no
  strike in nine cycles. At 111 KB/s it gave one in nine with 32 MiB and two
  in ten with 64 MiB, never two in a row. 5.3.1 gave none.
- On 2026-12-24, Radarr 7.1.2's build ls332, read at its tag, commit
  20851c9c, against 7.0.3 under Podman 4.9.3 with no network, taken before
  the three days the estate waits.
  Its 48 commits move .NET to 10.0.16, keep API keys in escaped query
  strings and Slack's webhook out of its logs, update a vulnerable
  cryptography library, time out ffprobe and keep housekeeping from running
  beside other tasks. With the stack's API key and Forms authentication it
  answered `/ping` in 5 seconds. Each of the 14 endpoints `downloads.sh`
  reads answered 200 in 7.0.3's shape, and the schemas of download clients,
  indexers and notifications held the same fields. Over 7.0.3's `/config` it
  migrated and answered `/ping` in 3 seconds. It logged no error.
- On 2026-12-23, Prowlarr 3.2.1's build ls174, read against 3.1.0 under
  Podman 4.9.3 with no network and no account, taken before the three days
  the estate waits.
  Its 22 commits fix indexers, keep Telegram's and Slack's secrets out of its
  logs, send each `Set-Cookie` header apart and keep housekeeping from running
  beside other tasks, and add no migration. It answered `/ping` in 3 seconds.
  Its status answered 401 without the key and with a wrong one, and 3.2.1.5871
  with it. It logged no error, and `PUID` owned all of `/config` but the
  read-only custom definitions.
- On 2026-12-23, Lidarr 3.1.6's build ls54 and Bazarr 1.6.3's ls378, under
  Podman 4.9.3 with no network and no account, taken before the three days
  the estate waits.
  Each moves Alpine's packages alone: apk-tools to 3.0.13 in both, BusyBox to
  r35 and krb5's libraries to 1.22.5 in Lidarr's, BusyBox to r34 and SQLite's
  package to r1 in Bazarr's. Lidarr answered `/ping` in 3 seconds, its status
  401 without the key and with a wrong one and 3.1.6.5079 with it, and an XHR
  without a session 401. It logged no error, and `PUID` owned all of `/config`
  but the read-only plugins directory. Bazarr was built under
  `images/bazarr`'s rewrite, which applied. It served its page with 200 and
  refused its API without a key with 401. Its errors were its asks of GitHub,
  for want of a network, and a bind to IPv6, after which it listened on IPv4.
- On 2026-12-19, Sonarr 4.0.20's build ls10, under Podman 4.9.3 with no
  network, taken before the three days the estate waits. It changes
  apk-tools to 3.0.12, krb5's libraries to 1.22.4 and SQLite's package to
  3.54.1-r1, its library the same file, and its `/app/sonarr/bin` is ls9's
  byte for byte. Its `lsiown` now changes a link's own owner, not its
  target's (`chown -h`): with a link in `/config` to `/etc`, ls9's start
  gave the container's `/etc` to `abc` and ls10's changed the link alone.
  Every linuxserver image pinned here now carries that `lsiown`. It
  answered `/ping` in 4 seconds, and its status 401 without the key and
  4.0.20.3014 with it.
- On 2026-12-15, Radarr 7.0.3's build ls331, taken before the three days the
  estate waits. It changes apk-tools to 3.0.12 and SQLite's library to 3.54.1,
  and its `lsiown` now changes a link's own owner, not its target's
  (`chown -h`). It was not run.
- On 2026-12-14, Bazarr 1.6.3's build ls377, built under `images/bazarr`'s
  rewrite with Podman 4.9.3, taken before the three days the estate waits.
  The rewrite applied and left no Python naming jsDelivr. From an empty
  `/config` its page answered 200 in 15 seconds and its API 401 without a
  key, and it asked GitHub for its announcements. Its new allowlist of host
  names and its trusted proxies are both empty by default, so it answers
  any host and takes `X-Forwarded-Proto` from any client, as before. Read,
  not run: its sign-in by OpenID, its new translation services and its
  backup upload, none of which the estate sets.
- On 2026-12-12, Sonarr 4.0.20's build ls9, under Podman 4.9.3, taken before
  the three days the estate waits. It changes SQLite's library to 3.54.1 and
  xz to 5.8.5 alone, and answered `/ping` with 200.
- On 2026-12-11, Prowlarr 3.1.0's build ls172 and SABnzbd 5.1.3's ls285,
  under Podman 4.9.3 with no network and the stack's capabilities, taken
  before the three days the estate waits. Each changes Alpine's packages:
  apk-tools 3.0.11, BusyBox 1.37.0-r32, SQLite's library 3.54.1 and xz
  5.8.5, and SABnzbd's Python 3.14.11 with cryptography 51.0.1. Prowlarr's
  `/app` is ls171's byte for byte but `package_info`, which names the build,
  and SABnzbd's is ls284's. Prowlarr answered `/ping` in 2 seconds. Without
  the key or with a wrong one it answered 401, and with it 200. Its one
  error was the update of its definitions, which needs the network. SABnzbd
  gave its version in 2 seconds, refused its queue without a key and with a
  wrong one, and logged no error. Each ran as `PUID`, which owned all of
  `/config` but Prowlarr's read-only custom definitions.
- On 2026-12-09, Lidarr 3.1.6's build ls52, under Podman 4.9.3 with no
  network and the stack's capabilities, which changes Alpine's packages
  alone: apk-tools 3.0.11, BusyBox 1.37.0-r32, libffi 3.8.3, SQLite's
  library 3.54.1 and xz 5.8.5. Its `/app/lidarr/bin` is ls51's byte for byte,
  its own SQLite among it. It answered `/ping` in 5 seconds. Without the key
  or with a wrong one it answered 401, and with it 200. A browser's `/` was
  sent to `/login`, an XHR without a session was answered 401, and it logged
  no error. `PUID` owned all of `/config` but the read-only plugins
  directory, which stayed empty.
- On 2026-12-07, Radarr 7.0.3's build of 2026-12-06, under Podman 4.9.3 with
  no network, which changes Alpine's packages alone: OpenSSL 3.5.10,
  apk-tools 3.0.11, BusyBox 1.37.0-r32 and xz 5.8.5. It answered `/ping` in
  5 seconds. Its status was 401 without the key and with a wrong one, and
  200 with it, and `PUID` owned all of `/config`.
- Sonarr 4.0.20's build of 2026-12-05, under Podman 4.9.3 with no network,
  answered `/ping` in 4 seconds. Its status was 401 without the key and with a
  wrong one, and 200 with it, and `PUID` owned all of `/config`. It logged no
  error.
- On 2026-11-16, Radarr 7.0.3 over 6.4.4's `/config` applied migration 243,
  rewriting a file's media info into streams, and its API still gave the old
  fields. With `DisabledForLocalhost`, `/initialize.json` on loopback
  answered with the API key and no session.
- Trivy, on 2026-11-19, found no HIGH or CRITICAL finding with a fix in
  Prowlarr, and 10 CRITICAL and 165 HIGH in Lidarr's .NET runtime
  (docs/gaps.md, item 46).

Not run: against real indexers or a real library, nor through the tunnel,
and Decluttarr against 5.3.2.

### FlareSolverr (2026-12-22)

Built here over Debian's current packages with Podman 4.9.3.

- On 2026-12-22, the floor moved to 156.0.8078.159-1~deb12u1. The build
  installed that release of Chromium and ChromeDriver in 38 seconds and
  passed its checks. On the machine's own network, with no capability and
  `no_new_privs`, it was ready in 2 seconds, as `flaresolverr`. A plain page
  served on loopback came back whole in 1.1 seconds, `Challenge not
  detected!`. A page under a self-signed certificate came back as Chromium's
  `ERR_CERT_AUTHORITY_INVALID` page in 1.2 seconds, and its server served no
  request.
- On 2026-11-16, upstream's image and this one side by side: upstream's loaded
  a page under a forged certificate, and this one answered it with Chromium's
  `ERR_CERT_AUTHORITY_INVALID`. Trivy found 2 CRITICAL and 7 HIGH with fixes,
  against upstream's 39 and 2,030, none of them reached here.
- On 2026-12-06, on Chromium and ChromeDriver 156.0.8078.129, with the
  stack's flags on a network with no route out: ready in a second, as
  `flaresolverr` with no capability. A plain page loaded in 0.9 seconds and a
  trusted one in 1.1, and a forged certificate was refused with
  `ERR_CERT_AUTHORITY_INVALID` in 8.2, its page never served. Solving took 141
  tasks at most. Run beside another test on the same machine, one request for
  the forged page outran its 30-second limit and was answered 500, with no
  page.
- On 2026-12-12, the floor moved to 156.0.8078.149-1~deb12u1, taken before
  the three days the estate waits. The build installed that release of
  Chromium and ChromeDriver and passed its checks. On the machine's own
  network, FlareSolverr 3.5.2 found Chromium 156 at `/usr/bin/chromium` and
  solved a plain page served on loopback, 200 with `Challenge not
  detected!`.

Not run: in gluetun's namespace, or against a Cloudflare challenge through the
tunnel.

### Decluttarr, Bookshelf, Janitorr and Jellystat (2026-11-30)

Each from its registry, on a test host's Docker with the stack's flags and
the fixture's renders.

- Decluttarr v2.2.0, read-only as `PUID`, wrote its log into the bound
  `logs` and reached for the instances its rendered `config.yaml` names.
- Bookshelf was healthy in 4 seconds, the app as `PUID` with no capability,
  its API 200 with the key and 401 without.
- Janitorr v1.8.0, on its rendered `application.yml` over `/workspace`,
  served on the file's port, 8978, and called exactly the clients the file
  enables. With stand-ins answering them it was healthy in 4 seconds, as
  `PUID` with no capability.
- Jellystat 1.1.12, without `NET_RAW`, from empty in PostgreSQL 19.0 beside
  18.7 on 2026-12-07, each as `PUID` with every capability dropped: the same
  19 tables and 103 migrations under both. Each Postgres logged one error,
  `database "jfstat" already exists`, from Jellystat's own create at start.
- On 2026-12-08, Postgres 19.0's rebuild (`sha256:5486f5ec5895` in
  `sha256:cac45fb483ca`'s place) opened data the build before it made, as
  `PUID` with no capability: a table of 20,000 rows, each name with a
  non-ASCII letter, and its index read back whole, the index's check with
  `amcheck` clean and no collation warning. On 2026-12-11 the tag's index
  moved to `sha256:5ff02674c0b2` for a riscv64 rebuild alone, and its amd64
  image is the same files, layers and creation time.
- On 2026-12-09, Jellystat's Postgres through `start.sh`, as `PUID` with no
  capability and `PG_MEMORY_PERCENT` 8, under Podman 4.9.3 on a 16 GB
  machine: it logged `16087 MiB, 8% planned for: shared_buffers 321MB,
  effective_cache_size 964MB, maintenance_work_mem 80MB, work_mem 9MB`,
  Postgres reported them with `jit` off, and it stopped cleanly. The
  script's refusals and measurements are the gateway's
  (gateway/docs/records.md, PostgreSQL 19 on the Pi).

Not run: Decluttarr acting on a download, Janitorr deleting anything, or
Postgres under a memory limit.

### qui (2026-12-23)

- The published v1.40.0, on 2026-12-23, read against v1.39.0 and taken
  before the three days the estate waits. Its 55 commits fix and rework its
  automations, cross-seeding, proxy, qBittorrent client and pages, and add no
  migration. The files cited here are unchanged. Run as below, it applied 153
  migrations to an empty `/config` and `/health` answered 200 in a second.
  Over v1.39.0's `/config` it applied none and answered 200 at once, and a
  `Host` outside `QUI__ALLOWED_HOSTS` was answered 400.
- The published v1.39.0, on 2026-12-18, taken before the three days the
  estate waits, as below: it applied 153 migrations to an empty `/config`
  and `/health` answered 200. Over v1.38.0's `/config`, made by it with
  150, it saved a copy of the database, applied the 3 new ones and
  answered `/health` with 200, logging no error.
- The published v1.38.0, on 2026-12-12, taken before the three days the
  estate waits: on Podman 4.9.3 with the stack's command, the repository's
  `config.toml` read-only and its environment, as 1000:1000, read-only and
  with no capability, it applied 150 migrations to an empty `/config` and
  `/health` answered 200. Signed in, every Problem report route answered
  404 and a `PUT` to their switch 403, while `/api/application/info` read
  `problemReports` true and no experimental feature, the switch's default.
  `make validate` failed `QUI__EXPERIMENTAL_FEATURES` and `config.toml`'s
  `experimentalFeatures` each naming `problemReports`.
- The published v1.37.0, on 2026-11-30: healthy in 2 seconds by the stack's
  check, its time Sydney's. A Host outside `QUI__ALLOWED_HOSTS` was answered
  400, and `create-user`, as `qui-account.sh` runs it, made the account.
- From an empty qui, `--check` failed its instance as missing, and the
  converge made it by qBittorrent's API key with Local file access and
  set the orphan scan to 1440 minutes with Auto-cleanup off. Six faults
  planted were each reported and put back, and a wrong `QUI_PASSWORD` left
  qui alone with a note.
- Its sign-in through the gateway's pinned Authentik: the administrator,
  signed in by passkey, came back with a code, and qui opened a session by
  OIDC. The member was given no code.
- The gateway's failover at `qbit.${DOMAIN}` served qui's page while qui
  ran, qBittorrent's 3 seconds after it stopped and qui's again 5 seconds
  after it started.
- On 2026-10-30, `host-prep.sh` wrote its session secret as a file, root's,
  group 2000 and 0440, and removed it with the profile off. An orphan scan
  listed and deleted two strays and nothing within its grace period.

Not run: qui reaching Authentik through this VM's firewall, or its sign-in
through the gateway's TLS in a real browser (docs/gaps.md, item 44).

### autobrr v1.94.0 (2026-12-22)

On 2026-12-22, the published v1.94.0, built that day and taken before the
three days the estate waits, on Podman 4.9.3 as 1000:1000 with no capability
and the stack's environment. From empty, `autobrrctl create-user` made the
account. A second run failed with "only 1 user account is supported", which
`autobrr-account.sh` takes as done. autobrr then answered
`/api/healthz/liveness` with 200 within 2 seconds and `/api/auth/onboard`
with 503, "user already registered". Over v1.93.0's `/config`, made by it
with its account, it applied its one new migration, for one IRC network's
settings. It then answered the same and logged no error. v1.94.0 checks for
an account within the insert that makes one (`internal/database/user.go`),
so two onboardings at once no longer make two.

On 2026-12-18, the published v1.93.0, built on 2026-12-16 and taken before
the three days the estate waits, on Podman 4.9.3 as 1000:1000 with no
capability and the stack's environment. From empty, it applied its base
schema and answered `/api/healthz/liveness` with 200 within 4 seconds. Over
v1.92.0's `/config`, made by it, it applied the migrations it found and
answered 200 the same, logging no error.

On 2026-12-04, v1.92.0 over v1.91.1's `/config`, its schema found up to
date, a key made on v1.91.1 with the three scopes read the filters, the
indexers and the feeds, 200 each. It was refused a filter written and
`/api/keys`, 403. Without a key autobrr answered 403, and with a wrong one
401. On 2026-11-19, a key made before v1.91.0 read the filters and was
refused the indexers and the feeds, 403, which is why such a key wants
replacing.

Not run: against its trackers.

### autobrr's account and key (2026-12-04)

autobrr v1.92.0 on its pinned image, on Podman 4.9.3 in a test container.

- `autobrrctl create-user` on a one-off with no network, as `PUID`, the
  password on its standard input, made the account on an empty `/config`:
  exit 0, with `config.toml` and `autobrr.db` written. autobrr then answered
  `GET /api/auth/onboard` 503, "user already registered". A second
  `create-user` failed, "only 1 user account is supported at the moment",
  which the script takes as done.
- `--key` with the key empty made `estate` with the four scopes, and a
  second run accepted it. A key autobrr did not know, with a wrong password,
  gave a note and exit 0.
- A key made by hand with the three older scopes was replaced by a new
  `estate`, the older `estate` was deleted, and the one made by hand was
  noted as still working.
- `/api/release/stats` and `/api/release/indexers`, which Homarr's widget
  reads, answered the four-scope key 200 and a three-scope key 403. The
  filters, indexers and feeds answered both 200, and `/api/config` and
  `/api/keys` refused both, 403.

Not run: the script's own one-off through `../tools/stack.sh`, its stop of
a running autobrr first, or this VM.

### SABnzbd, slskd and soularr (2026-12-24)

On 2026-12-24, SABnzbd 5.2.0's build ls289, under Podman 4.9.3 with no network
and the stack's capabilities. It moves Alpine's apk-tools to 3.0.13 and
BusyBox to r35 alone. It started from an empty `/config`, and its page
answered with a redirect, 302.

On 2026-12-22, soularr v1.2.4, read against v1.2.3. Its image is built on
Alpine, 3.25.1 with Python 3.11.18, in Debian's place. A request to slskd now
gives up after 60 seconds, and soularr no longer clears every finished
download from slskd's list, which its README leaves to slskd's own retention:
`slskd.yml` now clears each a day after it ends, and `make validate` fails a
state kept for ever or `retention.files` set. Under Podman 4.9.3, as `PUID`
on its read-only root with no capability, the stack's command and the
rendered `config.ini`, it read Lidarr's wanted list and queue from stand-ins
with the rendered key, found nothing wanted and waited for its next round,
its state written as `PUID`.

On 2026-12-15, SABnzbd 5.2.0, read against 5.1.3 and taken before the three
days the estate waits for a release. Its web server moves from CherryPy to
Starlette, and it believes `X-Forwarded-For` only from the addresses in
`xff_trusted_hosts`, or from every private address while the list is empty.
It gives a script no arguments, refuses a download folder inside its program
folder and drops five fields from its history, none of which the estate's
scripts set or read. The functions cited here are unchanged. Under Podman
4.9.3, from the `sabnzbd.ini` `seed.sh` writes:

- It listened on 8085, gave its version without the key and passed its
  health check. An anonymous queue was refused, the key opened it and its
  page sent a request to `/login`.
- With the list empty, a header from Podman's gateway naming a LAN client was
  believed, and one naming a public address was refused 403, as at 5.1.3.
  With the gateway's address listed alone the same held. With another address
  listed, every request carrying the header was refused, and its log named
  the peer as not in `xff_trusted_hosts`.
- Its API answered a change to the list with the list unchanged, and SABnzbd
  kept the seeded line as written, beside `verify_xff_header = 1`.
- `seed.sh`'s SABnzbd part, run alone on test files, seeded the line, noted
  an empty or wider list without failing, failed a wrong port and converged
  all three.

On 2026-12-01, in Docker in the sandbox, each on its pin, the namespace's
members joined to a stand-in for gluetun's, with the stack's capabilities,
users and read-only roots.

- The seed step wrote `sabnzbd.ini` before SABnzbd's first start, and it
  came up on 8085. config-render rendered slskd's, soularr's and
  Decluttarr's files at 0600.
- From empty, the converge set SABnzbd's settings and five categories. It
  made a SABnzbd client in Sonarr, Radarr, Lidarr and Prowlarr, each tested
  by its app as it saved. SABnzbd made its default categories as it first
  listed them, over the two just made, so the converge now lists them first.
- Against a stand-in news server over TLS, the server saved and its test
  passed. Eight faults planted through the APIs were each reported and put
  back, and the `usenet` profile turned off removed the four clients.
- A stand-in Newznab indexer, declared with `usenet: true`, was tested,
  saved and synced to the three \*arrs, and a release grabbed from
  Prowlarr's search reached SABnzbd in `manual`.
- slskd took soularr's key from soularr's address and refused it from
  Homarr's and with a forged `X-Forwarded-For`, `X-Real-IP` or `Forwarded`.
  A share and remote configuration planted in its rendered file were
  reported.
- soularr, as `PUID` on its read-only root, read Lidarr's wanted list with
  the rendered key. Nothing answered on 8265.
- `make validate` failed each of 14 faults planted in the files.

Not run: Soulseek's sign-in or a search, an album through soularr into
Lidarr, a real Usenet provider or indexer and Homarr's SABnzbd integration
(docs/gaps.md, items 50 and 51).

### Aurral (2026-12-23)

3.5.2, on 2026-12-23 and taken before the three days the estate waits, read
against 3.4.1. Its covers now come through caa.aurral.org, a cache its
author runs in front of the Cover Art Archive, before coverartarchive.org
itself, for the server and the browser alike. Its trending lists, previews
and shares no longer ask Deezer. Its new limits allow 5000 requests a
quarter hour to an address, given back once signed in, and 5000 to an
account, and the Subsonic API now counts each account's requests after
signing it in. Its Subsonic sign-in keeps the one call the estate's patch
guards, and its onboarding, folder browser, reading of a client's address,
entrypoint and share tunnel are 3.4.1's, and upstream's image moves
cloudflared to 2026.12.2 at the same path. Built from images/aurral under
Podman 4.9.3 with no network, it removed cloudflared, applied its patch to
`api-BDvGx2BM.mjs` and parsed every module. Run as 1000:1000 on a read-only
root with no capability: Node v26.15.1, no cloudflared on `PATH`, and
`/api/health/live` answered 200 in 3 seconds. Where onboarding stands read
`absent`, `open` and `done` in turn. The onboarding request `aurral.sh
--onboard` makes answered 200, after which none was required, a second was
refused 401 and the password signed in. Ten wrong Subsonic passwords were
answered with error 40 and the next two with 429. A preflight from
music.aurral.org was given no CORS header and one from its own origin was.
It logged no error or warning. The converge was not run again.

3.4.1, on 2026-12-19 and taken before the three days the estate waits.
Its one change from 3.4.0 moves upstream's image to Node 26.15.1, for a
fix to `JSON.parse` (CVE-2026-143945). Its application, its lock file and
every file cited here are 3.4.0's. Built from images/aurral under Podman
4.9.3 with no network, it removed cloudflared, applied its patch once and
parsed every module. Run as 1000:1000 on a read-only root with no
capability: Node v26.15.1, no cloudflared on `PATH`, and
`/api/health/live` answered 200 in 3 seconds. The onboarding request
`aurral.sh --onboard` makes answered 200, after which no onboarding was
required, a second was refused 401 and the password signed in.
`onboardingComplete` read `true` from its database as the script reads it.
Ten wrong Subsonic passwords were answered with error 40 and the next two
with 429. It logged no error or warning. The converge below was not run
again.

3.4.0, on 2026-12-12, built the same way, its patch applied to
`api-KwhZsbx9.mjs`. Its settings, plugin and health routes and the plugin
API's version are as 3.3.0's.

3.3.0, on 2026-12-08, under Podman in the sandbox: Aurral's image built
from images/aurral and run as the stack runs it, as `PUID` on a read-only
root with `/tmp` a tmpfs, no capability, and its plugin and Lidarr's root
read-only. Beside it on a network of their own, each on its pin, ran
qBittorrent, Prowlarr, Lidarr, SABnzbd, slskd and Jellyfin, with a
stand-in name server for the stack's names.

- The build removed cloudflared, and failed as it should with the program
  moved within upstream's image and with a second copy on `PATH`. Aurral
  marked its share tunnel unavailable and ran on.

- Where onboarding stands read `absent`, `open` and `done` in turn from
  Aurral's live database, its write-ahead log in use. `aurral.sh --onboard`
  completed the onboarding on a one-off that published nothing, as
  `AURRAL_ADMIN_USER`, and a second run changed nothing. Aurral then said no
  onboarding was required, refused `/api/onboarding/complete` and signed the
  account in by password.

- From empty, the converge gave Aurral qBittorrent with its login and the
  category `aurral`, Prowlarr, SABnzbd and slskd, and each test passed
  through Aurral, qBittorrent's login with its CSRF check among them. A
  second run changed nothing, as Aurral answers its administrator with each
  secret as stored. Drift planted in Aurral's settings, and each profile
  turned off and on again, were converged back, and `--check` named each
  without changing it.

- slskd 0.26.2 refused a readwrite key 403 at `/api/v0/options`, and
  Aurral's test said the download folder was denied, which `make aurral`
  failed with its remedy. Once slskd had reloaded the file with the
  administrator's role, the test passed. That key read the options with
  every secret masked, and slskd's YAML and debug views answered 401. slskd
  not logged in to Soulseek was a note.

- The Lidarr plugin loaded from its read-only mount, and its test passed
  once Lidarr had a root folder. Unmounted, it failed `make aurral` by name.

- A preflight from music.aurral.org was refused and one from Aurral's own
  origin allowed. The folder browser refused a path outside `/data`. With
  Authentik unreachable, Aurral stayed up and its password sign-in worked.

- A finished download on another mount, as `/data/torrents/aurral` is to the
  library, moved by copy and delete. The healthcheck passed, and writes to
  the read-only mounts were refused.

- The `jellyfin` step added `/data/media/aurral` to the library holding
  `/data/media/music`, and a second run changed nothing. With no such
  library it said so and added nothing, and with the profile off it did
  nothing.

- `make validate` failed each of five faults planted in the files: slskd's
  key for Aurral readwrite, and Aurral's service with another origin,
  Lidarr's root writable, all of `/data` mounted or its plugin writable.

- Three fixes after review. `aurral.sh --onboard` with the image missing,
  then with `CONFIG_ROOT/aurral` missing, stopped with the message to run
  `make reload`. The converge, against a stand-in for Aurral's API with
  qBittorrent's login empty, failed qBittorrent once and no longer asked
  Aurral to test it. The `env` step, on a `.env` with `SSO_SEED` and no
  Aurral keys, set `AURRAL_SSO_CLIENT_ID` to `aurral` beside the secret it
  derived. Before the fix it left the secret alone, which `make validate`
  refuses without its ID.

- Its trusted proxy. Aurral's own `clientAddress` middleware, run in its
  image over requests from the Pi and from a neighbour's address, each with a
  forged `X-Forwarded-For`, took the forged client from both with
  `TRUST_PROXY` unset. With it set to the Pi's address, it took the client
  from the Pi's requests, IPv4-mapped as Node gives them, and the peer itself
  from the neighbour's, and trusted only the Pi's `X-Forwarded-Proto`. `make
  validate` failed `TRUST_PROXY` dropped and `AUTH_PROXY_HEADER` added.

Not run: an album fetched through any client into Aurral's library, a
Soulseek login and Aurral's discovery against the internet's music data
(docs/gaps.md, item 56). The sign-in through Authentik has its own entry
below. Aurral's import of Jellyfin's play history needs Jellyfin's Playback
Reporting plugin, which this VM does not install (docs/decisions.md).

### Aurral's sign-in through Authentik (2026-12-09)

Under Podman on the test host, not in a box: Authentik 2026.11.0 with the
gateway's blueprints, its Postgres, and the gateway's rendered routes on
Traefik 3.8.1 over TLS under the run's CA. Aurral 3.3.0, built from
images/aurral, ran under its stack's flags, as `PUID` on a read-only root
with every capability dropped, and trusted the run's CA through
`NODE_EXTRA_CA_CERTS`. Departures from a host:

- CrowdSec's plugin was left out, its middleware a pass-through.
- Authentik's router, which its labels give, was written as a file.
- Aurral sat on the gateway's edge network in place of the VM's networks.
- The pids limit was dropped, and so was `nocopy`, which the test host's
  runc refuses.
- The blueprints were applied by Authentik's worker alone, without
  `authentik-blueprints.sh`. The sign-in page's heading read upstream's, as
  the gateway's failure modes describe until `make reload`.

What it showed:

- `tools/sso-secret.py vm` derived Aurral's secret from the copied seed
  alone, equal to the gateway's `AURRAL_OIDC_CLIENT_SECRET`.
- Through the gateway, Authentik's discovery document named the client's
  application as the issuer and `OIDC_LOGOUT_URL` as its end-session
  endpoint.
- In Chromium, quinn, a member of `jellyfin-users`, pressed "Sign in with
  SSO". Authentik asked for a password and TOTP code, then offered a
  passkey, which was put off. Aurral opened at Discover. Its database held
  quinn as a user whose role came from OpenID, linked to the issuer by
  subject.
- sam, a member of `gateway-admins`, came back an administrator, the role
  from OpenID. olly, in no group, met Authentik's "Permission denied", and
  Aurral made no account.
- Signing out ended Aurral's session and opened Authentik's page, "You've
  logged out of Aurral.", offering to log out of PurpleCoral. Left there,
  the next "Sign in with SSO" passed Authentik unasked. After "Log out of
  PurpleCoral", it asked for the username again.
- Given a secret other than the gateway's, as a VM with another seed would
  hold, Aurral's code exchange met `invalid_client`. Aurral said sign-in had
  failed and made no session. With the secret restored, quinn signed in.
- With OpenID on, the local administrator signed in by password through the
  gateway.
- The gateway's `make validate` failed Aurral's sign-out page emptied, and
  pointed at Homarr's client.

Not run: any of it on the VM, through CrowdSec's plugin or the VM's
firewall, and a sign-in by passkey.

### Aurral's limit on Subsonic guesses (2026-12-12)

At 3.4.0, which reshaped the call the patch looks for and added OpenSubsonic
API keys, answered error 44 when wrong. images/aurral built under Podman
4.9.3 on the test host, and its patch reported `api-KwhZsbx9.mjs` as the
file it changed. Each image ran with `/config` empty on a tmpfs, its
onboarding completed by the same request `aurral.sh --onboard` makes, and
`TRUST_PROXY` set to the loopback address, from which a probe in the
container named each client in `X-Forwarded-For` and called
`/rest/ping.view` as a player does.

- Upstream's image answered the eleventh of each kind of wrong credential
  below from one address as it answered the first ten, and signed the
  right password in.
- The built image answered ten wrong passwords with 200 and error 40, and
  the eleventh with 429 and a `Retry-After` of 900 seconds. The right
  password from that address was then refused 429 too, and was signed in
  from another address.
- Wrong API keys, error 44, wrong tokens, error 41, a name with no account
  and a password Aurral cannot decode each counted, and the eleventh of
  each was refused. Fifteen calls missing `u`, error 10, counted nothing,
  and the right password from that address was signed in after them.
- Ten wrong passwords from `2001:db8:0:a::1` refused the next from
  `2001:db8:0:b::9`, in the same /56, and not one from `2001:db8:1::9`.
- The patch failed, naming why, on a copy of Aurral's server with the call
  in 3.3.0's shape, with the function's error for tokens renamed, with the
  API key's error renumbered, and on its own output run a second time. The
  patch before this change failed on 3.4.0's server, finding no call.
- Not run: under Podman 5.4.2, the VM, or a player's whole session through
  the gateway.

### Audiobookshelf (2026-12-23)

3.0.1, on 2026-12-23, read against 3.0.0 and taken before the three days the
estate waits. Its client, v1.1.0, says when it cannot rewrite its build and
turns Next's disk caches off when it cannot write them, and batch scans and
quick matches now check the library's access. Upstream's image now applies
the base path `/audiobookshelf` as it builds, keeping its snapshot of the
placeholder's files. The image built here from images/audiobookshelf with no
network rewrote that build for the root from the snapshot, and the second
rewrite, as every start makes, wrote nothing. Run as below on
`media_direct`'s layout, it answered `/healthcheck` in 2 seconds, served
from `/`, sent its home to `/login` and served a sign-in page naming neither
`/audiobookshelf` nor the placeholder. Node v24.24.0.

- Whether the database held a root account read `open`, then `done`.
  `audiobookshelf.sh --init`'s request made the account `admin`, a second
  found it done, and `/init` posted again was refused 500.
- From empty, the script's `--check` failed for want of a library. The
  converge made Books on `/data/media/books` and scanned it, and a second run
  and `--check` found everything as given. The API listed a made-up book, a
  second of silence made by the image's own ffmpeg, and nothing was written in
  the books folder.
- With a made-up client secret, `--check` named each OpenID setting that
  differed. The converge set them, and its test of the Authentik button found
  it led to Authentik with a return to
  `https://audiobooks.<domain>/auth/openid/callback`. `--check` then passed.
- It ran as 1000:1000 with no capability and `NoNewPrivs` 1, its root and its
  client's build refused a write, and no line of its log held the password or
  the secret.

3.0.0, on 2026-12-22, under Podman 4.9.3 in the sandbox: the image built
from images/audiobookshelf with no network and run as the stack runs it. It
ran as 1000:1000 on a read-only root with no capability, with `/tmp` and the
client's cache on tmpfs, on a network laid out as `media_direct` at
`172.30.1.98`. A made-up book sat under a books folder mounted read-only.
Node v24.24.0.

- Upstream's image on the same read-only root stopped at start, its rewrite
  of the client refused. On a writable root it served its client under
  `/audiobookshelf`, and the smoke test's block failed it three times: no
  account, its home leading to `/audiobookshelf/login` and the converge's
  check. The image built here passed all three.

- Whether the database holds a root account read `absent`, then `done`.
  `audiobookshelf.sh --init` made the account `admin` on a one-off that
  published nothing and left no container behind, and a second run changed
  nothing. `/init` posted again was refused 500. In a scratch copy, an empty
  password made a root account that signed in with none, which is why
  `make validate` requires the password.

- From empty, `--check` failed for want of a library. The converge made
  Books on `/data/media/books` and scanned it. The API then listed the
  made-up book, and nothing was written in the books folder. A second run,
  and `--check`, found everything as given.

- With a made-up client secret, `--check` named each OpenID setting that
  differed. The converge set them. The Authentik button then led to
  Authentik's authorize address with the client's ID, PKCE and a return to
  `https://audiobooks.<domain>/auth/openid/callback`, and the phone apps'
  request led there with a return to `/auth/openid/mobile-redirect`. A
  changed secret was set with OpenID turned off and on, as Audiobookshelf's
  log showed, and an emptied one turned OpenID off and cleared it, `/status`
  then naming the form alone.

- Drift planted: `storeCoverWithItem` turned on failed `--check` and was
  converged back. A mobile return Audiobookshelf refuses, in a scratch copy
  of the script, failed as a value it kept. A wrong password failed with
  its remedy. A new server with no account failed `--check`, which made
  none. With the profile off the script printed nothing.

- Traefik v3.8.3 with the gateway's rendered media routes in front of it,
  Audiobookshelf still without an account: `POST /init` in nine spellings,
  case, slashes, dot segments and a query among them, was answered 418 by
  `audiobookshelf-refused`, and the account was still not made. A request
  with `token` in its query went to `audiobookshelf-token` and was not
  logged, an empty one included. `TOKEN`, `tokenx` and other keys went to
  `audiobookshelf`, were logged and were refused 401.

- `make validate` failed each of 16 faults planted one at a time: in
  `.env`, an account named `sso-` in two cases, a short password, none, a
  client ID other than `audiobookshelf` and a quoted secret. In the service,
  the books writable, `ALLOW_CORS` set, `ROUTER_BASE_PATH` set, the root
  writable, `media_apps` joined, no user, the music folder mounted, another
  `PORT`, another address and another tag.

Not run: a sign-in completed through Authentik, in the browser or the phone
apps, a book Bookshelf filed reaching Audiobookshelf through its watcher, a
book streamed to a player and the timers' `make smoke` on the VM
(docs/gaps.md, item 61).

### Every service's tasks (2026-11-16)

Each image started with the least it needs and its tasks, threads included,
read six to eight times over about half a minute: at rest they were
Dispatcharr 65, Tdarr 56, Jellyfin 29, Sonarr 25, Seerr 22, qBittorrent and
Homarr 20 and FlareSolverr 7. FlareSolverr reached 128 while it loaded a
page. Hence a limit of 2048 on every service. `validate.sh` failed the limit
taken out of a stack file's `x-hardening`, and `host-health.sh` named a
container at 9 tasks of its 10.

Not run: under a transcode, a scan or an import.

### Capabilities at each root start (2026-12-19)

Each pinned image under Podman 4.9.3 with `ALL` dropped and the set its
stack now adds, beside a run with the engine's set:

- Jellystat 1.1.12 with none answered, made its 19 tables in a Postgres
  beside it and restarted.
- Profilarr v1.1.5 with `CHOWN`, `DAC_OVERRIDE`, `SETGID` and `SETUID`
  answered, gave `PUID` a root-owned file in a folder of `PUID`'s at mode
  700 and restarted, as with `DAC_READ_SEARCH` in its place. Without either
  its `chown -R` stopped at that folder.
- Dispatcharr 0.34.1 in modular mode, with its Postgres and Valkey, with
  `CHOWN`, `DAC_OVERRIDE`, `KILL`, `SETGID` and `SETUID` answered, ran its
  189 migrations, stopped in 3 seconds and restarted. Without `KILL` a stop
  took 10. With `DAC_READ_SEARCH` for `DAC_OVERRIDE` it could not write its
  key into `/data`. Without `FOWNER`, which linuxserver's images keep,
  nothing changed.
- Tdarr 3.14.00, upstream's image, with the same five answered, ran its
  server and node as `abc`, stopped in 3 seconds and restarted. Without
  `FOWNER` nothing changed either.
- Under either set Tdarr's node was refused by its server after a restart,
  with the seeded key alone and no firstrun step.
- The drill's `pg_restore` parse, on Postgres 19.0's image with every
  capability dropped, read a custom-format dump that root owns at mode 600
  through its read-only mount, and returned 3 for one cut to 300 bytes.
- gluetun v3.41.3 as a custom provider's WireGuard client of a wg-easy
  beside it, on wireguard-go, as this kernel has no WireGuard, its health
  checks aimed at wg-easy, with a member in its namespace. With
  `NET_ADMIN` and `NET_BIND_SERVICE`, its server list in a folder root
  owns at mode 700, `/tmp/gluetun` the stack's tmpfs and `PUID` and `PGID`
  0, it passed its health check, served DNS on 53, applied
  `post-rules.txt` and its OUTPUT policy of DROP, and wrote `servers.json`.
  The member reached wg-easy through the tunnel and answered on a
  published port. A restart did the same. Its three ERROR lines were the
  engine's set's, each for want of the internet at a stop.
- Without `NET_BIND_SERVICE` gluetun's DNS could not bind 53. With its
  folder `PUID`'s at mode 750 it stopped at once, unable to read
  `servers.json`. Without a DAC capability it could not open
  `/tmp/gluetun/ip`, in the folder it makes at mode 644, and with
  `DAC_OVERRIDE` but not `CHOWN` it could not give that file to its
  default `PUID`, 1000.
- Not run: anything on the VM, the stack's members in gluetun's namespace
  or beside Dispatcharr's Celery container, or gluetun on the kernel's
  WireGuard or through Mullvad. Nor a recording, a transcode, the card or
  Profilarr's pull of its database.

## The download side

### Declared and converged (2026-11-30)

On a test host's Docker, the pinned qBittorrent, Prowlarr, Sonarr, Radarr,
Lidarr and Bookshelf ran with FlareSolverr's upstream image in one holder's
network namespace, as gluetun holds them. They had one `/data` and the
internet through the test host's proxy.

- With Forms required and no account, each app sent a browser to its login
  and refused a sign-in with any name. Each took a login through
  `config/host` with its API key.
- Faults planted through each app's API as a hand in its UI would make them
  were each reported and put back. A login changed in Lidarr and an indexer
  made in Prowlarr's UI were noted and left alone.
- An indexer dropped from the file was removed from Prowlarr and every
  \*arr.
- Radarr searched Night of the Living Dead, 1968, through the Internet
  Archive and grabbed a 1080p release, which qBittorrent held in `movies`.
- `downloads.sh --expected` refused twelve faults planted in the file, each
  named.

Not run: on this VM, through gluetun's tunnel or against a private tracker,
nor a download completing and being imported (docs/gaps.md, item 49).

### The Internet Archive's quality, and Jellyfin and Seerr wired (2026-11-30)

The same holder, with Jellyfin and Seerr beside it.

- The archive lists each item's formats and no resolution. Each \*arr's own
  parser read the words the definition adds. Radarr and Sonarr read WEBRip
  with a title's resolution, and Lidarr read FLAC, ALAC and MP3 bit rates.
  Bookshelf read EPUB, MOBI and PDF in brackets or after a year.
- Prowlarr read the definition from its read-only directory. Of Night of the
  Living Dead's 78 releases, 65 of them Unknown before, all but one now
  carried a quality and 57 were approved. A Trip to the Moon's trailer was
  refused for its word, and the film was grabbed and filed.
- After Jellyfin's wizard and Seerr's first sign-in, the converge connected
  Jellyfin to Sonarr, Radarr and Lidarr and gave Seerr Radarr and Sonarr
  with their root folders. It turned Seerr's local sign-in off. Eight faults
  planted were each reported and put back, and `--check` then passed 45
  checks.

Not run: an album searched through the definition, a book through
Bookshelf's own search and an import reaching Jellyfin.

### Indexers, no seeding and quality (2026-12-01)

The same holder, with Profilarr and Bazarr.

- Candidates were each made, tested and searched on Prowlarr 3.1.0, then
  removed: The Pirate Bay, Nyaa, LimeTorrents, YTS and Knaben passed. EZTV
  and 1337x answered "blocked by CloudFlare Protection", and Torrent
  Downloads and Uindex were refused.
- An \*arr refused a declared indexer whose feed gave nothing in its
  categories, "Query successful, but no results in the configured
  categories".
- Profilarr v1.1.5 cloned Dictionarry's database and checked out `stable`.
  In 8 seconds it gave Radarr 152 custom formats and the three profiles,
  which score Banned Groups at -999999.
- Bazarr 1.6.2 took the login, Sonarr and Radarr, an English profile and
  five providers from one converge.
- qBittorrent 5.3.1 kept the 19 excluded names as set, as 5.3.2 did on
  2026-12-25.
- Faults planted were each reported by `--check` and put back by the
  converge, and `--expected` refused twelve faults planted in the file and
  `.env`.
- Decluttarr v2.2.0 in test mode signed in to qBittorrent by its API key and
  to the four \*arrs, and ran its jobs on each with nothing to act on.

Not run: the indexers through Mullvad's addresses, Decluttarr acting on a
download, a torrent whose excluded file qBittorrent skipped, a subtitle
Bazarr fetched and Profilarr's daily sync firing on its own (docs/gaps.md,
item 49).

### With what lies outside not answering (2026-12-25)

`downloads.sh` against Prowlarr 3.2.1, Sonarr, Radarr, Lidarr, Bookshelf,
qBittorrent, SABnzbd, FlareSolverr, Profilarr, Bazarr, qui, slskd and Seerr
at their pins, and Jellyfin in one run, in one network namespace with no way
out. What lies outside was stood in for over TLS under a test authority: the
five indexers' sites, Prowlarr's definitions, the page its FlareSolverr proxy
is tested by, Dictionarry's database, a Newznab site, a news server and
Soulseek's server, each answering or failing as told.

- The script as it was before exited 1 with two sites on Cloudflare's page,
  the first time and the next, as did `--check`, and lacked both indexers.
  With one indexer's feed on 429 it exited 1 and said nothing of what any
  \*arr holds. With a site that hung, `--check` took 93 seconds and said that
  Prowlarr did not answer. With Prowlarr's definitions on a 503 it exited 0
  and said nothing.
- From nothing, with all of it answering, the converge took 2 minutes 24
  seconds and exited 0, with every indexer in every \*arr. The next set
  nothing, and `--check` passed 80 checks in 5.5 seconds, then 83 with
  Jellyfin and its key.
- From nothing, with none of it answering, the converge exited 3. It named
  Prowlarr's definitions of Nyaa, The Pirate Bay and LimeTorrents,
  Profilarr's database and Seerr's two servers, which wait for its profiles.
  Knaben and the Internet Archive, whose definitions Prowlarr holds without
  fetching any, were in place and switched on, as was all that asks nothing
  outside. `--check` failed for those six alone.
- With all of it answering after that, the next converge exited 0, the one
  after it set nothing and `--check` passed the same 80 checks.
- Seerr answered with the profiles it had read in an \*arr up to an hour
  before. With one renamed and named back, the script as it was failed on
  that answer, and this one passed.
- With sites that hung, that showed Cloudflare's page or its challenge and
  that answered 503, 429, nothing or garbage, in several mixes, the converge
  exited 0 with every indexer switched on in Prowlarr and every \*arr. It
  named each it asked and why, and `--check` exited 0 in 2 to 3 seconds. With
  every site on 503 from the start it took 38 seconds and pointed at the
  tunnel.
- Four sites held back were brought back and nothing was run. Prowlarr's hold
  ended within a minute, and by their own RSS syncs Bookshelf and Lidarr had
  asked all four after 8 minutes, Sonarr after 9 and Radarr after 23.
- An early version of the script made three indexers together. Radarr's copy
  of The Pirate Bay then held LimeTorrents' address and categories, and
  Prowlarr's log named nothing. Copies mixed up, deleted by hand or never
  taken failed `--check`, and the converge put each right past the \*arr's
  own test.
- A search through Prowlarr's feed of LimeTorrents, in Radarr's categories
  and in Lidarr's, gave the stand-in's film and album, which its latest list
  files under Other.
- Prowlarr's definitions on a 503, or their site dropping every packet: with
  each definition held, a note and an exit of 0, after 4 and 65 seconds. With
  none held and the packets dropped, 3 after 6 minutes 33 seconds.
- A Newznab site on 503 left its indexer switched off and exited 3, and one
  that refused the key exited 1. With the right key it exited 0.
- SABnzbd's news server full, closed, dropping packets, mute or answering
  garbage was a note. A refused login, an untrusted certificate, another
  host's certificate and no TLS each exited 1.
- Soulseek's server silent or out of reach was a note, and slskd went on
  asking it. An account it refused or signed in elsewhere failed, and slskd
  had stopped asking.

`../tests/media-downloads.sh` repeats most of these against stand-ins that
answer as the real programs did. The script as it was before fails all but
six of its cases.

Not run: on the VM, through gluetun's tunnel or against any real site from
Mullvad's addresses.

### Profilarr's worker (2026-12-25)

Profilarr v1.1.5 at its pin, with the stack's four capabilities, no network
and Dictionarry's `stable` branch as its database, asked from inside its
container.

- With the image's own sync worker, one connection that sent nothing made
  `GET /`, `HEAD /` and `GET /api/auth/setup` each time out after 8 seconds
  and the stack's health check fail. All of them passed once it had closed.
- With the stack's `GUNICORN_CMD_ARGS` and 20 such connections held open,
  each was answered within 0.02 seconds, with `Connection: close`, and the
  health check passed.
- 564 requests were sent one at a time, then by eight clients of which one
  wrote, then by four that wrote. The sync worker and the one thread
  answered them all. Four threads failed 2 of the 423 beside one writer and
  8 of the 72 from four, with "Job identifier (1) conflicts with an existing
  job" and with a custom format read or saved while another request rewrote
  it. The scheduler then held 45 of the 46 tasks.
- Nine files were reverted by nine requests at once, as the interface sends
  them. The sync worker took 55 seconds over them. The one thread had
  answered eight when the test's 60 seconds ran out, and failed none. Four
  threads failed two, refused by git's index lock.

Not run: on the VM, through Traefik or from a browser.

### The seeding check (2026-10-22)

Against qBittorrent 5.2.3 to 5.3.0 and autobrr v1.87.0 to v1.89.0, built
from their tags, with stand-ins for Prowlarr.

- A downloaded episode stopped in the second it finished, having uploaded
  nothing. Force-started, it seeded on and the check failed.
- Prowlarr's private indexers with no Seed Ratio, or 0, failed the check,
  and with 1.0 passed. Public torrents seeding on, by a ratio, a category or
  super seeding of their own, failed it, and private ones were noted.
- Across 79 crafted cases, autobrr's actions below their tracker's Seed
  Ratio or Seed Time, by their own limits or their category's, failed, and
  those at or above them passed. A public indexer was passed over, and
  failed once Prowlarr called it private.
- 5.3.0 moved the WebUI's settings to a `[WebUI]` section as it started.
  `seed.sh` writes that section, and `--check` and a converge then held.

Not run: a private tracker, or a download through the tunnel.

### Working hours and the queue (2026-12-25)

Against qBittorrent 5.3.2 on libtorrent 2.1.3, the pinned image, under
Podman 4.9.3: one container as its unit runs it, with the estate's settings,
and two peers on 5.3.1, one of them seeding a 64 MiB public torrent. The
scripts ran from a copy of this directory with the fixture's `.env` and `TZ`
at Australia/Sydney, on a Friday. Prowlarr and autobrr were stand-ins serving
their APIs from a file, so `downloads.sh --check` is judged here by
qBittorrent's lines alone.

- `downloads.sh` set the hours and the limits, and qBittorrent took its
  alternative limits at once. `--check` passed. Switched off by hand, they
  were noted, and the converge switched them back on.
- With the hours moved to begin a minute on, the converge set the limits
  off, and the scheduler had them on within 3 seconds of the hours'
  beginning.
- Started at 17:10 on that Friday in Asia/Tokyo, qBittorrent had the limits
  on. At 21:12 on the Thursday in Pago Pago and at 19:14 on the Friday in
  Sydney it had them off. The converge left each as it was and `--check`
  passed.
- An empty `QBITTORRENT_WORK_DOWN_LIMIT` was set as no limit, with the
  upload's kept.
- `downloads.sh --expected` refused unquoted times, a `from` after its
  `to`, an unknown day, a list of days, an unknown key, a limit of 2.5 and
  one of 2097152.
- Within the hours, the estate's container fetched the torrent at about
  2.6 MB/s, its limit being 2,560,000 bytes a second. It showed `queuedUP`
  as it completed and `stoppedUP` 1.5 seconds later, having uploaded
  nothing. The third peer, with the seeder stopped, stayed at 0% for 30
  seconds.
- With the share limit off, the queue alone held the torrent at `queuedUP`
  and the third peer at 0% for 30 seconds. Given three places for seeds, it
  went to `stalledUP`, seeding with no peer asking, within about a second,
  and `--check` failed the preferences. The converge paused it within about a
  second, and the share limit stopped it 10 seconds after the converge.
- Force-started, or with a ratio limit of its own, it failed `--check`.

On 2026-12-21, at 5.3.1 and not repeated since: against a Prowlarr with an
enabled private indexer and a Seed Ratio on a public and a semi-private one,
and an autobrr with a Ratio limit on one action and two actions for the
private tracker, `--check` failed all four. With `seeding: true`, it failed
the private indexer's missing Seed Ratio, the public one's ratio and the
private tracker's qBittorrent action, and noted the semi-private one and the
action outside qBittorrent. The converge then gave the queue its three
places back.

Not run: a whole working day, Sonarr importing a queued torrent, the VM's
own line or a private tracker.

## Backups and checks

### Backups, the drill and a restore (2026-10-09)

Copies of `backup.sh`, `restore.sh` and `lib.sh`, run as root on scratch
trees shaped like `CONFIG_ROOT`, with a stand-in for `docker`, on the test
host and in Debian 13's userland.

- A backup, a deleted marker in Sonarr and a restore brought the marker back
  with every container healthy, and the drill refused a corrupted database
  and a tampered archive.
- Taking tar's exit 1 as a copy, five runs of five beside a writer moving
  files in wrote an archive whose `MANIFEST` verified. A file root could not
  read still failed the run.
- Jellystat's Postgres stopped with `stats` on, `age` missing with a
  recipient set, a full `BACKUP_DEST`, a run stopped by SIGTERM and database
  names holding `#`, `?`, `%`, a newline or a trailing space each failed or
  were archived correctly, where each had once passed wrongly or left a
  `.partial`.
- The prune refuses a `BACKUP_KEEP` of 0 or empty and never counts tonight's
  archive among those to prune.
- The snapshot step, walked by descriptor, took another app's database
  through an exchanged link in none of 300 runs, where by name it had in 26
  of 60.
- The lock: a backup and a drill wait for each other, and a restore refuses
  beside either. What a run killed outright left behind is removed by the
  next, links as links.
- The drill reads every dump to its end, which refused a dump cut short at
  eight points and one with a byte changed.
- Restores of Dispatcharr's dump, loaded once uWSGI had started and in one
  transaction, restored eight of eight with every foreign key and index.

Not run: the timers under systemd around Podman, and a power cut.

### An unfinished restore and a failed push (2026-11-30)

- The step that writes the mark of an unfinished restore, as `restore.sh`
  holds it, run twice, kept both restores' lines. `backup.sh` with the mark
  in place said "A restore has not finished", exited 1 and made nothing in
  `BACKUP_DEST`.
- `alert.sh` against a stand-in for `ALERT_URL` said nothing on a push's
  first failure and alerted on its second. A drill's failure alerted at
  once.

Not run: a whole restore that fails part-way.

### The copy off the VM, against S3 (2026-12-02)

Against SeaweedFS 4.56's S3 gateway with versioning on, as the gateway's
docs/records.md records it, with rclone 1.60.1 and age 1.1.1 as Debian 13
ships them. This VM's push and `../tools/offbox-verify.sh` ran from the
tree.

- The scope docs/01-proxmox.md, section 4, gave had every upload refused.
  rclone 1.60.1 sends an ACL with each, `private` when none is set, which
  needs `s3:PutObjectAcl`, and reads each upload's head back by the version
  it returned, which needs `s3:GetObjectVersion`. The push now passes
  `--s3-acl bucket-owner-full-control`, and the page grants both,
  `s3:PutObjectAcl` for that ACL alone.
- Under that scope a 12 MB archive went in three parts of 5 MiB and the push
  exited 0, its probe's delete refused. A second run with nothing new probed
  again and the read-back passed. The copy, fetched with the key and
  decrypted, was the archive byte for byte.
- Under a key that could delete, `--force` pushed and then failed, exit 1.

Not run: on this VM, or against B2 or AWS itself.

### The timers and the alert (2026-10-09)

On Debian 13's systemd 257.13 as PID 1 in a container, with the real
`alert.sh`, `backup.sh` and `restore.sh` around docker-ce 29.9.0's own units
and a stand-in in place of `dockerd`.

- With Docker failing to start, each unit reads "did not start: its start
  job ended 'dependency'", naming the unit it waited on and its state. With
  Docker never reporting itself started, heal's job ended at 20 minutes and
  the backup's at 2 hours 15 minutes, each naming the wait.
- `alert.sh` hands `ALERT_URL` to curl on its standard input, so no
  process's arguments carry it, and fails any reply outside 2xx, naming the
  code and not the URL.
- `schedule.sh` installs each unit 0644 whatever the umask, and replaces a
  link in a unit's place.

Not run: the timers around Podman's units, which the personal and apps VMs'
records have run.

### Alpine 3.25.0 (2026-12-04)

On it and on 3.24.4, on Docker 29.9.2 with the stack's flags (the gateway's
docs/records.md, under Alpine 3.25.0, for what changed): `config-render`
wrote this VM's files byte for byte alike, modes and log included, with
every optional variable set and with none. Each probe `smoke.sh` runs,
`nc`, `wget`, `nslookup`, `timeout` and Valkey's `PING` through `nc`, alone
and several at once without a capability, gave the same status in the same
time on both.

Not run: the probe's HTTPS trace from Cloudflare, which the test host could
not reach directly.

### `check-tags.sh` (2026-10-23)

- With no option, and with `--min-age 0`, it printed what it printed before,
  byte for byte, on three trees.
- Against the live registries, `--min-age 3` and `--min-age 100000` put a
  release younger than the age as waiting, and each of the twelve JSON
  documents parsed.
- Against canned replies, an annotation on the index outweighed the config's
  date, and GitHub's `published_at` made Intro Skipper an update, waiting or
  unverified.
- Across tag shapes, Jellyfin's newer release in another shape was named,
  and a plugin built for a newer Jellyfin was passed over.

Not run: GHCR's dating against its real blob host and GitHub's API, both
refused here, and the Pi's timer and merge.

### `validate.sh` and `smoke.sh` made to fail (2026-10-10)

- Fifty-eight crafted cases, each a fresh copy of the tree with one change,
  all fail by their own line, where 55 passed before. Among them are 51 to
  the firewall's templates, five to Proxmox's file and two to the recipient.
  Three controls passed.
- Twenty-five mutations of the stacks, the firewall template, the renderer's
  variables and `.env` each made `validate.sh` fail, and deleting the VPN
  bridge's drop made the smoke test fail.
- The smoke test, run whole in a namespace of its own against stand-ins,
  failed a container Docker had restarted recently, a member taken out of
  gluetun's namespace, each of Dispatcharr's ports answering on
  `media_apps`, qBittorrent's local bypasses and `media_db` reaching the
  internet. No API key it sends appeared in any process's arguments.

Not run: on the VM.
