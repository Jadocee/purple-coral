# 8. What was run, and what it showed

The latest run of each part of the apps VM that no automated check repeats:
when it ran, what ran, what it showed and what it did not run. A new run
replaces its part's entry. Earlier runs, the stand-in house of 2026-10-09
among them, are in this page's history up to commit 6e0eafe. `make validate`
and `../tests/validate.sh` repeat the rest on every change. How far the
install has gone on the VM itself is in docs/gaps.md, item 17.

## The install

### The install under Podman, in a test host (2026-11-28)

The whole install ran in a Debian 13 test host under systemd 257, on Podman
5.4.2 rootless as on the VM (the estate's docs/podman.md), `setup.sh` step
by step on the VM's addressing with the Pi on its LAN.

- The account and its units came up, and each unit applied the namespace's
  table as its container started.
- changedetection.io, CyberChef and SearXNG were healthy.
- Each published port answered the Pi and no other LAN host.
- A backup and its drill passed, and so did `make smoke`, with 27 checks.
- It found three faults, since fixed: `tools/stack.sh` and `tools/images.sh`
  lost `PUID` through sudo, a build's copy was handed to the account by a
  bare UID, which chown refuses, and the units waited for
  `network-online.target`, which nothing on a netinst VM asks for.

Not run: BentoPDF, IT-Tools and PrivateBin, whose nginx stops at start
without IPv6, which the test kernel lacks (docs/gaps.md, item 8).
`smoke.sh`'s egress probes, which want the internet.

### The timers and alerts under systemd (2026-11-30)

In a Debian 13 test host with systemd 257 as PID 1, `schedule.sh` ran with
`ALERT_URL` at a local listener.

- The health timer fired on its own five minutes after start, and its check
  passed.
- The drill, started by hand with no archive to read, failed and reached
  `alert.sh` through `OnFailure=`. The listener received "apps-drill.service
  ended with result 'exit-code'".
- `alert.sh` sent nothing on a push's first failure and an alert on its
  second. A drill's failure, which nothing holds, alerted at once.
- The night the clocks go forward, with the host's zone UTC: on 2027-10-03
  the timer's 02:40 falls on the Monday and its 03:40 on the Sunday, and the
  timer loaded with both. `backup.sh --nightly` backed up with only the
  night before's archive in `BACKUP_DEST`, did nothing with that night's
  there, and refused an unknown option. A run with no option backed up
  regardless.

Not run: a calendar timer at its time. On the VM.

### Setup from nothing, and after a purge (2026-12-25)

By `tests/sandbox.sh fresh --install` (`../docs/sandbox.md`), in new
isolated boxes, Debian 13 with OpenSSH 10.6p2 from the backports and Podman
5.4.2, rootless. The `.env` was the one an install from the Pi leaves this
VM, with `omada` off and `OMADA_DEVICES` empty, and the run's own Ed25519
key set over it as `ADMIN_SSH_KEYS`. Each step ran as `estate` under the
`PATH` OpenSSH's server gives an account but root on Debian, without
`/usr/sbin`. The boxes' image was older than sudo's floor, so sudo was
brought to it beforehand.

- `make purge YES=1` on a box no install had touched found nothing and
  exited 0.
- `setup.sh` ran packages, preflight, env, validate, storage and firewall
  from nothing. Preflight found `ens18`, the `.env`'s `LAN_IF`, holding the
  VM's address. The storage step found no data disk and left the account's
  images and `BACKUP_DEST` on the VM's own. The firewall step applied
  `table inet apps` and kept it.
- `fresh` skipped the host step, which stops at its first check on a kernel
  without IPv6 (docs/gaps.md, item 8), and with it the login and the checks
  that judge it, and said why.
- A second box ran every step again, its copy of the host step going on past
  that check. The step made the account, the trees and the 2 networks, put
  sudo-rs in place and applied the SSH policy. `estate` then logged in over
  SSH by the key from the admin's address on the box's stand-in LAN, through
  `table inet apps`, and `host-baseline.sh --check` and
  `host-packages.sh --check` passed with no FAIL line. After
  `make purge YES=1` the host step and the baseline's check passed again.
- In an earlier box, given only what the Pi sends, the env step filled the
  six values it makes and validate passed.
- Found and fixed: with `omada` off, the firewall step stopped without a
  word, since `scripts/lib.sh` lost the controller's empty port lists.
- Not run: the host step whole, which needs a kernel with IPv6. A data disk,
  which its own entry below covers. The stack and the steps after it, which
  the next entry ran.

### The whole install in a box (2026-12-14)

In the sandbox's apps box on its LAN, on Ubuntu 24.04.5 with cgroup v1,
with no gateway. The box's Podman reached the internet through a relay to
its machine's proxy, and a rule inserted for the test let the account reach
the relay, as the personal VM's records give. The kernel has no IPv6, so
the box's copy of the host step went on past that check.

- packages, preflight, env, validate, host and firewall passed.
- Buildah fetches an `ADD` URL itself, past any proxy, so each of the 44
  the images' Dockerfiles name was fetched on that machine and checked
  against its pinned checksum, and every one matched. The box's copies of
  the Dockerfiles took each by `COPY` in its place. BentoPDF's,
  changedetection.io's, IT-Tools' and SearXNG's images then built in the
  account's store.
- The Omada controller, changedetection.io, CyberChef and SearXNG came up
  healthy. BentoPDF, IT-Tools and PrivateBin stopped at start on their
  `[::]:8080` listens (docs/gaps.md, item 8).
- With `convert` added to `COMPOSE_PROFILES`, ConvertX came up and
  `convertx-account.sh` made its account. A second run left it as it was.
- schedule passed. backup stopped, as docs/03-services.md says it does,
  since the Omada controller, its wizard unfinished, had written no backup.
  Run once without `omada`, it archived the one SQLite database, and
  `make drill` restored that archive and passed.
- `make smoke` passed 46 checks. Each FAIL left came of the missing IPv6,
  gateway or internet, the Omada controller's unfinished wizard, the test's
  own rule or the SSH policy, with no key in that box.
- Found and fixed: the stack step made ConvertX's account only once every
  unit was healthy, so a service that never was left ConvertX to whoever
  opened it first until the fault was found. It is now made whatever
  `stack.sh up` found, and the step still fails.
- Not run: the three nginx images with their IPv6 listens, a sign-in
  through Authentik, the Omada controller's own backup or the VM.

### A clean install (2026-12-01)

`make purge` and `make reinstall` run `../tools/reinstall.sh`, which the
personal VM's docs/records.md records running in a test host for that VM,
rootless as this one is. That run found that `restore.sh` set the directory
holding the account's home to 0700 as it wrote the marker of an unfinished
restore, which locked the account out of its Podman. Here `restore.sh` now
keeps that directory 0755, as `host-prep.sh` makes it.

Not run: on this VM's stack.

### The Proxmox VM's page (2026-11-07)

Beside the media VM's, whose docs/records.md has the run: every package
docs/01-proxmox.md installs exists at Debian 13.7's version, and
`qemu-guest-agent`'s unit is static, started by udev, so the page starts it
rather than enabling it.

Not run: a Proxmox host.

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

### The trees (2026-12-19)

`host-prep.sh`'s trees step, cut out and run as root on scratch trees, each
link put in place as `PUID` from a container under Podman 4.9.3. Then the
whole script in the sandbox's apps box, built from this tree, its IPv6
check passed over in the box's copy, as the kernel there has none.

- From nothing, it made `CONFIG_ROOT` and its six folders, each `PUID:PGID`
  at 750, as before the change. A second run changed no owner or mode.
- Before the change, a link to a root-owned folder put at `privatebin` was
  handed to `PUID` at 750 by the next run. After it, the same link stopped
  the run, naming it, with that folder left root's at 755.
- In the box, the script made the same tree in `/srv/apps`, root's, and a
  second run changed nothing. With `privatebin` a link to `/etc`, put
  there as `apps`, it stopped naming the link, and `/etc` stayed root's at
  755. With the folder put back, it passed.

Not run: on this VM.

### Root's reads and writes in the apps' folders (2026-12-19)

The env step's read of changedetection.io's datastore, before and after the
change, cut out and run as root on scratch trees.

- Before, a link at `changedetection.json` had the read print the hash in
  the root-only file it named, and a FIFO there held it until it was killed
  at 5 s. After, the link, the FIFO and a link to `/dev/zero` each read as
  no hash, the FIFO in 33 ms, so a password would be generated, and a plain
  datastore gave its hash as before.
- The same day, with the read moved to `../tools/nofollow.py`, in Debian
  13's image: a plain datastore, a link at it, a link in its folder's place,
  a FIFO, a link to `/dev/zero`, a file of 64 MiB and a byte and a missing
  file each gave what the code before the move gave.
- `restore.sh` places snapshots with media/'s code, unchanged, which was run
  on scratch trees and whole in media/'s box (its docs/records.md).

Not run: the env step or `restore.sh` whole, in the apps box or on this VM.

### The data disk, by script (2026-12-18)

`tests/data-disk.sh` ran `../tools/data-disk.sh`, the `storage` step, in a
privileged container of the pinned `debian:trixie` image on loop disks,
kernel 6.18, with the fixtures' `.env`: 58 passed, 0 failed, 1 skipped.

- With no disk it changed nothing and said so. A `BACKUP_DEST` whose parent
  is `/srv` was refused, with nothing written to the disk.
- A blank 64 GiB disk took a GPT table of `backup`, 13107 MiB, and `podman`,
  the rest, both ext4, nothing on `podman` held back for root. Both were
  mounted by label from `fstab` with `nofail`, under one marker. The
  account's home moved onto `podman` with every owner, mode, link count,
  overlay whiteout, opaque attribute and checksum the same, and the archive
  in `BACKUP_DEST` onto `backup`. Nothing was left beneath either mount.
  `user@2000.service` was made to require the home's mount. A second run
  changed nothing.
- A drop-in removed, a line without `nofail` and an unmounted `backup` each
  failed `--check`, and the next run put each back.
- The 64 GiB disk grown to 96 GiB beneath its mounts, `--check` noted 32
  GiB past `podman`. The step grew `podman` into them, moved the table's
  copy to the disk's end, which `sfdisk --verify` passed, and left `backup`,
  the home's files and the archive as they were. A second run grew nothing.
  An XFS `podman` on a 16 GiB disk grown to 24 GiB was grown, filesystem
  and all, while mounted. Room past a `backup` after `podman` was left
  unused, and said so.
- Skipped: ext4 grown while mounted. The container lacked
  `CAP_SYS_RESOURCE`, which the kernel asks of `resize2fs` online, so the
  step named the refusal and exited 1, `podman` already grown. A VM's root
  holds it.
- The disk kept and the VM rebuilt, it was taken as it was, its files at a
  home that did not exist. The same disk given to the personal VM was
  refused, naming the `apps` archives on it, and nothing was mounted.
- Refused: a disk with another filesystem, left untouched, one under 8 GiB,
  `podman` on ext2, an `fstab` mounting the label elsewhere, a mount beneath
  the home, a home that is a mount of something else and an account whose
  processes outlived 30 seconds, its home not moved. An XFS disk labelled
  `podman` with no `backup` was taken, `BACKUP_DEST` left where it was.
- A 1.1 TiB disk's `backup` was held to 204800 MiB. The personal VM's disk
  was mounted at its own account's home, which its manager was made to wait
  for.

The step on a VM booted from the pinned image, with the disk gone at boot and
the VM made again around it, is recorded in the gateway's docs/records.md,
The LAN VMs' script.

## The firewall

### The namespace's drops (2026-11-27)

In a scratch namespace with the rendered table, removing the four drops
between and within the networks made exactly the four matching probes fail.

Not run: on the VM, with its own bridges.

### A firewall file's own text held to its table (2026-11-30)

A copy of the template given `table inet f2b-table`, then
`delete table inet f2b-table`, which leaves the scratch namespace as it
found it, failed `validate.sh` by the name, and the template passed.

### The IPv6 check through the VM's own firewall (2026-12-25)

Real packets on Debian 13's kernel, 6.12.122, under QEMU, with nft 1.1.3 and
three network namespaces. One was the VM under its rendered table. One was
Proxmox: `vmbr0` with IPv6 of its own and the VM's own bridge before it, whose
nft table stood for the file `make proxmox-firewall` prints. One was a LAN
host that answers IPv6. The VM ran `smoke.sh`'s own lines.

- With no table on the VM, the check failed without Proxmox's firewall, naming
  `vmbr0` and the LAN host, and passed with it. Under the table as it was
  before 2026-12-25 it passed both ways. Under the table as it is, it fails
  and passes as with none.
- On a LAN with a multicast querier, with Proxmox's firewall off, the table as
  it was passed the check again, and so did one that let out the kernel's
  advertisement alone or its solicitations beside it. Under the table as it is
  the check fails there too.
- Nothing else opened, with Proxmox's firewall off and each side told the
  other's MAC. A router's advertisement left the VM no address but its
  link-local one, and no default route. The LAN host opened none of the VM's
  21 ports over TCP and none of its datagrams arrived. The account that runs
  the stack opened none of the LAN host's, no datagram of its arrived, and
  with `CAP_NET_RAW` lent to it none of its ICMPv6 left.
- What the VM sent as its link came up and the check ran was its kernel's MLD
  reports and one advertisement, beside root's echo requests.
- A LAN host can now ping the VM over IPv6 while Proxmox's firewall is off.
  Just after one asked for the VM's MAC, root on the VM, whom no rule here
  binds, could open that host's ports over IPv6 as well: 4 of 4, and none
  under the table as it was. With the kernel's solicitations let out too, root
  could at any time.
- `validate.sh` failed the table as it was, and each of 17 faults planted in
  its template: each accept missing, narrowed, widened or moved, and each drop
  beside them gone.

Not run: on the VM, or behind Proxmox's own firewall.

## The services

### Memory and disk (2026-10-09)

Under Docker 29.8.2's cgroup v1 accounting, every profile on.

- Idle after a minute: SearXNG 95 MiB, changedetection.io 61 MiB, PrivateBin
  29 MiB, ConvertX 27 MiB, IT-Tools 5 MiB, CyberChef's stand-in 5 MiB and
  BentoPDF 3 MiB, some 225 MiB for all seven.
- ConvertX's peak, page cache and its `/tmp` tmpfs included, converting six
  documents to PDF with LibreOffice: 182 MiB at `MAX_CONVERT_PROCESS` 2 and
  113 MiB at 1. At 2, the six documents gave three PDFs, ConvertX logging
  `Command failed: soffice --headless --convert-to pdf` for the first of
  each pair. At 1, six of six.
- A one-minute 1080p H.264 clip to WebM: 518 MiB, in 554 seconds at about
  200% CPU.

Not run: under Podman. On the VM.

### Each service's tasks (2026-11-16)

Each image started with the least it needs on a test host with 4 vCPUs, its
tasks, threads included, read six to eight times over about half a minute:
ConvertX 8 at rest, and SearXNG 8 once its server was bound to IPv4.
`validate.sh` failed with the limit taken out of `tools.yaml`'s
`x-hardening`, naming BentoPDF, CyberChef and IT-Tools.

Not run: on this VM, or ConvertX converting.

### SearXNG (2026-12-23)

The build of 2026-12-23, `bb5d8579f`, read against `7338ddb46` and taken
before the three days the estate waits. It removes the `command` engine,
which upstream's `settings.yml` named only in comments, for its security,
and fixes the cache's check of a table's name and the weather of wttr.in and
DuckDuckGo. `searx/utils.py`, `tracker_patterns.py`, `webapp.py` and
Wikipedia's engine are as they were. Built from this tree's Dockerfile on
Podman 4.9.3 with no network and run as below, `/healthz` answered 200
within a second of its start and a search page was 200 in 0.04 seconds with
no engine reachable. Of 259 engines, 80 were on, and none runs a command.
The five this VM removes were gone. Its errors were the tracker list's fetch
and Radio Browser's start, which need the network. Python 3.14.8.

On 2026-12-22, the build of 2026-12-20, `7338ddb46`, read against
`d370bd309`. It adds an engine for Parallel's search API, left inactive in
upstream's `settings.yml` as it needs a key, and reads Keenable's snippet as
text. The merged settings, `searx/utils.py`, `tracker_patterns.py`,
`webapp.py` and Wikipedia's engine are as they were. Built from this tree's
Dockerfile on Podman 4.9.3 with no network and run as 977:977, read-only
with no capability, with `settings.yml`, `limiter.toml` and the stack's
`GRANIAN_HOST`, `/healthz` answered 200 within 2 seconds of its start. A
search page was 200 in 0.23 seconds with no engine reachable. Of 258
engines, 80 were on, the new one not among them, and the five this VM
removes were gone. Its errors were the tracker list's fetch and Radio
Browser's start, which need the network. Python 3.14.8.

On 2026-12-19, the build of 2026-12-18, `d370bd309`, taken before the
three days the estate waits, moves PyYAML to 6.0.5 and curl_cffi to
0.17.1. It lets the `xpath` engine ask for a browser's fingerprint and
fixes Yahoo's results with no text. Upstream's `settings.yml` asks for
Firefox's fingerprint for `torch` alone, an onion engine this VM's
settings remove. Built from this tree's Dockerfile on Podman 4.9.3 with no
network and run as 977:977, read-only with no capability, with
`settings.yml` and `limiter.toml`, `/healthz` answered 200 within 3
seconds of its start. A search page was 200 in under half a second with no
engine reachable, and the tracker list asked GitHub first, then ClearURLs'
hosts, with no way out to reach them. Its one error was Radio Browser's
start, which needs the network. Python 3.14.8. `searx/utils.py`,
`tracker_patterns.py`, `webapp.py`, Wikipedia's engine and the limiter's
settings and trusted proxies are as they were.

On 2026-12-06, at the pin before, built here from this tree's Dockerfile
and run in the sandbox's media box on Podman 5.4.2, with this stack's flags
as `tools/quadlet.py` renders them, `settings.yml` and `limiter.toml`. The
box has no network and cannot apply a PID limit, so neither was there.

- The healthcheck as the stack runs it passed, and `/healthz` answered 10
  seconds after a restart. 80 engines were on of 258, Wikipedia's,
  Wikidata's and OpenStreetMap's among them, with the limiter off.
- OpenStreetMap's labels read back after loading in 0.09 seconds, in German,
  French and English, and `/tmp` then held 3.4 MB of its 64.
- At the build of 2026-11-29: the contact in Wikipedia's and Wikidata's
  User-Agent alone, and without a contact those engines and OpenStreetMap
  refused to load.

Not run: a search that reaches an engine. On this VM.

### changedetection.io (2026-12-23)

0.71.5, on 2026-12-23, read against 0.71.4 and taken before the three days
the estate waits. It sets its cookies' path from the prefix a proxy
forwards, per request, reworks favicons, clears a notification's error once
one succeeds and adds Gemini's thinking level. Its API's sign-in, the diff
page, the fetcher, the login sessions, the datastore, the MCP blueprint and
its Dockerfile are 0.71.4's, and `__init__.py` changes its version alone.
Built as below, every check of the build held. Run as below, it wrote a
datastore at schema 36 with no watch, every file 1000's. `/` with no session
went to `/login?redirect=/`, the API refused no key with 403, the two
scripts under `static/js` answered 200 and `/settings` gave no CORS header
to a foreign `Origin`. A sign-in set both cookies at path `/` and wrote
`login-sessions.json`. `/mcp/v1`, `/.well-known/oauth-authorization-server`
and `/oauth/authorize` answered 404 with a session and a `POST` to `/mcp/v1`
405. Idle, it stopped in 1.3 seconds, exit 0, and no line of its log held
the password. Not run: a stop during a check.

0.71.4, on 2026-12-18 and taken before the three days the estate waits:
its image built from its Dockerfile on Podman 4.9.3, the archives
downloaded, checked against the Dockerfile's sums and copied in. Every
check of the build held. Upstream's base moved to Debian 13 with Python
3.13.18. In the image: `verify=True` twice and `verify=False` nowhere in
the fetcher, a fresh datastore's own watches off and no jsDelivr in the
app. Started as 1000:1000 on a read-only root with no capability, `/tmp`
open to all as Podman 4.9.3 takes no `uid=` for a tmpfs:

- It wrote a datastore at schema 36 with no watch, every file 1000's. `/`
  with no session went to `/login?redirect=/`, the API refused no key with
  403 and the two scripts under `static/js` answered 200. `/settings` gave
  no CORS header to a foreign `Origin`.
- A sign-in set both cookies, and a new `login-sessions.json` joined the
  datastore, written as every file there is, to a copy that then replaces
  it. `/mcp/v1`, `/.well-known/oauth-authorization-server` and
  `/oauth/authorize` answered 404 with a session, and a `POST` to
  `/mcp/v1` 405.
- Idle, it stopped in 0.9 seconds, exit 0. Stopped during a check of a
  stand-in that held its answer, it ended in 5.5 seconds, exit 0, saying
  the unfinished check runs again when next due.
- `ALLOW_IANA_RESTRICTED_ADDRESSES` keeps its meaning, false here. The new
  `ALLOW_IANA_PRIVATE_HOSTS`, names let past that refusal one by one, is
  unset. A check whose fetch never ends is now stopped after 5 minutes,
  and a worker removed finishes its check first.

On 2026-12-11, 0.71.2's image built from its Dockerfile beside 0.71.1's,
the archives copied in, as Podman 4.9.3 refuses `ADD --checksum`. Each
started as the stack starts it, as 2000:2000 with `SALTED_PASS` set,
against a stand-in site on Podman 4.9.3. Its tag was taken before the
three days the estate waits for a release.

- Every check of the build held at 0.71.2: the diff page asks jsDelivr
  for the two scripts alone, the fetcher passes `verify=False` twice, now
  at lines 142 and 180, and `__init__.py` holds one `sys.exit()` and the
  default watches on. In the image: `verify=True` twice and `verify=False`
  nowhere in the fetcher, a fresh datastore's own watches off, no jsDelivr
  in the app and both scripts in its `static/js`.
- Over 0.71.1's datastore, holding a watch with one snapshot: healthy
  after 1 second at schema 36, a copy of the datastore kept, every file
  2000's. `/` with no session went to `/login?redirect=/`, and a sign-in
  set both cookies `SameSite=Lax`. The API refused no key and a wrong one
  with 403 and took the right one. The diff page named jsDelivr nowhere
  and asked for the two scripts under `static/js`, each 200 with no
  session.
- `/mcp/v1`, both `/.well-known/oauth-*` routes, `/oauth/authorize` and
  `/oauth/token` were sent to sign in without a session and answered 404
  with one, 405 to a `POST`. `DISABLE_MCP` still leaves the blueprint
  unregistered.
- With `ALLOW_IANA_RESTRICTED_ADDRESSES` true and a test CA in
  `REQUESTS_CA_BUNDLE` for these starts alone, a page under a self-signed
  certificate was refused, `CERTIFICATE_VERIFY_FAILED`, with nothing
  recorded, and one under the test CA was fetched and recorded. With it
  false, as the stack sets it, the stand-in's private address was refused
  before any fetch.
- Stopped during a check of a page that answered after 90 seconds, it
  ended in 5.3 seconds, exit 0, its warning logged.
- New at 0.71.2: a private or reserved address is also refused in the
  answer of the lookup each connection makes, and for every notification.
  A sign-in throttle keyed by the client's address counts nothing for a
  request that carries `X-Forwarded-For` while `USE_X_SETTINGS` is unset,
  as through the gateway, and logs once that it does not
  (`login_throttle.py`). Skins, which restyle the pages, are new and none
  is installed.

Not run: a notification sent or retried, the throttle through the gateway,
or on this VM.

### changedetection.io's stop (2026-12-05)

At its pin, the image built here before and after its stop was bounded, each
started as the stack starts it, as 2000:2000 with `SALTED_PASS` set. On
Podman 4.9.3 `/tmp` was open to all, and on Podman 5.4.2, in the sandbox's
media box, the pids limit was left off, as the box cannot set one. A watch,
with `ALLOW_IANA_RESTRICTED_ADDRESSES` true for these starts alone, named a
stand-in site that answered after 90 seconds.

- Stopped with no check running, each ended within about a second, exit 0,
  whether or not a WebSocket was held open, as a browser's tab holds one.
- Stopped during a check of the stand-in, the image before ran its handler,
  then waited until Podman killed it, as on 2026-12-04: after 10.2 and 10.5
  seconds at the default timeout and 30.6 at 30, exit 137. A dump of its
  threads while it waited showed Python, at exit, joining the thread whose
  fetch was still reading the stand-in's answer.
- The image now: 5.2 to 5.5 seconds, exit 0, its warning logged.
- A title set through the API during a check, just before the stop, was in
  the watch's file after the restart, under the kill and the timer alike.
- The check left unfinished ran again at the next start. Once a save during
  a check had stored its start time, it waited for its interval instead.

Not run: a stop through the stack's units, or this VM.

### PrivateBin (2026-12-07)

The pin's rebuild of 2.1.1 moved its base from Alpine 3.24.4 to 3.25.0,
with OpenSSL 3.5.10 and nginx 1.30.8, and kept PHP 8.5.13. As the stack
runs it, on a copy of its nginx file without the `[::]` listen the test
kernel lacks: serving in 1 second, the healthcheck as the stack runs it
passing, a paste written as the stack's account with its five files owned
2000:2000, the same client's next refused for ten seconds, and no error.

Not run: on its own nginx file (docs/gaps.md, item 8). A paste read back in
a browser. Trivy, which the weekly scan runs. On this VM.

### IT-Tools (2026-11-23)

At its pin, built here, with the stack's flags on a copy of its nginx file
without the `[::]` listen: serving in 2 seconds, the healthcheck as the
stack runs it passing, `iplookup.js` asking for its data beside itself, the
country data and both settings files answering 200, the service worker's
cache under the build's own name, and no error logged. On its own file,
nginx stopped at start for want of IPv6.

Not run: its tools in a browser. On this VM.

### CyberChef (2026-12-07)

11.7.0, read in its changelog: dependency updates, many dependencies'
CVEs removed by updates and overrides, vendored code in place of a fix-up
and `font-display: swap` for its icons. It was taken before the three days
the estate waits for a release. Its own image, pulled from GHCR, under the
read-only root, dropped capabilities and the stack's account: its page
served, 200 and 74,908 bytes, the healthcheck as the stack runs it passing,
and no error logged.

Not run: its operations in a browser. On this VM.

### BentoPDF (2026-12-18)

At its pin, as built here with `ORIGIN` `http://localhost:18080`, by Podman
4.9.3 from a copy of the Dockerfile whose `ADD --checksum` lines were
`COPY`s of the same 41 files, each checked against its sum first, since
that Podman lacks `--checksum`. The build's own checks passed, the tools'
policy and `require-corp` among them. Served from a copy of its nginx
configuration without the IPv6 listen (docs/gaps.md, item 8), Word to PDF,
Markdown to PDF, LibreOffice's worker and its engine each sent
`Cross-Origin-Embedder-Policy: require-corp` and admitted images from the
site alone. `/docs` kept upstream's `credentialless` and its policy.

In Chromium, Word to PDF converted a one-paragraph `.docx` to a one-page
PDF in 4 seconds, `crossOriginIsolated` true. So was it on the home page,
Markdown to PDF, OCR and merge. The browser asked no host but the site, and
no request failed.

Not run: Safari (docs/gaps.md, item 2). Merge, PDF to text, PDF/A,
compression and OCR at the pin, which last worked in Chromium on 2026-11-03.
On this VM.

### ConvertX (2026-10-30)

At its pin, read-only as 2000:2000 with `init`, no capability and
`no_new_privs`, its `/tmp` tmpfs, the stack's environment and
`config/static/convertx/soffice` mounted read-only, over the data the pin
before wrote:

- Healthy at once, the old session still valid.
- `/` sent an anonymous visitor to `/setup` until the first account was
  made, and to `/login` after. `/register`, and a second account posted to
  it, went to `/login`.
- `command -v soffice` named the wrapper, with `/usr/bin/soffice` and
  `flock` there.
- LibreOffice, ImageMagick, pandoc, calibre, Inkscape and ffmpeg each
  converted a file, 0664 and 2000:2000, and a restart kept the session.

On 2026-11-30, in the same image as the stack's account: a document
converted, a hung `soffice` ended at the time limit with no `soffice.bin` or
`oosplash` left, and the conversion queued behind it then ran.

Not run: on this VM.

### ConvertX without a sign-in of its own (2026-12-11)

At its pin, under Podman on a test host, with this stack's four flags and
a data directory of its own:

- From empty, `convertx-account.sh` found `/setup` answering its form and
  made the account. Run again, it found `/setup` sending to `/login` and
  changed nothing.
- `smoke.sh`'s ConvertX checks passed. Two visits to `/` were given two
  identities, each above 2^24. With a wrong `CONVERTX_PASSWORD`, the
  sign-in check noted ConvertX's 403.
- One browser converted a Markdown file to HTML with pandoc and downloaded
  it. A second asking for that download and that job's archive was sent to
  `/results`, its results page answered 404, and its history did not name
  the file.
- With `UNAUTHENTICATED_USER_SHARING` true, both visits were given the
  identity 0, and the check failed. With `ALLOW_UNAUTHENTICATED` false, `/`
  gave no identity, and it failed. On an empty data directory, the account
  check failed.
- The gateway's `validate.sh` failed ConvertX's route moved to
  `chain-internal`.

Not run: on this VM, through the gateway's route, or with the stack's
read-only root and dropped capabilities.

### ConvertX's account and changedetection.io's password (2026-12-04)

ConvertX v0.20.0, the pinned digest, as 2000:2000, read-only with no
capability, registration and plain HTTP off:

- From empty, `/` answered 302 to `/setup`. `convertx-account.sh` made
  `household@home.fixture.test`'s account, and `/` then answered 302 to
  `/login`. Run again it said nothing, and so it did after a restart.
- `smoke.sh`'s sign-in, its form encoded by Python and sent on curl's
  stdin, was answered 302 to `/`, and a wrong password 403. A second
  account posted to `/register` went to `/login`. The database held one
  account, its password an argon2id hash.
- Planted: the profile off, and the script said nothing and passed.
  `CONVERTX_PASSWORD` empty, and it named both variables and failed. An
  account made by hand first, and the script passed in silence while
  `smoke.sh`'s sign-in met 403. ConvertX stopped, and the script named the
  refused connection after a minute and failed.

changedetection.io 0.71.1, the pinned digest, as the stack runs it:

- A password set as **Settings > General** stores it signed in. The env
  step read its 88-character hash from `changedetection.json` and kept it
  in `CHANGEDETECTION_SALTED_PASS`, the password left empty. Restarted with
  `SALTED_PASS`, the session from before stayed signed in, and a new
  visitor signed in with the same password.
- A hash made from a generated password: the session from before went to
  `/login`, a wrong password and the datastore's old one were each refused,
  and `.env`'s signed in. Settings showed no button that removes the
  password, and a restart kept the session.

The env step, run as an operator who is not root, with a stand-in for
sudo: from empty it set `household@<DOMAIN>`, generated both passwords and
made a hash that verifies. Run again, it changed nothing. A password
changed by hand gave a new hash that verifies it. Both empty, with a
password in the datastore, kept that hash byte for byte and the password
empty, and `validate.sh` passed. A datastore whose password is false, and
one that is not JSON, each had a password generated.

`validate.sh`, planted: an empty hash, one that is not 64 bytes, one that
does not match the password, `convert` on without `CONVERTX_EMAIL`, and
`CONVERTX_EMAIL` of `household`, each failed.

Not run: on this VM, and ConvertX's account through the gateway's route.

### The Omada controller (2026-12-24)

On 2026-12-24, the tag's build of 2026-12-23 against the pin's of 2026-12-22,
under Podman 4.9.3 and taken before the three days the estate waits. Its 146
packages are at the same versions, and no file in it differs from the pin's
in name or size: the same contents built again. It was not run.

On 2026-12-23, the tag's build of 2026-12-22 against the pin's, whose image
for amd64 was made on 2026-12-19, under Podman 4.9.3 and taken before the
three days the estate waits. Of its 4,501 regular files under `/bin`,
`/etc`, `/lib`, `/opt`, `/sbin`, `/usr` and `/var`, 22 changed: Kerberos's
libraries from 1.20.1-6ubuntu2.12 to 1.20.1-6ubuntu2.13, Java's trusted
certificates and the package manager's records. Run as below, with its two
tmpfs mounts at mode 1777, from an empty data and logs directory with no
network, it was up in 44 seconds, `configured` false and 6.4.0.53. `/`
answered 200 with `SAMEORIGIN` and HSTS at `max-age=0`. `CapEff` was 0, and
Java and MongoDB ran as 1000. It stopped in 9 seconds, exit 143.

On 2026-12-22, the tag's build of that day against the pin's of 2026-12-19,
under Podman 4.9.3. Of its 5,257 regular files, 24 changed: Perl's base from
5.38.2-3.2ubuntu0.8 to 5.38.2-3.2ubuntu0.9, and Java's trusted certificates.
Run as below, but with its two tmpfs mounts at mode 1777, as this Podman
takes no owner for one, from an empty data and logs directory with no
network, it was up in 47 seconds, `configured` false and 6.4.0.53. `/`
answered 200 with `SAMEORIGIN` and HSTS at `max-age=0`. `CapEff` was 0, and
Java and MongoDB ran as 1000. It stopped in 9 seconds, exit 143.

On 2026-12-19, the tag's build of that day against the pin's of
2026-12-18, under Podman 4.9.3 and taken before the three days the estate
waits. It removes `unzip`, which nothing here runs, and compresses the web
root's archive again, its files the same. Java's trusted certificates are
the same 112, and `entrypoint.sh`, `healthcheck.sh`, Java 25.0.5.1 and the
controller's libraries are as they were. Run as below, from an empty data
and logs directory with no network, it was up in 39 seconds, `configured`
false and 6.4.0.53. `/` answered 200 with the same three headers, `CapEff`
was 0, and Java and MongoDB ran as 1000. It stopped in 7 seconds, exit
143, MongoDB's shutdown logged. Trivy was not run on it.

On 2026-12-18, 6.4.0.53 over 6.3.0.112's data, under Podman 4.9.3 and
taken before the three days the estate waits, each as the stack runs it
apart from its account: 1000:1000, read-only with `init`, no capability,
`no_new_privs`, 2048 PIDs, both tmpfs mounts, `ROOTLESS` true and
`SHOW_SERVER_LOGS` false, its data and logs bound from an empty
directory. Its `entrypoint.sh` and `healthcheck.sh` are those of
6.3.0.112, byte for byte.

- 6.3.0.112 answered `/api/info` in 55 seconds and was up at 60,
  `configured` false. Within 5 seconds it wrote
  `data/db/upgrade_precheck.json`, counting 0 devices 6.4 drops. Its stop
  ran out the grace period and was killed, exit 137, after MongoDB logged
  its shutdown.
- 6.4.0.53 over that data logged its upgrade precheck as passed against
  6.3.0.112, moved the firmware port, `upgrade.https.port`, to 8044 and was
  up in 36 seconds, `configured` false and the same controller.
- `/` and `/api/info` answered 200, and `/login` and an unknown path 404.
  Each carried `X-Frame-Options: SAMEORIGIN`, its own
  `Content-Security-Policy` with `frame-src 'self'` and
  `Strict-Transport-Security` with `max-age=0`. 8044 answered over HTTPS
  with a redirect. A report's hidden frame is now in `report-BGWzuZEh.js`.
- Idle: 1.80 GB and 189 PIDs, `CapEff` 0 for its first process, MongoDB
  and Java, each the account 1000. After a minute idle, it stopped in 8
  seconds, exit 143, MongoDB's shutdown logged.
- The controller moved to Spring Boot 4.1.0, Spring 7.0.8, Tomcat 11.0.22,
  Jackson 2.21.4 and 3.1.4 and MongoDB's driver 5.4.0. Netty 4.1.133,
  Bouncy Castle 1.84, MongoDB 8.0.40, Java 25.0.5.1 and Ubuntu 24.04.5 are
  as they were.
- Trivy 0.77.0 found 10 CRITICAL and 42 HIGH findings with a fix in
  6.4.0.53, every one in the controller's Java libraries, and 11 and 51 in
  6.3.0.112 the same day (section 7, item 33).

On 2026-12-12, 6.3.0.112, then pinned, on Podman 4.9.3, as the stack runs
it apart from its account: 1000:1000, read-only with `init`, no capability,
`no_new_privs`, both tmpfs mounts and `ROOTLESS` and `SHOW_SERVER_LOGS` as
set, its data and logs bound from an empty directory:

- `/api/info` answered over its own certificate in 25 to 30 seconds,
  `configured` false, and the healthcheck as the stack runs it passed. The
  wizard served at `/`.
- The wizard finished through the endpoints its page posts to, an account
  and then the organisation, with no cloud binding, and `configured` read
  true. Asked under a `Host` with no port, as the gateway's route asks, `/`
  and `/login` answered 200 with no redirect, and the sign-in answered with
  a `Secure` and `HttpOnly` session cookie.
- Every answer, `/api/info` and a 404 included, carried
  `X-Frame-Options: SAMEORIGIN`, a `Content-Security-Policy` of its own
  with `frame-src 'self'` and no `frame-ancestors`, and
  `Strict-Transport-Security` with `max-age=0`. Its interface,
  `omada-web-6.3.0.112-local.jar`, exports a report by loading its own page
  at `#/reportPdf` in a hidden frame (`index-C2d7CARP.js`), which the
  gateway's `DENY` would refuse, so its route is framed by its own origin.
- Idle: 1.33 to 1.41 GB and 161 to 203 PIDs, `CapEff` 0 for its first
  process, the account 1000.
- With `SHOW_SERVER_LOGS` true, a stop ran out the whole grace period while
  `tail` held the container: 62 seconds. With it false, stops ended in 9 to
  20 seconds, exit 0, or at the grace period, killed, exit 137: three of
  four after a minute or more idle. In every stop MongoDB logged its
  shutdown within 10 seconds of SIGTERM, and the controller's own hook said
  it had stopped. A dump of the threads while one waited showed Spring
  closing a task scheduler and waiting for it to end.
- The same release's rebuild of 2026-12-09, `sha256:09226ee2ed2c`, which
  moves MongoDB from 8.0.38 to 8.0.40 and takes Ubuntu's updates to glibc,
  Expat, HarfBuzz and zstd: over the data the earlier build wrote,
  `/api/info` answered in 34 seconds, `configured` as it was. Both builds'
  stops ran out the grace period and were killed, exit 137, after MongoDB
  logged its shutdown at SIGTERM, and neither start found an unclean
  shutdown.
- Trivy 0.77.0 over that build: 11 CRITICAL and 50 HIGH findings with a
  fix, every one in the controller's Java libraries (section 7, item 33).
- On 2026-12-11, the tag's rebuild (`sha256:22ec0c53363d` in
  `sha256:09226ee2ed2c`'s place), taken before the three days the estate
  waits, repeats the build with no change to its source: the same
  packages, controller libraries, web archive and trusted certificates.
  Its 10 differing files of 4,507 are logs, caches, an account's date and
  the keystore made again from the same certificates. Run as above with no
  network, `/api/info` answered 200 with 6.3.0.112 in 25 seconds,
  `configured` false, and `CapEff` read 0 as the account 1000.
- On 2026-12-12, the tag's next rebuild (`sha256:c2b389125a77` in
  `sha256:22ec0c53363d`'s place), taken before the three days the estate
  waits. Its 48 differing files of 4,507 are Ubuntu's updates to tar
  (1.35+dfsg-3ubuntu0.5) and GnuPG (2.4.4-2ubuntu17.7), Java's trusted
  certificates, `data-html.tar.gz`, `/etc/shadow` and logs, the
  controller's libraries as they were. Run as above with no network,
  `/api/info` answered 200 with 6.3.0.112 and API version 3, `configured`
  false. Its stop ran out the 10 seconds given here and was killed.

Not run: on this VM or under its units, Podman 5.4.2's rootless relay, the
wizard at 6.4, a device's adoption or its upgrade precheck with a device
counted, the Backup Schedule writing `autobackup`, a restore, a firmware
fetch on 8044, the firewall's rules with a device behind them, and a
report's export in a browser through the gateway.

## Backups and checks

### Every file's owner held to the account (2026-11-30)

The check as `restore.sh` holds it, on archives made as `backup.sh` makes
them: a tree all the account's passed, 8 entries. A file of root's deep in a
tree, one of the account's with root's group, twelve of another account's,
named ten with the count of the rest, and a tree of root's each failed.

Not run: on this VM.

### The copy off the VM, against S3 (2026-12-02)

Against SeaweedFS 4.56's S3 gateway with versioning on, as the gateway's
docs/records.md records it, with rclone 1.60.1 and age 1.1.1 as Debian 13
ships them, this VM's push and `../tools/offbox-verify.sh`.

- The scope docs/01-proxmox.md, section 4, gave before had every upload
  refused: rclone sends an ACL with each, `private` when none is set, which
  needs `s3:PutObjectAcl`, and reads each upload's head back by the version
  it returned, which needs `s3:GetObjectVersion`. The push now passes
  `--s3-acl bucket-owner-full-control`, and the page grants both,
  `s3:PutObjectAcl` for that ACL alone.
- Under that scope, the first push sent the one archive there was, its
  probe's delete refused. With the next archive made, the push caught up to
  it, and a run with nothing new probed again, each exit 0.
- The read-back passed, and both copies, fetched with the key and decrypted,
  were their archives byte for byte.
- Under a key that could delete, `--force` pushed and then failed, exit 1.
  After the newest copy was written over with another key, the read-back
  failed, exit 1.

Not run: against B2 or AWS itself (docs/gaps.md, item 19). On this VM.

### The smoke test's probe on Alpine 3.25.0 (2026-12-04)

On it and on 3.24.4, on Docker 29.9.2 without a capability (the gateway's
docs/records.md, under Alpine 3.25.0, for what changed): the probe's
listener and the checks it runs beside it at once, `nc` to a listening, a
closed and an unanswering port and `nslookup` with and without a server,
gave the same status in the same time on both, and `wget` read a page
whole.

Not run: the HTTPS trace from Cloudflare, which the test host could not
reach directly.

### `check-tags.sh --json` and `--min-age` (2026-10-23)

Against the registries, from copies of the tree with current, older and held
pins.

- With no option, and with `--min-age 0`, each copy printed byte for byte
  what the script printed before the change, with the same exit status.
- `--min-age 3` reported a five-hour-old SearXNG build as waiting (`~`, not
  counted) and exited 0. Over an older pin, it passed the newest builds and
  took the first one old enough as the update. Images pushed again within
  the three days were waiting.
- A hold covering the newest release was `held` at any age, and one short of
  it left the newer release an update or waiting. A missing `PROBE=` line, a
  digest pin and a pin naming a variable were each `unverified`.
- `--json` printed one document that `python3 -m json.tool` read, a `pins`
  entry for each line of the text in its order, nothing on stderr, exit 0. A
  usage error exited 2 with nothing on stdout.

Not run: a GHCR image dated by its config, which the test host's proxy
refused.
