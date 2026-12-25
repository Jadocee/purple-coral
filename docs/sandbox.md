# The sandbox

A place to install a host of the estate, break it and put it back, without
the host. [tests/sandbox.sh](../tests/sandbox.sh) makes each host a box: a
container of root's Podman running Debian 13, with systemd as PID 1 and
Podman inside. A box holds the working tree as the host's checkout, and the
host's test values from [tests/fixtures/](../tests/fixtures/) as its `.env`.

The gateway's, the standby's and the media VM's stacks run under root's
Podman in their box. The apps, personal and Renovate VMs' run under their
account's, rootless, as on the hosts.

Run it as root, on a machine with Podman. A box is a privileged container,
as Podman inside one needs.

## Commands

`HOST` is `gateway`, `standby`, `media`, `apps`, `personal` or `renovate`.

| Command | What it does |
|---|---|
| `tests/sandbox.sh build [--ca FILE]` | Builds the box image, `localhost/estate-sandbox:trixie`, with every Debian package `tools/host-packages.txt` names, OpenSSH from the backports through the source and pin `tools/host-packages.sh --sources` writes, and age and age-keygen built at their pin by `tools/go/Containerfile` in `/usr/local/bin`. A box starts where a host stands after its packages step, and holds every host's packages, so a VM's box has the age-keygen that only the Pi keeps. Beside that it holds what testing needs and no host does: ShellCheck at the pin CI's workflow installs and e2fsprogs' `chattr`. The image it replaces goes, unless a box or a snapshot still runs it. `--ca` trusts FILE's certificate in the build, where a proxy on the way to Go's module proxy or PyPI signs its own |
| `tests/sandbox.sh up HOST [--isolated] [--images] [--env FILE]...` | Makes HOST's box and starts it, or starts it again. The account `estate` has sudo with no password. Each `--env` file's values are set over the box's `.env`, in order |
| `tests/sandbox.sh sync HOST` | Copies the working tree in again. A file gone from the tree is removed. The `.env`, and what the host's runs wrote, stay |
| `tests/sandbox.sh run HOST [--root] CMD...` | Runs CMD in the box's checkout, as `estate` or as root. `estate` gets the `PATH` OpenSSH's server gives an account but root on Debian, without `/usr/sbin`, as a command the Pi runs over SSH does |
| `tests/sandbox.sh shell HOST [--root]` | Opens a shell there |
| `tests/sandbox.sh pull HOST` | Pulls the images HOST's stacks run into this machine's store, for a box made with `--images`. It reads them from the box's `.env`, so the box must be up |
| `tests/sandbox.sh snapshot HOST NAME` | Keeps the box as it stands, with its volumes |
| `tests/sandbox.sh restore HOST NAME` | Puts the box back as that snapshot left it |
| `tests/sandbox.sh forget HOST NAME` | Drops that snapshot |
| `tests/sandbox.sh ls` | Lists the image, whether its files have changed since it was built, the boxes and the snapshots |
| `tests/sandbox.sh down HOST` | Stops the box, keeping everything |
| `tests/sandbox.sh rm HOST` | Removes the box and its volumes, keeping its snapshots |
| `tests/sandbox.sh check [--env FILE]... [--patch FILE]... [RUN...]` | Runs what CI runs, in a box of its own with CI's tools: `tests/shellcheck.sh`, `tools/estate.py check` and `tests/validate.sh --strict`. RUN names a run of `tests/validate.sh`, or `shellcheck` or `estate`, and only those run. `--env` and `--patch` plant a fault in the validate runs, as [below](#planting-a-fault) |
| `tests/sandbox.sh fresh HOST... [OPTION...]` | Installs each HOST from nothing in a new box, a line for each step, as [below](#installing-from-nothing) |
| `tests/sandbox.sh link HOST HOST` | Joins two boxes with a cable of their own, so that isolated boxes reach each other, until either stops |
| `tests/sandbox.sh serve HOST URL FILE` | Answers the box's `curl` for URL with FILE. `serve HOST --off` puts `curl` back |
| `tests/sandbox.sh offbox HOST` | Gives the box a remote that takes copies and refuses to delete them, and a key pair, and names both in its `.env`, until the box stops, as [below](#the-copy-off-the-box). `offbox HOST --off` puts the fixture's values back |

## A round of testing

```sh
sudo tests/sandbox.sh build
sudo tests/sandbox.sh up gateway --isolated --images
sudo tests/sandbox.sh pull gateway
sudo tests/sandbox.sh run gateway ./scripts/setup.sh
sudo tests/sandbox.sh snapshot gateway installed
# change the tree, then
sudo tests/sandbox.sh sync gateway
sudo tests/sandbox.sh run gateway make reload
# and when a step went wrong
sudo tests/sandbox.sh restore gateway installed
```

A box never sees the working tree itself. `sync` copies it in, so a run tests
what was synced. A box holds no real `.env` unless an `--env` file puts values
there, such as stand-ins for a provider's credentials kept outside the tree.
The values go in on standard input, never on a command line.

`run` passes its standard input to the command, so a step that asks reads its
answers from there: `printf 'keep\n' | sudo tests/sandbox.sh run renovate
./scripts/setup.sh --only firewall`. Give a run from a script an empty input,
`printf ''`, so that a question nobody answers ends it rather than waiting.

## Installing from nothing

`fresh` runs a host's install from nothing, one host after another:

```sh
sudo tests/sandbox.sh fresh media apps personal renovate standby gateway
```

For each host it removes the box, makes a new one, isolated unless `--lan` is
given, and runs these, each a step with a line of its own:

1. `make purge YES=1`, on a box no install has touched.
2. The setup steps packages, preflight, validate, host and firewall, or those
   `--steps` lists, comma separated.
3. Where the steps include host, a login over SSH as the box's account from
   the admin's computer on the stand-in LAN, through the host's firewall,
   `tools/host-baseline.sh --check` and
   `tools/host-packages.sh --check`, then `make purge YES=1`, the host step
   again and the baseline's check again.

Each box starts with its fixture's `.env`, which sets nearly every value. With
`--install` it has the one its install leaves it before the validate step, made
by `tests/install-env.sh`, so a step that stops over a value an install leaves
empty stops here first. A change to a setup step is run both ways:

```sh
sudo tests/sandbox.sh fresh apps personal
sudo tests/sandbox.sh fresh apps personal --install
```

A step run as `estate` gets the `PATH` the `run` row above gives it, so one
that finds a tool on root's `PATH` alone fails here as it would on a host.

The host step applies SSH's policy only once an account that can sudo holds a
key, and leaves passwords on otherwise. So `fresh` makes a key for the run and
sets it as `ADMIN_SSH_KEYS` in each box, under any `--env`, and the login uses
it. The two checks exit 0 whatever they find, so a FAIL line from either
fails its step, unless it names a setup step the run did not take, such as the
gateway's bouncer step.

Each step reads the answers it asks for and nothing else: `y` and `keep` for the
standby's firewall, and `keep` for the other hosts'. The gateway's asks to
proceed, then whether a new SSH login from another host still gets in. Once the
step has loaded its ruleset, `fresh` makes that login from the admin's computer,
and answers `y` and `keep` only if it got in. A question with no answer ends the
step rather than waiting. On a kernel without IPv6, the apps VM's host step
stops at its first check, so `fresh` skips it there, with the login and the
checks that judge it, and says why.

A step that fails shows the last lines of its output, and its box is kept to
look into. Otherwise the box goes, or stays with `--keep`. Each step's output
is in the directory `fresh` names, or the one `--logs` gives. It exits 1 if
any step failed. `--images` and `--env` make the box as `up` does.

## The copy off the box

`offbox` lets the push off the box and its read-back run end to end without
a provider. In the box, it mounts a tmpfs at `/srv/estate-sandbox-offbox` and
makes the host's directory there append-only with `chattr +a`, so files can be
written and read but not removed or renamed, by root included. It names that
directory in root's `rclone.conf` as the remote `offbox`. rclone writes and
reads there as through a key scoped as [backups.md](backups.md) §3 gives one,
and its delete is refused as that key's would be, so the push's probe passes.
It also makes a key pair with the box's age-keygen. The private half stays at
`/root/estate-sandbox-offbox.key` in the box, standing in for the operator's
machine. Then it sets `BACKUP_OFFBOX_REMOTE` and `BACKUP_AGE_RECIPIENT` in the
box's `.env`:

```sh
sudo tests/sandbox.sh offbox personal
sudo tests/sandbox.sh run personal make backup          # or a generation made by hand
sudo tests/sandbox.sh run personal make backup-push     # encrypted, copied, probed
sudo tests/sandbox.sh run personal make backup-verify   # every byte read back
sudo tests/sandbox.sh run personal --root sh -c \
  'rclone cat offbox:/srv/estate-sandbox-offbox/personal/<archive>.age |
   age -d -i /root/estate-sandbox-offbox.key | tar -tz | head'
```

A remote whose delete works fails the push, as it should. To see it fail, point
`BACKUP_OFFBOX_REMOTE` at a directory under `/srv` that is not append-only. The
tmpfs and its copies go when the box stops. The key pair and the remote stay,
unless a `restore` goes back to before them, so run `offbox` again after `up` or
`restore`. It mounts a fresh tmpfs and keeps a key pair it finds. Until then the
remote's directory is the box's own disk, which can delete, so a push in between
fails its probe. `offbox HOST --off` puts the fixture's values back, takes the
remote out of `rclone.conf` and removes the key.

## Rehearsing a VM's install

`fresh` stops short of the images. [tests/rehearse.sh](../tests/rehearse.sh)
goes on: the apps or the personal VM installed as `make proxmox-vm` installs it
from the Pi, with every image pulled, built and run.

```sh
sudo tests/rehearse.sh personal
sudo tests/rehearse.sh apps new disk install validate again
```

The box is the VM as its build leaves it. It has the VM's memory and
processors, an account whose sudo asks for a password, a blank data disk and
none of the packages that setup installs. The network namespace `lan` plays
the rest of the world
([tests/rehearse/lan.py](../tests/rehearse/lan.py)): the Pi's DNS, an Authentik
that signs in whoever is named, Proxmox's firewall around the VM, and a way out
to the internet that can refuse a host. `tests/rehearse.sh` with no argument
prints each part and each variable.

With no part named it installs, validates, sets up a second time and shows
what that changed, starts everything at once as a boot does, runs the restore
drill, signs in to each app as two people and turns the optional apps off and
on. The apps VM takes about 20 minutes and the personal VM about 45. Allow
12 GB of disk, or half that with `REHEARSAL_SQUEEZE=1`.

- `REHEARSAL_SLOW=1` gives the data disk a hard disk's pace, as the VM's has.
  A database's first start and the first health checks fail there first.
- `REHEARSAL_STOPPED=REV` installs REV first, as far as it gets, then this
  tree over it, as an operator's second run does.
- `REHEARSAL_PATCHES` plants a fault, or tries a fix the tree has not got.

A rehearsal's boxes are a set of their own, so they leave the sandbox's alone.
`tests/rehearse.sh HOST rm` removes the box and its disk.

## Planting a fault

A check is proved by making it fail on what it guards against.
`tests/validate.sh` plants the fault in its scratch copy, never in the tree:

- `--env FILE` sets FILE's `KEY=value` lines over each run's `.env`.
- `--patch FILE` applies FILE, a diff from the tree's root, to the copy.

`tests/sandbox.sh check` passes both on, with each file mounted into its box.

## The box

**Networks.** Without `--isolated`, a box sits on `estate-sb-lan`, a Podman
network on the fixtures' LAN, `192.168.0.0/24`, at its host's address. Boxes
reach each other as the hosts do, and the internet through this machine. Podman
refuses that network on a machine already on the subnet, so use `--isolated`
there. `ESTATE_SB=NAME` names another set of boxes, volumes and networks, so that
two checkouts can each have a box of one host, both isolated. An isolated box has no network, only its LAN interface with its host's
address and a default route, so what reads the host's own address finds it.
Behind the interface is a stand-in for the LAN, the network namespace `lan`. It
sends from the admin's computer's address, the first in the fixtures'
`ADMIN_SUBNET`, and holds the router's too, so the gateway's firewall step finds
the router answering. `run HOST --root ip netns exec lan CMD` runs CMD from that
computer, such as a login through the host's firewall, which admits it as it
admits the admin range. Past the router every address is unreachable and said so
at once, as is each nameserver, so a step that fetches goes on with what it has
rather than waiting out its timeouts. Either way the interface has the name the
host's `.env` gives `LAN_IF`, `eth0` on the Pis and `ens18` on the VMs, so each
preflight finds it as on the host. The gateway's and the standby's host steps
replace `/etc/resolv.conf`, which Podman keeps mounted in a box on the network,
so make their boxes `--isolated`.

`link` joins two running boxes with a cable: a veth pair with an end in each,
named for the box at its other end, and a route over it to that box's address
alone. Isolated boxes reach each other over it, as the hosts do. It goes when
either box stops.

**Downloads.** An isolated box cannot fetch what a step downloads, such as a
Jellyfin plugin's archive. `serve` answers a URL from a file fetched and
checked outside the box. The box's `curl` becomes
[curl.sh](../tests/sandbox/curl.sh), which answers each URL it was given a
file for, logs the answer to `/var/log/estate-sandbox-served.log` and passes
every other call to `curl`. A step that checks the download's checksum checks
the file too, so serve the file at the pin.

**Images.** With `--images`, a box also reads this machine's image store,
read-only. Images pulled once here serve every box, and an isolated box needs no
registry. This works for the hosts whose stacks run under root's Podman. The
apps, personal and Renovate VMs' boxes pull their own. `pull` also pulls the
base of each image the host builds, so the setup step that runs
`tools/images.sh` can build it in the box. The gateway's stack step builds
Traefik's and Uptime Kuma's images for linux/arm64, the Pi's, and an amd64 box
needs each for amd64, Traefik's with its plugin's archive, which an isolated box
cannot fetch. Build them here first, under the names that `tools/images.sh
gateway --list` gives, and the box takes them from the store it reads. An
isolated VM's box can pull nothing, so the units its account enabled, which
start at each boot as on the VM, wait on images it does not hold. Load each
image a test needs into the account's store first, and stop the units it does
not need. An image a test puts in place of a pulled one is named with a
registry, such as `sb.test/`, since `tools/quadlet.py` renders no unit for a
name without one, `localhost/` among them.

**Devices and modules.** A box's `/dev` is its own. Its set-up opens
`/dev/net/tun` to every account, as udev does on a host, since a rootless
account's network needs it. Where the box holds no module tree for this
machine's kernel, a stand-in `modprobe` reports a module the kernel already has
as loaded, so the apps and personal VMs' host steps load `br_netfilter` as on a
host. A module the kernel lacks still fails.

**Limits.** Buildah gives each step of a build 1048576 open files and as many
processes, and crun refuses the step where the box's root cannot raise its own
that far, as where this machine's root lacks `CAP_SYS_RESOURCE`. There the
box's set-up gives every container the box's own limits instead, and says so as
it starts, so the VMs' builds run as on a host.

**Volumes.** Each box keeps root's containers, every login's home and a
rootless account's home in volumes named for the box. A snapshot copies them
beside the box's committed image. It stops a running box for the copy, so a
container started by hand, outside the box's systemd, is gone afterwards.

**Commands.** `run` and `shell` start their command as a unit of the box's
own systemd, through `systemd-run`, not beside it as `podman exec` would. On a
cgroup v1 machine, logind refuses a session to a process outside the box's
cgroups, so `loginctl` and `systemctl --user` would fail. What a command
leaves running outlives it, as a login's does on a host.

**Starting.** `up` waits for the box's systemd to finish starting, and names
any unit that failed. A health check's failures while a stack starts are not
counted.

## On a cgroup v1 machine

Debian 13's systemd refuses cgroup v1. On a machine that still mounts it, the
box mounts a cgroup2 hierarchy in its place
([init.sh](../tests/sandbox/init.sh)). That hierarchy holds only the
controllers cgroup v1 has not claimed, often none, so:

- **PID limits are off** in every box. The box's set-up turns them off, and
  says so as it starts. A one-off `stack.sh run` of a service with one still
  passes it to Podman, which no setting overrides, and fails there: a test's
  own override with `pids_limit: 0` lets it start.
- **Memory limits are off** in every unit. The standby's AdGuard and
  Dawarich set one. The box's set-up adds `--memory=0` after the unit's
  own, and says so as it starts.
- The host step's `net.core.rmem_max` and `net.core.wmem_max` belong to the
  machine and are refused. Without a WireGuard module, wg-easy's tunnel does
  not come up. The host step names each and goes on.

On a cgroup2 machine the box changes nothing, and every limit applies.

## What a box cannot show

A box runs on its machine's kernel, not on a host's. So whatever a host takes
from its own kernel, a box shows of the machine's or not at all:

- **AppArmor.** A box has none, whatever its machine's kernel has. A host step
  passes over it there, and no container has a profile. A fault that AppArmor
  makes passes every run in a box
  ([decisions.md](decisions.md), Root's containers under Podman's AppArmor
  profile alone).
- **The kernel's settings.** A box neither writes nor reads those of
  `tools/kernel-hardening.conf`, which would be the machine's.
- **The journal across a boot.** Podman puts a tmpfs on a box's
  `/var/log/journal`, so a box's journal goes with it, and the baseline
  neither keeps nor checks it there.
- **The kernel's version and modules**, which are the machine's.
- **Limits**, where the machine mounts cgroup v1, as above.
- **A reboot.** `down` and `up` start the box's systemd again, and the machine's
  kernel runs on.

[tests/kernel.sh](../tests/kernel.sh) shows these for the media VM, whose
containers are root's and whose kernel has AppArmor on. It boots the box image
in QEMU under Debian's own kernel with Debian's apparmor, runs the media VM's
host step and two of its units there and holds each case its header lists,
again once apparmor is reinstalled and after a reboot:

```sh
sudo tests/sandbox.sh build        # the box image, where there is none yet
sudo tests/kernel.sh               # the cases
sudo tests/kernel.sh --shell       # the cases, then a shell in the guest
```

The guest has the fixture's `.env` and address, sudo without a password as a box
has, no network and only the images those two units run. It goes with its disks
and its key when the run or the shell ends. `localhost/estate-kernel:trixie`,
the image with its disk and QEMU, stays for the next run.

## Checks on an older Podman

`tests/validate.sh` reads every host's units with Quadlet's own generator. A
Podman older than the hosts' floor refuses keys the hosts' Quadlet reads, so
there it notes what it did not read rather than failing.
`tests/sandbox.sh check` runs the whole of `tests/validate.sh --strict` in a
box, on Debian 13's Podman, with what CI adds. Like CI's runner, the box holds
none of the hosts' addresses, so the checks a host makes of its own kernel do
not run. The images the gateway's runs compare with, or run, are the socket
proxy's, CrowdSec's and Vector's, pulled into this machine's store before the
box starts, as `tests/validate.sh --pull` pulls them on CI's runner. A check
that finds its image missing notes it, and `--strict` fails the note.

## From a change to a host

The same commands carry a change from the tree to a host, each one wider than
the last:

1. **The files.** `sudo tests/sandbox.sh check shellcheck estate` and the
   runs the change touches, such as `media`, in a minute or two. Plant the
   fault the change guards against with `--env` or `--patch`, and see it
   fail.
2. **One host's install.** `sync`, then `run HOST make reload` in a box made
   with `up` and kept between rounds, with a `snapshot` to go back to.
3. **From nothing.** `sudo tests/sandbox.sh fresh HOST` for each host the
   change touches.
4. **Everything CI runs.** `sudo tests/sandbox.sh check`, with no RUN, then a
   pull request. CI runs the same checks on a pull request into `main`.
5. **The host.** Once merged, the host's checkout takes the tree, then
   `make validate`, `make reload` and `make smoke` there. Each host's install
   page gives its own order, and its `docs/gaps.md` what the sandbox could
   not run.

A change to what root's containers get of the kernel has `sudo tests/kernel.sh`
before its pull request too, as every box passes it (What a box cannot show,
above).

## What it has not run

Every host's whole install has run, each in a box of its own, and each host's
`docs/records.md`, such as the [gateway's](../gateway/docs/records.md), gives
how far. No VM's box has run joined to the gateway's, so no sign-in through
Authentik has, and no box has reached a VPN provider, a WireGuard peer or ACME.
The apps VM's host step has run only past its check for IPv6, which the kernel
it ran on lacked, so BentoPDF, IT-Tools and PrivateBin have not started. Nor has
it run on a cgroup2 machine, where every limit applies. The copy off the box has
gone to `offbox`'s stand-in alone, never to a provider.
