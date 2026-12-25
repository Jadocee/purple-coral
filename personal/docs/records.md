# 8. What was run, and what it showed

The latest run of each part of the personal VM that no automated check
repeats: when it ran, what ran, what it showed and what it did not run. A
new run replaces its part's entry. Earlier runs, the stand-in house of
2026-10-09 among them, are in this page's history up to commit 6e0eafe.
`make validate` and `../tests/validate.sh` repeat the rest on every change.
How far the install has gone on the VM itself is in docs/gaps.md, item 41.

Runs dated before 2026-11-27 used Docker, before the estate moved to Podman
(the estate's docs/podman.md). Later runs name their engine.

## The install

### The install under Podman, in a test host (2026-11-28)

The whole install ran in a Debian 13 test host under systemd 257, on Podman
5.4.2 rootless as on the VM, `setup.sh` step by step on the VM's addressing
with the Pi on its LAN.

- All eleven services then in the stack were healthy on their units in the
  account's session.
- The namespace's table let Ghostfolio's database answer `personal_folio`
  and refused it every other network.
- Each published port was the account's own relay.
- A backup and its drill passed, and so did `make smoke`, with 35 checks.
- It found two faults, since fixed: Podman filled a tmpfs from the image,
  where Docker's starts empty, so openGym's nginx could not write its
  configuration, and openGym's web container asked Docker's own resolver for
  its server by name.

Not run: the household job's image built by the account, whose `npm ci`
wants the internet (docs/gaps.md, item 5). The single sign-on and egress
checks, which want the gateway and the internet. The first accounts, which a
person makes in a browser. Inbox Zero and Nametag, added since, on their
units.

### The timers and alerts under systemd (2026-11-30)

In a Debian 13 test host with systemd 257 as PID 1, `schedule.sh` ran with
`ALERT_URL` at a local listener.

- The health timer fired on its own five minutes after start, and its check
  passed.
- The drill, started by hand with no archive to read, failed and reached
  `alert.sh` through `OnFailure=`. The listener received
  "personal-drill.service ended with result 'exit-code'".
- `alert.sh` sent nothing on a push's first failure and an alert on its
  second. A drill's failure alerted at once.
- The night the clocks go forward, with the host's zone UTC: on 2027-10-03
  the timer's 02:00 falls on the Monday and its 03:00 on the Sunday, and the
  timer loaded with both. `backup.sh --nightly` is the apps VM's step under
  this VM's archive name, and ran there (apps/docs/records.md).

Not run: a calendar timer at its time (docs/gaps.md, item 7). This VM's own
`backup.sh --nightly`.

### Setup from nothing, and after a purge (2026-12-25)

By `tests/sandbox.sh fresh --install` (`../docs/sandbox.md`), in a new
isolated box, Debian 13 with OpenSSH 10.6p2 from the backports and Podman
5.4.2, rootless. Its `.env` was the one an install from the Pi leaves this
VM, 66 of its values empty, with the run's own Ed25519 key set over it as
`ADMIN_SSH_KEYS`. Each step ran as `estate` under the `PATH` OpenSSH's
server gives an account but root on Debian, without `/usr/sbin`. The box's
image was older than sudo's floor, so sudo was brought to it beforehand.

- `make purge YES=1` on a box no install had touched found nothing and
  exited 0.
- `setup.sh` ran packages, preflight, env, validate, storage, host and
  firewall from nothing. Preflight found `ens18`, the `.env`'s `LAN_IF`,
  holding the VM's address. The storage step found no data disk and left
  the account's images and `BACKUP_DEST` on the VM's own. The host step made
  the account, the trees and the 8 networks, put sudo-rs in place and
  applied the SSH policy. The firewall step applied `table inet personal`
  and kept it.
- `estate` then logged in over SSH by the key from the admin's address on
  the box's stand-in LAN, through that table, and `host-baseline.sh --check`
  and `host-packages.sh --check` passed with no FAIL line.
- `make purge YES=1` then removed the 8 networks and `CONFIG_ROOT`, and
  exited 0. The host step ran again from there, and the baseline's check
  passed again.
- In an earlier box, given only what the Pi sends, the env step filled the
  nine secrets its profiles need and validate passed.
- Not run: a data disk, which its own entry below covers. The stack and the
  steps after it, which the next entry ran.

### The whole install in a box (2026-12-25)

`tests/rehearse.sh personal`, in a sandbox box of the VM's size, with 2.9 GB
of memory, on Debian 13 with Podman 5.4.2 and `crun` 1.21, with Dawarich's
profile `places` on as `.env.example` ships it. The install went over SSH as
the Pi's `make setup` does it.

- **The install** stopped twice in its stack step, when the test machine's
  disk was full. Run again, setup went on from there and passed in 75
  seconds. `make validate` passed.
- **A second setup** took 34 seconds and changed nothing.
- **Dawarich:** two people signed in through a stand-in for Authentik, and
  each had an account of their own, neither an administrator. `make smoke`
  passed its 14 lines on it. A sign-up, a password and an API call without a
  key were refused, and its network reached neither the internet, DNS nor the
  Pi. `make places OFF=1` and `make places` took 79 and 58 seconds.
- **Actual, Ghostfolio, Wallos, linkding and openGym** each signed the same
  person in.
- **A cold start:** all 15 units were up and healthy within 37 seconds, none
  started twice, on an SSD.
- **`make drill`** passed. `make reinstall RESTORE=1` backed the VM up, removed
  it, installed it, put the data back and ran the reload after it, in 263
  seconds. The two Dawarich accounts were there, and one signed in again.
- **The nightly jobs** started by systemd passed, each past its
  `stack.sh settled`.
- **An earlier run on a data disk as slow as a hard disk,** before Dawarich,
  passed in 22:41, 21:28 of it the stack step, and all 12 units were up within
  258 seconds of a cold start.
- Not run: Authentik itself, what a box lacks, which is IPv6, AppArmor, memory
  and PID limits, or the VM (docs/gaps.md, item 41).

### The data disk (2026-12-15)

The `storage` step, `../tools/data-disk.sh`, is the apps VM's as well, and
its test, this VM's disk among its cases, is recorded in
apps/docs/records.md, The data disk, by script.

### A clean install (2026-12-01)

`make purge` and `make reinstall` ran in a Debian 13.8 test host under
systemd with Podman 5.4.2 rootless. The stores sat on tmpfs, since rootless
overlay storage refuses an overlayfs below it, and `modprobe` was stood in
for, the kernel there having no module files.

- `host-prep.sh` made the account and its six networks, and `tools/stack.sh
  install` its units. Planted on them were a running container, a one-off
  run's, a volume, a timer and its service, the alert template, data in
  `CONFIG_ROOT`, a failure counter, a key file beside the stack's
  environment and an archive.
- `make purge` removed `CONFIG_ROOT` and the stack's units, environment
  files and target, with the timer and its service, both containers, the
  volume, the six networks and the unit files. It kept `.env`, the archive,
  the key file, the account and its image. A second purge found nothing to
  do.
- It found two faults, since fixed. `systemctl list-unit-files` exits 1 when
  nothing matches, which ended the check for leftovers silently. The run's
  record, made with `install -d -m 0700 /var/lib/selfhost-personal`, locked
  the account out of its own home, and so out of its Podman. The record now
  has a directory of its own, and `restore.sh`, here and on the apps VM,
  keeps that directory 0755 as it writes the marker of an unfinished
  restore, as `host-prep.sh` makes it.
- `make reinstall`, against stand-ins for `validate.sh`, `setup.sh`,
  `backup.sh` and `restore.sh`: from nothing it ran a backup, its drill, the
  purge and the install, cleared the record and named the archive for `make
  restore`. With the install failing, it kept the record and named the line
  to run again, `FROM=` that archive. A plain run was then refused. That
  line then ran with no new backup. `RESTORE=1` added the restore.
  `RESTORE=1` with `NO_BACKUP=1` and no archive was refused, and so was
  `make purge RESTORE=1`. The account's Podman answered throughout.

Not run: the whole of a host's own `setup.sh` after a purge, and a real
backup and restore.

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

## The firewall

### The firewall at a boot (2026-12-15)

In the sandbox's personal box, under systemd 257 as PID 1, installed from
nothing by `tests/sandbox.sh fresh` with its 13 steps passing, then kept.

- The firewall step had applied table inet personal, installed
  `/etc/nftables.conf` and enabled `nftables.service` with its drop-in,
  leaving the unit itself unstarted.
- The box stopped and started again, in a new network namespace.
  `nftables.service` ran at that boot and succeeded, the table was there,
  and `firewall.sh --check` found the table, the file and the unit as
  `.env` renders them.
- With the unit disabled, a boot loaded no table and the check failed,
  naming the table as not loaded. Enabled again, the next boot loaded it.

Not run: the VM's own boot (docs/gaps.md, item 41).

### A firewall file's own text held to its table (2026-11-30)

The check is the apps VM's, whose docs/records.md has the copy that failed
it by the table's name. Here the fixture's files passed.

### The IPv6 check through the VM's own firewall (2026-12-25)

This VM's table and `smoke.sh`'s lines, in the guest and beside the stand-ins
that the apps VM's docs/records.md describes under the same title.

- Under the table as it was before 2026-12-25 the check passed with Proxmox's
  firewall off as with it on. Under the table as it is, it fails without it,
  naming `vmbr0` and the LAN host, and passes with it. On a LAN with a
  multicast querier it does the same.
- Nothing else opened, with Proxmox's firewall off and each side told the
  other's MAC. A router's advertisement left the VM no address but its
  link-local one, and no default route. The LAN host opened none of the VM's
  13 ports over TCP and none of its datagrams arrived. The account that runs
  the stack opened none of the LAN host's, and nothing of its arrived.
- `validate.sh` failed the table as it was, and each of 17 faults planted in
  its template.

Not run: on the VM, or behind Proxmox's own firewall.

### Proxmox's firewall for this VM (2026-10-09)

`proxmox_firewall` printed byte for byte what the media VM's prints for the
same values, 31 lines with two resolvers, and refused a VM address that was
none. `validate.sh` walks the rendered rules.

Not run: the rules loaded on a Proxmox host (docs/gaps.md, item 12).

## The services

### Memory and disk (2026-10-09)

Idle with no data, two to four minutes after every service then in the
stack was healthy:

- Ghostfolio 400 to 436 MiB, Actual 48 to 240 MiB, linkding 151 to 178 MiB,
  Postgres 39 to 45 MiB, Wallos 15 MiB and Valkey 4 MiB, each under 0.5% of
  a core.
- After a first start, Postgres's tree under `CONFIG_ROOT` took 49 MB.

Inbox Zero's and openNutrition's are in their entries below. Not run: under
Podman. openGym and Nametag. On the VM. The stack's total and its images'
size as it stands now.

### Each container's account and limits (2026-11-16)

- Read from each container's `/proc` on 2026-10-09: Actual, Ghostfolio, its
  Postgres and Valkey ran as 2000 with no effective capability. Wallos's
  nginx master ran as root with its six capabilities and its php-fpm workers
  as 2000. linkding's supervisord ran as root with its five, and uWSGI and
  the task worker as 33. Every read-only root took.
- Each image's tasks, threads included, read six times over about half a
  minute on a test host with 4 vCPUs: Ghostfolio 11 at rest, its Postgres 9
  and its Valkey 8. Every service's limit is 2048 (docs/decisions.md).
  `validate.sh` failed with the limit taken out of `wealth.yaml`'s
  `x-hardening`, naming Ghostfolio, its Postgres and its Valkey.

Not run: on this VM, or under load.

### Each app's sign-in, without Authentik (2026-10-09)

- Actual's configuration resolved to `trustedProxies` the Pi, login method
  and allowed methods `openid`, token expiry `never` and user creation
  `login`. With no identity provider, `needs-bootstrap` read `bootstrapped:
  false`, the hazard `smoke.sh` fails.
- Ghostfolio's `/api/auth/oidc` answered 302 to `/application/o/authorize/`
  on `auth.<domain>`.
- linkding's `/oidc/authenticate/` answered 302 with PKCE and the redirect
  `https://links.<domain>/oidc/callback/`.
- Wallos, against a stand-in token and user-info server, offered Authentik
  alone. The first partner's sign-in linked the `wallos_account` claim to
  the household account, and the second's, with another `sub` and address
  and the same claim, signed in to that account. A missing claim was
  refused, and so was a posted password.

Not run: a sign-in through Authentik itself (docs/gaps.md, item 3).

### Actual 26.12.0 over 26.11.0's data (2026-12-02)

Under Docker 29.9.2 in place of the account's Podman, actual-server ran as
2000:2000, read-only, with every capability dropped, against a stand-in
OpenID provider.

- Under 26.11.0 from an empty `/data`, alice signed in as owner and
  administrator, and bob and `actual-bot` as ordinary users. Alice made a
  budget through the 26.11.0 API, which the bot could not see until she
  granted it access, then wrote to.
- 26.12.0 over that `/data` was healthy in 1.6 s, with its two migrations
  applied, the rest of `.migrate` kept and OpenID alone in
  `needs-bootstrap`. The three sessions were valid with their roles, and a
  request with no token answered 401. A password sign-in and
  `/account/bootstrap` were refused, and a new sign-in made an ordinary
  user. The bot wrote through the 26.12.0 API to its 26.11.0 copy, and its
  token stayed valid after that API's `shutdown`.
- The API keys: bob's request for one to alice's budget was refused
  with a 403. Alice's was made (201) and stored as its SHA-256 alone.
  It listed that budget and nothing else. A key the bot made for the
  budget it had been granted was refused once alice took the access
  away, and stayed refused when she gave it back. Alice's own, revoked,
  answered 401. No session's token and no key was in the server's log.
- Back to 26.11.0 over that data, it refused to start,
  `Missing migration file: 1793059200000-create-api-keys.js`. With the three
  tables dropped and the two entries taken out of `.migrate`
  (docs/06-household.md, section 9), 26.11.0 started with its 8 migrations.
  26.12.0 started after it and applied both again.
- With `ACTUAL_HOSTNAME` unset, on a kernel without IPv6, 26.11.0 logged
  `Listening on :::5008...` and exited 0, and 26.12.0 logged `Listening on
  0.0.0.0:5008...` and was healthy.

Not run: a disabled user's key and a switched login method, which were read.
On this VM.

### Ghostfolio (2026-12-22)

3.108.0, on 2026-12-22, read against 3.106.0 through 3.107.0. It adds a
scratchpad to each account, offered only with experimental features and to
the MCP server, which the stack keeps off, and moves the administrator's
controllers to another folder with their routes as they were. `main.ts`, the
auth, user and users controllers, the property and configuration services
and `createUser` are as they were. On Podman 4.9.3, in a pod with Postgres
19.0 and Valkey 9.2.2, as 1000:1000 on a read-only root with no capability
and the stack's settings: 3.106.0 made its 134 migrations on an empty
database, and its health answered 200 in 26 seconds. The anonymous sign-up
made the first account. 3.108.0 over that database applied its two, the
scratchpad's table and its scope for MCP accesses, and answered in 8
seconds. That account's session read its user, the users and the admin page,
200 each, and the scratchpad was refused 403. `/mcp` answered 404, and the
permissions offered OpenID and sign-up and no token sign-in.

On 2026-12-18, 3.106.0, taken before the three days the estate waits,
removes three routes deprecated since 3.96.0: `api/v1/admin/user`,
`api/v1/user/:id` and `api/v1/user/:id/access-token`. The administrator's
token for any account is made at `api/v1/users/:id/access-token`, which the
gateway did not refuse until this move. On Podman 4.9.3, in a pod with
Postgres 19.0 and Valkey 9.2.2 at their pins, Postgres through the estate's
`start.sh`, as 1000:1000 on a read-only root with the stack's settings: it
applied 134 migrations to an empty database, and its health answered 200 in
12 seconds. Its permissions offered OpenID and sign-up and no token sign-in.

- The anonymous sign-up made the first account, an administrator, with a
  token and a session. With that session,
  `POST /api/v1/users/<id>/access-token` answered 201 with a new token, and
  `POST /api/v1/user/<id>/access-token` 404. Without a session, the
  administrator's route and the account's own answered 401.
- `GET /api/v1/admin/user` answered 404, and `GET /api/v1/users` 200.
- `smoke.sh`'s count found 1 of 1 accounts holding a token.
- `auth.controller.ts`, `auth.service.ts`, `auth.module.ts`, the property
  and configuration services are as they were. `main.ts` changes only how
  it reads `HOST` and `PORT`, and `createUser` still gives a new account
  USD, `DEFAULT_CURRENCY`. Neither the sign-in nor `wealth.sh` was run
  again.

3.104.0, on 2026-12-11, on this test host's Podman 4.9.3, as root rather
than under the account's systemd: Ghostfolio, its Postgres 19.0 and its
Valkey 9.2.2 with the stack's flags, addresses and settings, from the
fixture's `.env`, and `scripts/wealth.sh` and `smoke.sh`'s Ghostfolio checks
from this tree, their helpers pointed at root's Podman and the script's
restart at `podman restart`. A stand-in for Authentik answered its three
endpoints at `auth.${DOMAIN}` over TLS under a test CA, given to Ghostfolio
alone through `NODE_EXTRA_CA_CERTS`, and a client in Python played the
browser, asking port 3333 where the gateway would. Ghostfolio reached
nothing else.

- 3.103.0 from empty, with 134 migrations: `wealth.sh` added AUD and
  restarted Ghostfolio, and a second run changed nothing. A sign-in through
  the stand-in returned to `/en/auth/<JWT>`, whose JWT signed in the
  OpenID account it made, an administrator as the first. The next run gave
  it AUD and moved its first account to AUD, a further run changed nothing
  and `smoke.sh`'s three checks passed.
- 3.104.0 over that database: healthy after 5 seconds, on Node 22.24.0, with
  no migration to apply. The same sign-in began by setting `oauth_state`,
  HttpOnly, Secure and SameSite Lax under `/api` for ten minutes, and the
  callback returned to `/en/auth#code=<login code>`, relative and with
  nothing in the path. `POST /api/v1/auth/oauth/exchange-code` with that
  cookie answered 201 with a session that signed in the account 3.103.0 had
  made. Without the cookie, with another browser's or with the code altered,
  it answered 403. The same code from the same browser was taken again
  within its five minutes. A callback without the cookie returned to
  `/en/auth` alone and asked the stand-in for no token. `wealth.sh` changed
  nothing and the checks passed.
- With MCP off, `/mcp` and both OAuth discovery documents answered 404, and
  so did the new consent and preview routes, to the signed-in session with
  well-formed bodies, and no access was made. Their page,
  `/en/oauth/authorize`, carried `X-Frame-Options: DENY` and
  `frame-ancestors 'none'`.
- The sign-in begins and returns at `/api/auth/oidc` and
  `/api/auth/oidc/callback`, with no version, and `/api/v1/auth/oidc`
  answered 404, so the gateway's `validate.sh` now asks its routers for
  those paths and for the exchange.
- Each stop took two seconds and ended 0.

The runs below were made on 3.103.0 and earlier, on 2026-12-06 in the
sandbox's personal box on Podman 5.4.2 under the account's systemd, with
Postgres 18.7 and Valkey 9.2.1, unless they say otherwise.

- 3.102.0 from empty, with 133 migrations: `wealth.sh` added AUD and
  restarted Ghostfolio, and a second run changed and printed nothing. Two
  accounts made by the anonymous sign-up, which calls the same `createUser`
  as a first sign-in through Authentik, were given AUD as their base
  currency and their first accounts moved to it. `smoke.sh`'s checks then
  failed naming the 2 of 2 accounts holding a security token, which the
  sign-up hands its maker, and passed once the remedy in
  docs/05-operations.md cleared them.
- 3.103.0 over that database: healthy after its unit's restart, with 134
  migrations, the new one a column on `Access` for the hash of the refresh
  token that MCP's OAuth issues. The accounts kept AUD and held no token,
  `wealth.sh` changed nothing and the checks passed. An account the sign-up
  made then was moved to AUD by the next run, and a second run changed
  nothing.
- With MCP off, `/mcp`, both OAuth discovery documents and the token route
  answered 404, and a made-up security token was refused, 403.
- On 2026-12-04, against 3.102.0 under Podman 4.9.3, as 2000:2000 with a
  read-only root and no capability: Ghostfolio from empty gathered rates for
  USD and USX alone. Each account the sign-up made had no base currency, so
  USD, and a first account in USD, and the first was an administrator. The
  script left the account of a user holding a balance of 100, a user's two
  accounts, an account with an activity and the base currency of a user who
  had chosen EUR. With `CURRENCY` USD, nothing moved and no currency was
  added.
- On 2026-12-04, with sign-up switched off in the admin page, `smoke.sh`'s
  check failed naming it, and a sign-up was refused, 403. The script turned
  it on. Ghostfolio refused sign-ups until it read its settings again, then
  took one 65 seconds later, 201, and the check passed. With the setting
  absent, as on a fresh install, the script left it absent and a sign-up was
  taken. With `CURRENCY` unset, or with the database stopped, it ended 1
  with one message naming each.
- `smoke.sh`'s count of accounts holding a security token found 15 of 15 on
  2026-12-04, each made by the anonymous sign-up. On 2026-11-30, against
  3.101.0's database, it found none of 2 OpenID accounts, "1 of 2" once a
  token was given to one and none of 2 once the remedy cleared it. With the
  database stopped it said NOT checked.

The run of 2026-12-04 found three faults in the script, since fixed: it
wrote the sign-up setting where none was, which Ghostfolio already reads as
on, it did not say that Ghostfolio takes up to a minute to read the change,
and with `CURRENCY` unset it blamed the database.

Not run: a sign-in through Authentik (docs/gaps.md, item 3), for which the
stand-in stood. The sign-in through the gateway in a browser, which carries
the cookie and the fragment. 3.104.0 from an empty database, whose 134
migrations are 3.103.0's. The timer that runs the script. On this VM.

### Wallos (2026-12-18)

On 2026-12-18, 6.2.0, read against 6.1.1 and taken before the three days
the estate waits for a release. It adds `api/users/register.php`, a
registration through the API that the page's now shares, and says in the
API's sign-in options whether the server has any account. `startup.sh`,
`login.php`, `api/users/login.php`, `includes/local_password.php` and the
icon search are the same. Built here from `tools/wallos` under Podman
4.9.3 and run from empty with the stack's flags, its settings from the
fixture's `.env` and `ip_unprivileged_port_start` at 0, it applied its
migrations to 000078, and `health.php` answered 200 in 2 seconds.

- With no account, `login.php` sent a stranger to `registration.php`. The
  sign-in options offered no registration and no password, naming
  Authentik and `no_users` true, and the new endpoint refused a
  registration with `password_login_disabled`.
- `wallos.sh` registered `household` and keyed it to the claim, and a
  second run changed nothing. The account held no local password and was
  the only one.
- Then `login.php` answered 200 with no password field and a link to
  Authentik, `registration.php` sent a stranger to `login.php`, and the
  API refused a password sign-in and a registration alike, each with
  `password_login_disabled`. `smoke.sh` now asks the new endpoint too.

On 2026-12-11, 6.1.0, on this test host's Podman 4.9.3, as root rather than
under the account's systemd: Wallos with the stack's capabilities and flags,
its settings from the fixture's `.env`, and `ip_unprivileged_port_start` at
0 as the estate's Podman settings set it, with `scripts/wallos.sh` and
`smoke.sh`'s Wallos checks from this tree, their `lib.sh` pointed at root's
Podman. Both images were built here from `tools/wallos`, 6.0.1's from the
tree before this move. The containers had no proxy and no IPv6.

- Both images passed their own build's checks.
- 6.0.1 from empty: 77 migrations. `wallos.sh` registered `household` in
  AUD and keyed it to the claim, and a second run printed its closing line
  alone. The sign-in page had no password field, a password posted to
  `login.php` signed nobody in, `api/users/login.php` answered
  `password_login_disabled` to JSON and to a form, and the throttle counted
  none of them.
- 6.1.0 over that database: healthy after a second, with no migration to
  run. The account kept its claim and its mark, `wallos.sh` changed nothing,
  the refusals were as on 6.0.1 and `smoke.sh`'s five Wallos checks passed.
- 6.1.0 from empty: before any account existed, `login.php` sent a
  stranger on to `registration.php`, which answered 200, and the API's
  sign-in options, which from 6.1.0 offer registration on a server with no
  account, offered none while password sign-in is off
  (`includes/registration_offer.php`). `wallos.sh` made the account as on
  6.0.1, and `registration.php` then sent a stranger to `login.php`. The
  account took the settings row the migrations make, so the logo
  backgrounds that 6.1.0 removes for a new account are kept for it.
- With `OIDC_DISABLE_PASSWORD_LOGIN` false, `smoke.sh` failed the page for
  its password field and the API for answering `invalid_login`.
- `startup.sh`, `login.php`, `api/users/login.php`,
  `includes/local_password.php`, `health.php` and nginx's site are the same
  in both images, so the citations hold at 6.1.0. Each start moved nginx to
  IPv4 alone, and each stop took half a second.
- The release check now asks api.github.com through `wallos_http_get`,
  which, like every request Wallos makes from 6.1.0, takes a proxy only
  when one is configured. The stack configures none.

The runs below were made on 6.0.1 and earlier, on 2026-12-09 in the
sandbox's personal box on Podman 5.4.2 under the account's systemd, unless
they say otherwise.

- On 5.13.1, from empty with `household` made by `wallos.sh`, two
  subscriptions and three weekly cost records were written to its
  database. One subscription was monthly from 31 January and next due on
  28 February, filed under No category and Entertainment, and two of the
  records fell on one day. Its `crond` read the 11 jobs twice, from its
  crontab and from the same file in `/etc/cron.d`.
- 6.0.1 over that data: healthy after its unit's restart, with 77
  migrations. 0075 anchored the first subscription to 31 January and the
  other to its next payment, 0076 added the table for the phone app's
  sign-in codes, 0077 dropped No category from the first, leaving it in
  Entertainment alone, and 0078 kept the later record of that day.
  `/etc/cron.d` was empty and the crontab held each job once. The account
  kept its id, its key and its mark. `wallos.sh` changed nothing, and the
  checks passed, the API's refusal among them.
- At 5.13.0 on 2026-12-04, under Podman 4.9.3: the profile page, as the
  couple's session saw it, said the password is managed by the identity
  provider and offered no password field. Without the script's mark it asked
  for the current password, which nobody holds. An account registered first
  in a browser, in EUR, was keyed and left as it was. A second account
  beside the couple's was named as one no sign-in reaches, the script ending
  0 while `smoke.sh` failed counting two. Both keyed to the claim: it ended
  1 naming both. The first keyed to another claim: it ended 1 naming it, and
  once every key was cleared with docs/05-operations.md's command, keyed it
  again. It ended 1 without making an account, naming the fault each time,
  with `CURRENCY` XYZ, the container stopped, Wallos's nginx stopped and its
  database read-only to Wallos, whose registration then answered 200. With
  `CURRENCY` unset it ended 1 naming it.
- The logo search, run by PHP's command line in the image on 2026-11-03,
  took every picture from `raw.githubusercontent.com`.
- A subscription's name set in the database to
  `<img src=x onerror=alert(1)>`, as a payload stored past the form would
  be, ran in Chromium on 5.10.2's subscriptions page, and showed as text on
  5.10.4's (2026-11-03). With password sign-in off, the list endpoint
  refused an anonymous request with a 401.

Not run: a sign-in through Authentik (docs/gaps.md, item 3), whose claim the
stand-in of 2026-10-09 covers. The phone app's sign-in through the browser.
With IPv6 (docs/gaps.md, item 6). A logo search from a browser behind the
gateway. On this VM. 6.1.0 under Podman 5.4.2 and the account's systemd, or
over a database holding subscriptions.

### Valkey (2026-12-22)

On 2026-12-22, 9.2.2 rebuilt on 2026-12-21 on Alpine 3.25.1, with the flags
and password Ghostfolio's and Inbox Zero's stacks give it, as uid 1000 on a
read-only root with no capability: healthy within a second, with a key set
and read with the password. A request with no password was refused as
`NOAUTH` and one with a wrong password as `WRONGPASS`.

On 2026-12-09, 9.2.2 as the stack runs it, as uid 1000 on a read-only root
with no capability: healthy after half a second, a key set and read with the
password and refused without it.

Not run: beside Ghostfolio or Inbox Zero, under the stacks' units.

### PostgreSQL 19.0 (2026-12-07)

19.0 beside 18.7, each from empty as the stacks run it, as uid 1000 with no
capability and its volume on `/var/lib/postgresql`, with each app's pinned
image against it under Podman 4.9.3.

- Ghostfolio 3.103.0 applied 134 migrations, made 22 tables and answered its
  health check under both.
- Inbox Zero 2.30.0, upstream's image started as the estate's build starts
  it, applied 213 migrations and made 65 tables and 224 indexes, their
  columns alike under both. Its deep health check answered
  `database: healthy`.
- Nametag 0.69.0 applied 36 migrations, made 39 tables and was healthy in 10
  seconds on 18.7 and 7 on 19.0. Each Postgres logged one error,
  `relation "users" does not exist`, from a query Nametag makes before it
  migrates.

- A 19.0 dump, read as the drill reads it, parsed with 19.0's `pg_restore`
  and with 18.7's: 19.0 writes archive format 1.16, as 18 does, and the
  same opening settings.

- On 2026-12-08, the tag's rebuild (`sha256:5486f5ec5895` in
  `sha256:cac45fb483ca`'s place) opened data the build before it made: a
  table of 20,000 rows, each name with a non-ASCII letter, and its index
  read back whole, the index's check with `amcheck` clean and no
  collation warning. openNutrition 0.3.1 applied its 19 migrations on it
  (openNutrition, below). On 2026-12-11 the tag's index moved to
  `sha256:5ff02674c0b2` for a riscv64 rebuild alone, and its amd64 image is
  the same files, layers and creation time.

Not run: on the VM, or a dump from 18 restored into 19.

### Postgres's start script (2026-12-25)

`config/static/postgres/start.sh`, the entrypoint of every Postgres here, on
19.0 (`sha256:6b82e2d3451f`) under Podman 4.9.3 on a 16 GB machine.
`../tests/postgres.sh` repeats what the script does with a cluster that was
never finished, a finished one and one it refuses, in each stack's own
arguments.

- On the script and the stacks as they were before, 18 of that test's 43
  checks failed. A first start was killed at five moments, and the next one
  ended at `could not find the database system` where initdb had written no
  control file, and refused every connection for want of
  `global/pg_filenode.map` where it had written little more. Where initdb had
  ended, and where the image was part way through `CREATE DATABASE`, the
  server said it was ready and that the app's database does not exist. Six of
  the seven health checks passed on the image's temporary server, all but
  Dispatcharr's, which asked over TCP already.
- Under strace, initdb synced `pg_hba.conf`, and the image then added its last
  line to it and synced nothing. The script synced that file, renamed
  `docker.making` and synced the folder above, in that order, before the
  server started.
- `pg_controldata` gave 13739 as the next OID of a cluster whose first start
  was killed in the temporary server, and still did after three more starts
  and kills and after 15 seconds of an eager autovacuum. It gave 16385 once a
  database was made. `vacuumdb --all --analyze` run by hand in the unfinished
  one took it to 16408, so the script leaves such a one where it is.
- On 2026-12-09, as uid 1000 with no capability, a read-only root, tmpfs at
  `/tmp` and `/var/run/postgresql`, its volume on `/var/lib/postgresql` and
  `PG_MEMORY_PERCENT` 4, it logged `16087 MiB, 4% planned for: shared_buffers
  160MB, effective_cache_size 482MB, maintenance_work_mem 64MB, work_mem
  4MB`. Postgres reported each, with `wal_compression` lz4,
  `checkpoint_timeout` 15 minutes, `random_page_cost` 1.1 and `jit` off.
- Its measurements under load ran on the gateway's copy, the same file
  (gateway/docs/records.md, PostgreSQL 19 on the Pi), and a stack step's
  repair of an unfinished cluster on the media VM's (media/docs/records.md,
  Jellystat's Postgres, left unfinished).

Not run: on the VM, under a memory limit or through a power cut, for which a
kill and the trace stand in.

### openGym (2026-12-24)

openGym 1.4.6's server and web container on their pinned images under the
account's own Podman 5.4.2 in the sandbox's personal box, each started with
the arguments its unit gives it but the pids limit, which the box's cgroup
lacks, the server also trusting the run's CA. In front of it, the sandbox's
gateway box: Authentik 2026.11.0 with the gateway's blueprint, and the
gateway's own rendered routes and forward authentication on its pinned
Traefik, CrowdSec's plugin left out and a certificate from the run's CA in
place of Let's Encrypt's. A link between the boxes stood in for the LAN, and
the namespace's table was loaded as rendered. Chromium, on the gateway box's
network, signed each account in by password and a code from its
authenticator app, and made passkeys with a virtual authenticator.

- A member of `personal` passed forward auth, and openGym offered **Sign in
  with Authentik** and **Admin? Use your passkey**. The server made its code
  exchange from its fixed address and made a profile at that first sign-in,
  keyed on Authentik's issuer and hashed subject. It held no e-mail address,
  as Authentik's mapping marks it unverified, and was no administrator. Its
  session cookie was `__Host-gymsid`, secure and HTTP only, and a new
  browser came back to the same profile.
- An account outside `personal` was refused at forward auth and at openGym's
  client asked directly. Let past Authentik by planted bindings, removed
  after, it was refused by openGym itself, `group`, with no profile and no
  session. With the server's address taken out of the namespace's exception
  for the Pi's 443, a member's sign-in ended `provider` with no session, and
  with it put back, signed in.
- `make smoke`'s four checks of openGym passed, beside failures for the
  services not running. With `OIDC_ONLY` off, its check of Authentik alone
  failed, and with the exception taken out, its check of Authentik's
  discovery. Its control probe could not reach the internet from the
  isolated box, so there its check that the server cannot reach the internet
  showed only the box's isolation.
- Two profiles made by passkey as before 2026-12-04, with the sign-in
  through Authentik off and sign-up open. Under the stack's settings with
  both IDs in `OPENGYM_ADMIN_UIDS`, **Admin? Use your passkey** signed each
  in as an administrator. **Settings > Account > Sign in with Authentik**,
  then **Confirm with a passkey**, asked for the passkey and went to
  Authentik.
- Each link failed while its Authentik account held another profile: "That
  Authentik account is already linked to another profile here." One account
  held the profile made at its first sign-in above. The other held an empty
  one, made by a stray first sign-in through Authentik, and once an
  administrator had deleted it in the admin dashboard, the link went
  through.
- With the IDs taken out, the linked account signed in through Authentik to
  its old profile, no longer an administrator, and its passkey was refused,
  `oidc-only`. A passkey whose signature counter went back, a copy of its
  key from before its last use, was refused as well.
- `recover.js` in the server's container gave an administrator's profile
  with no link a code, good once for a day, and signed it out everywhere.
  The sign-in screen had no **Lost access?**: with Authentik the only way
  in, it offers Authentik and an administrator's passkey alone.
  `https://gym.home.fixture.test/?link=` and the code opened the code's
  sheet, naming the profile, and **Create passkey** signed the device in
  with a new passkey.
- On 2026-12-24, the server's and web container's builds of 1.4.7 from the
  same commit, 30ae44c5, under Podman 4.9.3, taken before the three days the
  estate waits. Each moves Alpine's packages alone: the server's to Alpine
  3.25.1 with apk-tools 3.0.15 and BusyBox r13, the web container's to
  apk-tools 3.0.15 and BusyBox r35. As 1000 with a read-only root and no
  capability, the server listened on 3000 and the web container served `/`
  with 200. Not run: the web container's path to the server.
- On 2026-12-14, the server and web container 1.4.6 from empty, then 1.4.7
  over its `/data`, under Podman 4.9.3 as 1000 with a read-only root, no
  capability and the stack's settings, taken before the three days the
  estate waits. 1.4.7 answered `/api/health` through nginx in a second, `/`
  200 and `/api/tokens` 404. The server stopped in 0.4 seconds with its init
  and without one, as 1.4.7 handles SIGTERM itself. Read, not set:
  `REAL_IP_FROM`, new in the web container, which takes the visitor from
  `X-Forwarded-For` when a listed proxy connects. The address the account's
  relay shows nginx on the VM has not been measured, so a listed address
  could name no proxy at all.
- On 2026-12-04, the server 1.4.5 from empty, then 1.4.6 over its `/data`,
  as 2000 with a read-only root and no capability: healthy in 6 seconds.
  With the stack's settings, `GET /api/tokens`, `POST /api/tokens/revoke`,
  both OAuth discovery documents and `POST /api/oauth/register` answered
  404, and a gzipped `PUT /api/data`, new at 1.4.6, was refused without a
  session, 401. With 1.4.6's own defaults the two token routes answered 401,
  present and asking for a session, and with `MCP` on as well the discovery
  documents answered 200.
- On 2026-12-04, the web container 1.4.6 before the stack's server:
  `/api/health` and the app answered 200 through nginx, and `/api/tokens`
  404. Its new start step found no IPv6 and left nginx on 8080 alone.
- In Chromium with a virtual passkey, on 2026-11-06: a profile made on
  1.4.3, a workout and a weigh-in saved, then both containers recreated on
  1.4.4. The records read back and `/api/me` answered 401 once signed out.
  The passkey then signed in again. No host but the page's own was asked.
  The server found no name to resolve, a fetch to the internet failing
  `EAI_AGAIN`. A made-up watch code answered 400, and with
  `OPENGYM_INVITE_ONLY=1` a profile with no code 403.

Not run: openGym on the VM, behind the gateway's wildcard certificate and
CrowdSec, or with IPv6 (docs/gaps.md, item 6). Its backup and restore, and
its memory under use (docs/gaps.md, item 39).

### Inbox Zero (2026-12-02)

Under Docker on its pinned images, the stack's settings and the fixtures'
domain, as uid 2000 on read-only roots with no capability.

- The image built from upstream's 2.30.0 in 66 seconds, with all eleven page
  settings decided in the Dockerfile. A copy whose list left one out failed
  the build, naming `NEXT_PUBLIC_BASE_URL`, and so did an origin over plain
  HTTP. The helpers' 20 tests pass in the build.
- The app applied 213 migrations in 9 seconds, then served. Its health
  answered `database: healthy`, and Google's sign-in began with the
  redirect URI `https://inbox.fixture.test/api/auth/callback/google` and
  the scopes `gmail.modify` and `gmail.settings.basic`. The webhook refused
  a wrong token with a 403, and the scheduled routes refused a missing
  secret with a 401. With the ten unused features off, the external API
  answered 400 and follow-up reminders answered that they are disabled.
  Microsoft's sign-in was not offered.
- The bridge: the real `@upstash/redis` 1.38.0, the release Inbox Zero
  bundles, ran 19 checks through it against Valkey 9.2.1, among them the
  OAuth lock's `set` with `ex` and `nx`, scripts loaded on `NOSCRIPT`,
  pipelines, transactions and 2 MB values, with `FLUSHALL`, `CONFIG` and a
  wrong token refused. It found that the bridge sent `HGETALL`'s reply as
  null, since fixed and tested.
- The relay, against a stand-in for Google's token endpoint and Pub/Sub
  under a test CA: one token, the notification pulled, posted to the webhook
  and acknowledged.
- Faults planted at run time, each caught: Pub/Sub refusing the pull, a
  wrong verification token, a key Google does not hold, a key naming another
  token endpoint, Valkey stopped and a database that refused the app's
  password.
- `make inbox` through a terminal, with a stand-in for `setup.sh`: a bad
  address or client ID was asked for again and neither secret reached the
  screen. `.env` gained each value with the profile on. `OFF=1` took the
  profile out and kept the values. With values lacking and no terminal it
  refused, naming them.
- `scripts/inbox-google.sh` against a stand-in for gcloud made everything
  and wrote a key only its owner reads. It kept that key on a second run,
  and refused an existing file and a malformed project ID.
- Idle, the app took 491 MiB, its Postgres 55 MiB and Valkey 4 MiB. The
  bridge and the relay took 20 MiB each, and no container ran more than 12
  processes.
- On 2026-12-25, in the image under root's Podman 4.9.3, the bridge answered
  `GET //` with a 405 and stayed up, where that request had ended it, and
  the relay ended 0.87 s after `podman stop`, where it had been killed after
  10.57 s.

Not run: these units under the account's own Podman. Google itself
(docs/gaps.md, item 45). The gateway's refusal through a running Traefik,
which its validate reads from the routers alone.

### Inbox Zero's sign-in through Authentik (2026-12-15)

Under Podman, on the image built from the stack's Dockerfile for
`https://inbox.fixture.test`, with Postgres 19.0: first against a stand-in
for Authentik's OpenID provider at its `/application/o/inbox-zero/` paths,
then against Authentik 2026.11.0 on its pinned image, given the gateway's
`access.yaml` alone. Chromium drove the pages and signed in by password.

- The image built with the helpers' 26 tests passing, six of them the
  sign-on helper's, and with upstream's own `pg` 8.20.0 loaded by it.
- The first start wrote Authentik's client. A user added to the database
  between starts had no subject until the next start gave it one, as
  `partner.b@fixture.test` for `Partner.B@fixture.test`, and the start after
  that logged
  `[sso] Authentik's client unchanged, 1 account(s) given its subject`.
- With no session, `/` and `/login` answered 307 to
  `/estate/sign-in.html`, `/?x=1` kept its query, and `/login?error=sso`
  served upstream's page. With a session cookie, `/` went to `/automation`,
  as upstream sends it.
- Against the stand-in, from `/` and from `/login?next=%2Fautomation`, the
  page asked for client `inbox_zero` with the scopes
  `openid profile inbox_zero` and PKCE, came back through
  `/api/auth/sso/callback/authentik` signed in and landed on
  `/connect-mailbox`. Its "Add Google" went to Google's consent with the
  redirect URI `https://inbox.fixture.test/api/google/linking/callback`,
  offline access and the consent prompt. Refused, each with its own error:
  an existing account's sign-in before the start gave it a subject
  (`account not linked`, then signed in after a restart), a sign-in without
  the claim (`missing_user_info`), an address `INBOX_ZERO_ALLOWED_EMAILS`
  does not list (`signup_not_allowed`) and a wrong client secret
  (`token_response_not_found`).
- Authentik's worker applied the blueprint to an empty database, and the
  client read back as it is declared: confidential, `inbox_zero`, a strict
  return to `https://inbox.fixture.test/api/auth/sso/callback/authentik`,
  its three mappings, the self-signed key and the secret from the worker's
  environment. Through it, a partner whose account Inbox Zero held before
  signed in to that account, and another to a new one, each going on to
  Google's consent. An account not vouched for ended `missing_user_info`,
  one vouched for but not listed ended `signup_not_allowed`, and Authentik
  itself refused an account outside `personal`.
- As an upgrade, Authentik converged on the previous blueprint, Inbox
  Zero's forward auth under the name Inbox Zero, then applied this one by
  itself 20 seconds after it was written over the file. The old provider
  went, the forward auth was `Inbox Zero forward auth` on the hidden
  application `inbox` and still on the embedded outpost, and the client
  took the name. With the new secret, Inbox Zero's start wrote the client
  again and the first partner signed in to the same account.
- It found one fault, since fixed. Better Auth lets one address start three
  sign-ins in ten seconds and answers the fourth 429 with
  `X-Retry-After: 10`, which left the page offering Google. The page now
  waits that long and says so. Run again, it signed in at its second try.
- `smoke.sh`'s queries read the client's issuer and ID back, and counted 0
  unlinked accounts, then 1 with the added user, then 0 after a restart.
- The gateway's validate found the seven OpenID clients returning here,
  Inbox Zero's among them, each secret derived from this `.env`'s seed.
- `validate.sh` with eight faults, each in a fresh copy, each failing and
  named: another application's issuer and scopes asking for `email` in
  place of `inbox_zero`, both caught here and by the gateway's run, the
  client ID left out of `.env`, the stack without Authentik's address in
  `extra_hosts`, the gateway's client returning to another path, its routes
  without the refusal of the plugin's registry or refusing all of
  `/api/auth/`, and `tools/sso-secret.py` without the client.

Not run: the gateway's routes, forward authentication and certificate in
front, and Authentik's second factor and look, which the run left out.
Google's consent and the linking's return (docs/gaps.md, items 3 and 45).

### Nametag (2026-12-22)

On 2026-12-22, under Podman 4.9.3 beside Postgres 19.0, with the settings
`stacks/circle.yaml` gives them, as the stack's account on a read-only root
with no capability.

- 0.69.0 from an empty database applied 36 migrations, was healthy in 6
  seconds and stopped with exit 0. 0.70.0 over its data found no migration
  pending and was healthy in 6 seconds. 0.70.0 from an empty database
  applied the same 36 and was healthy in 5.
- At 0.70.0, `/api/health` reported its database connected, and
  `/api/auth/providers` listed `oidc` alone, named Authentik. The scheduled
  geocoding call answered 401 without the secret or with a wrong one. With
  it, the call answered 200, reporting geocoding off. 0.70.0's one change is
  a second geocoder, Photon, chosen by `GEOCODER_PROVIDER`.
  `DISABLE_GEOCODING` still keeps either from being asked.
- From empty, Postgres logged one error, `relation "users" does not exist`,
  from the query Nametag makes before it migrates, as at 0.69.0.

On 2026-12-02, under Docker with Postgres 18.7 and the settings
`stacks/circle.yaml` gives them, as the stack's account on a read-only root
with no capability.

- 0.68.0 from an empty database applied 35 migrations and was healthy in 16
  seconds. 0.69.0 over it applied its one new migration and was healthy in 3
  seconds. Stopped in 0.17 s with exit 0 and started again over its data, it
  was healthy in 4 seconds with no migration pending. 0.69.0 from an empty
  database applied 36.
- At each version, `/api/health` reported its database connected and
  `/api/auth/providers` listed `oidc` alone, named Authentik. Password
  sign-in was off. A password sign-up and a reset answered 403, and a
  password posted through NextAuth's own sign-in was refused. The scheduled
  calls answered 401 without the secret and with a wrong one, and 200 with
  it.
- Behind one proxy, the address Nametag recorded for a request was the last
  in `X-Forwarded-For`, the one Traefik writes.
- `make circle` through a terminal, with a stand-in for `setup.sh`: the
  secret did not reach the screen, and `.env` gained it, the client's ID and
  the profile, keeping its mode, 600. With no terminal it refused, naming
  what to copy. `OFF=1` took the profile out and kept the secret.

Not run: the units under the account's own Podman. A sign-in through
Authentik (docs/gaps.md, item 3). Mail.

### openNutrition (2026-12-08)

openNutrition 0.3.1 and its seed on their pinned images, with Postgres
19.0, as `stacks/nutrition.yaml` runs them, beside openGym 1.4.6's server
at its fixed address, under Podman 4.9.3 in a test host.

- Postgres was ready in 4 seconds. The app applied 19 migrations of 19,
  `pg_trgm` 1.6 among them, and was healthy in 3 seconds, as the stack's
  account with no effective capability.
- The seed loaded 363 USDA foods and 14 NIH supplement labels in 2
  seconds. Run again, it left 363.
- The first account was made its admin, 201, and a sign-up after it
  without an invite was refused, 403 `invite_required`. The admin's
  invite, 201, ran 7 days, made the second account, 201, and was refused
  when used again, 403 `invite_invalid`. The session's cookie was
  `on_session`: `Secure`, `HttpOnly`, `SameSite=Lax` and 30 days.
- A pairing code of 8 characters, `summary:read` and 10 minutes. A
  preflight from openGym's origin answered 204 with that origin allowed,
  and from another 204 with none. A wrong code answered 401 with openGym's
  origin, the code 200 and a second redeem 401. The summary answered 200
  with the token and 401 without it, and the token on `/api/v1/me` and the
  diary 403.
- Asked directly from one address, the redeem answered 429 past its limit,
  but with a new `CF-Connecting-IP` each time it was never limited.
  Through Traefik v3.8.1 with `security-headers` as rendered, 10 wrong
  codes answered 401 and the next 429. With the header's removal taken
  out, 12 wrong codes with new values each answered 401. New values of
  `X-Forwarded-For` and `X-Real-IP` were limited either way.
- Linked to openGym's server at `http://172.29.6.10:3000`, from a pairing
  code that server made for a test profile, openNutrition kept the session
  in `opengym_links` in plain text. Another address over plain HTTP was
  refused, 400 `invalid_url`. Two weigh-ins saved in openGym were both
  imported at the next sync.
- Stopped in 0.49 s with exit 143 and started over its data, it was
  healthy in 1 second with no migration pending. In memory the app took 83
  MB, its Postgres 37 MB and openGym's server 39 MB. The database's data
  took 67 MB.
- openGym's server stopped in 10.4 s without an init, waiting out Podman's
  ten seconds for `SIGKILL`, and in 0.4 s with one.
- `smoke.sh`'s six checks of openNutrition passed. Each fault planted
  failed its line: registration open with another origin answered, the
  seed's rows gone and a migration's row gone.
- `validate.sh` with nine faults, each in a fresh copy: the gateway's
  refusal removed, its route for openGym's web app on forward auth or
  widened to a prefix, the access log on, either half of the firewall's
  fence for openNutrition's address on `pers-gym` gone, registration open,
  an AI provider with its key, and a database password that differs. Each
  failed, naming its fault.

Not run: on the VM, behind the gateway's Authentik, wildcard certificate
and CrowdSec, or with the phone apps (docs/gaps.md, item 50).

### openNutrition 0.3.3 over 0.3.2's data (2026-12-14)

Both on their pinned images with Postgres 19.0 and the stack's settings,
under Podman 4.9.3 in a test host, each as the stack's account on a
read-only root with no capability, taken before the three days the estate
waits for a release.

- 0.3.2 from empty applied 22 migrations, answered its health check in a
  second and stopped with exit 143. 0.3.3 over its data added no migration,
  as it brings none, and answered in a second. It stopped in 0.3 seconds
  with exit 0, as it now closes the database on SIGTERM.
- The seed of 0.3.3 loaded 363 USDA foods and 14 NIH labels, and run again
  left 363. The first sign-up on the empty server made the admin, and a
  second with no invite was refused, 403 `invite_required`. A search
  without a session answered 401.

Read, not run: a token a member makes in Settings now takes only
`summary:read` and `coach:read` (`SELF_GRANTABLE_SCOPES` in
`src/modules/integration/service.ts`). With `INTEGRATION_ORIGINS` and
`OPENGYM_URL` both unset, 0.3.3 allows every http(s) origin on the pairing
code and the summary (`originAllowed` in `src/server/http.ts`, unchanged
since 0.3.2). `validate.sh` asks for both. Its other changes, a compact
overview, a tour, a day swapped between training and rest and fibre in the
summary, add no setting and no host.

Not run: on the VM, beside openGym or behind the gateway (docs/gaps.md,
item 50).

## The household ledger

### The harness and its lock on Node 26.15.1 (2026-12-25)

Under root's Podman 4.9.3, the engine the harness runs unless told another.

- On 2026-12-25, with the suites' helpers and the stand-in for Up shared
  (`test/harness.mjs`, `test/up-api.mjs`), the tree passed 148 of 148 from
  source on this host's Node 22, in 384 s on a busy machine, with that day's
  build of `tools/up-fetch` (Up's feed, below). The suites `household`,
  `up`, `rent` and `bills` passed 83 of 83 more with the job in an image of
  node:26.15.1-alpine, this host's packages and the tree's `src/`, and with
  Up's fetch in the image of 2026-12-21.
- On 2026-12-22, `npm update` in node:26.15.1-alpine, as
  docs/06-household.md, section 9, says, moved lru-cache from 11.6.3 to
  11.6.4 and nothing else, from registry.npmjs.org with a sha512 integrity.
  Its code differs from 11.6.3's in quoting and two lines of its diagnostics
  channel, and the job loads none of it. `npm ci` then installed the lock's
  35 packages, and the tree passed 94 of 94 in 142 s from source on this
  host's Node 22, with `tools/up-fetch`'s release build at up-banking's new
  commit (Up's feed, below).
- The lock, moved as docs/06-household.md, section 9, says, taken before
  the three days the estate waits: es-toolkit 1.54.0, fflate 0.8.4,
  lru-cache 11.6.3 and sax 2.0.0, each from registry.npmjs.org with a
  sha512 integrity, and nothing else. sax 2.0.0 is a rewrite in TypeScript
  for Node 22 and later, published from its repository's workflow with
  provenance. It refuses white space before an XML declaration and reads
  `\r\n` as `\n`.
- None of the four is loaded. `@actual-app/api`'s Node bundle carries its
  own xml2js and sax and requires nothing from `node_modules` but
  `better-sqlite3`, with no computed `require`. xml2js 0.6.2 over sax 2.0.0
  read an OFX and a CAMT file as over 1.6.1, apart from those two changes.
- The image on node:26.15.1-alpine, from a copy of the Dockerfile differing
  only in its `npm ci` line, which read a cache filled that day from npm's
  registry, `--offline`, with no network: Node v26.15.1, with OpenSSL
  3.5.10, `better-sqlite3` loading its prebuilt binary, SQLite 3.54.1, the
  lock's 35 packages and no npm cache. As 2000, read-only, with no
  capability, the job answered with its usage.
- The tree with that lock: 64 of 64 in 155 s through that image, and 64 of
  64 in 114 s from source on this host's Node 22.

On 2026-12-11, the image on node:26.15.0-alpine, a security release with
fixes in TLS, HTTP/2 and undici, built the same way, passed 64 of 64 in
153 s.

The runs below were made on Node 26.14.0.

- On 2026-12-02, under Docker 29.9.2, the lock, moved as
  docs/06-household.md, section 9, says, on Node 26.14.0: `@actual-app/api`
  and `@actual-app/core` to 26.12.0, and `@sqlite.org/sqlite-wasm` added,
  which core declares for the browser and the API's Node bundle never names.
  35 packages, each from registry.npmjs.org with a sha512 integrity. The
  tree then passed 64 of 64 from source in 108 s, and 64 of 64 in 135 s
  through its image.
- On 2026-12-02, through the image the harness first failed 3 of 63. The job
  there shares the server's network namespace, so its requests count
  against that namespace's loopback, which the harness's wait for Actual's
  limit of 500 requests a minute did not watch. The wait now asks the
  server's own container too (`headroom()` in `test/harness.mjs`).
- On 2026-12-02, P4 (docs/06-household.md, section 7) became a step of the
  harness: the API's edit of a split's line changed that line and that field
  alone and kept its transfer. Its edit and its deletion had each written
  when they answered.

Not run: the job through Podman against a running stack. The image built on
the VM from npm's registry (docs/gaps.md, item 5). The P4 step against an
older release. The tree from source on Node 26, as this host's Node is 22.

### `make household` and 2Up (2026-12-01)

Against actual-server 26.11.0 under Docker.

- Read in 26.11.0's source: a token is checked against `sessions` and
  `users` alone, and the first named OpenID sign-in becomes the owner while
  no named user exists. `POST /admin/access` for the owner answered 400,
  `user-already-have-access`.
- `scripts/household.sh identity`, as root, against a database the stack's
  account owned under a running server: with no owner it failed, naming
  `https://budget.<DOMAIN>`, and made nothing. With one, it made
  `actual-bot`, its session and the token in `.env`, keeping the file's
  owner and mode 0600. Actual took the token as `actual-bot`. A second run
  changed nothing, and the database stayed the account's, with no journal
  left.
- `tools/household/test/setup.test.mjs` made the job's account and session,
  then each budget, handed to its partner with the job's access, then opened
  the joint budget to both. A partner saw their own and the joint budget
  alone. The access was taken away and given back, and two budgets of one
  name were refused. A bot disabled, made an administrator or made the owner
  was refused, as was another partner's token, and an expired session was
  renewed.
- 2Up read once with one partner's token: contributions in `Contributions`
  under each name, joint purchases noted `by` who made them, a hold left,
  starting balances the day before the cut-over and every balance agreeing
  with Up's. A second run changed nothing. A partner's own account named as
  the joint one was refused.
- Five faults planted in turn, each failing its step: contributions
  uncategorised, a handover without the job's access, the starting balance
  on the cut-over, the joint account picked as any and an administrator
  taken as the bot.
- `make validate` with values for the joint budget and 2Up, good and each
  wrong: a partner named `actual-bot`, a joint owner C, a joint budget that
  is a partner's, the joint feed's two values apart and a joint feed with no
  budget or no token, each named.

Not run: on this VM. Against Up itself (docs/gaps.md, items 38 and 42).

### The ledger's cases (2026-11-30)

Each a test of the household job's own, against actual-server 26.11.0:

- a third line added by hand left one share with line 1's category and
  stamped all three lines
- two IOU legs in one purchase became two shares, each naming its leg
- a closed IOU account and one taken off budget were refused by `converge
  --check` and the mirror, which copied nothing
- two budgets of one name were refused by name

The closed account's first run found the mirror would write into it:
`openIou` now refuses a closed account as converge does. All 56 of the job's
tests then passed.

### Up's feed (2026-12-25)

On 2026-12-25, with the days read reaching back past a silence and each
partner's accounts kept (docs/06-household.md, sections 11 and 12),
`tools/up-fetch` passed its 10 unit tests, rustfmt and Clippy with warnings
denied on this host's Rust 1.97.0. The build before it failed the two cases
of `setup.test.mjs` that hold them.

On 2026-12-22, `up-banking` moved to commit 7cdc7d29, whose two commits
change the crate's CI alone. `cargo build --release --locked` took 27 s, its
9 unit tests passed and `cargo fmt --check` was clean. The household tree
then passed 94 of 94 with that build (The harness and its lock, above).

On 2026-12-21, `up-fetch` rewritten in Rust on Up's client, `up-banking` at
commit b8d7248, under root's Podman 4.9.3.

- `tools/household/test/up.test.mjs`, against a stand-in for Up's API on a
  loopback port: 19 of 19 with the release build of `tools/up-fetch`, and 19
  of 19 again with each fetch in its built image. `setup.test.mjs` passed 7
  of 7, and the whole tree 64 of 64 in 103 s from source on this host's Node
  22.
- Two messages lost their semicolons, and the steps reading them changed to
  match: the note for a 503 from Up ends `(Up answered 503): the next run
  tries again`, and the failure for an answer pointing at another host ends
  `, so nothing was sent there`.
- A build that took Up's balance as the settled one, holds and all, failed 3
  of the 19.
- The image: Rust 1.100.1 on Alpine 3.25.1 compiled the fetcher, and its 9
  unit tests passed in the build. What is left is the static binary alone,
  5.2 MB in one layer, run as 65534:65534 by its own entrypoint. With no
  network, a read-only root, no capability and `no-new-privileges`, it made
  the partner's feed folder with mode 0700, said Up had not answered since
  the feed began and exited 1.
- Up's client passed rustfmt, Clippy with warnings denied and its 21 tests
  on Rust 1.100.1, and its tests on Rust 1.85, the oldest it supports.
- `validate.sh` failed each of 13 planted changes, naming it: the image's
  tag behind the Dockerfile's release, the job's own image, an entrypoint
  set, a pull allowed, another build context, a last stage other than
  `scratch`, a base with no digest, a token holding a character no Up token
  has, Actual's token given to `up-fetch`, an Up token given to the job, a
  second mount, a writable root and a second network. The job's image also
  failed the tag check.

Not run: Up itself (docs/gaps.md, item 38). `household.sh`'s fetch and
`smoke.sh`'s Up block against a running stack. The image built by the VM's
account (docs/gaps.md, item 5). Quadlet's render of the stack, which wants
the hosts' Podman 5.4.2.

### The rent book (2026-12-22)

Each notice's body written twice, without amounts and with them, and
`scripts/rent.sh` choosing the URL and the body (docs/06-household.md,
section 13), on this host's Node 22.

- `rentbook.test.mjs`: 20 of 20, the new case pairing each plain body and
  full body under one key and title. `rent.test.mjs`: 11 of 11, a notice's
  title and plain body holding no amount, payee or reference, and its full
  body the amounts. The whole tree passed 95 of 95 in 131 s.
- `scripts/rent.sh`, with a stub `household.sh`, against a stand-in for
  ntfy on a loopback port, both names resolved there by curl's own
  configuration. With `HOUSEHOLD_RENT_ALERT_AMOUNTS` empty, a
  `HOUSEHOLD_ALERT_URL` under `DOMAIN` with a user part took both notices
  with their amounts and a Basic header, and an `ALERT_URL` elsewhere,
  with `HOUSEHOLD_ALERT_URL` empty, took the plain bodies. `true` sent the
  amounts elsewhere, and `false` kept them from the URL under `DOMAIN`.
  With both URLs empty it said so and exited 0. A `rent.json` with no full
  body failed with exit 1 when the URL was under `DOMAIN`, naming the
  commits, and was sent plain elsewhere.
- `validate.sh`, given planted values by `tests/validate.sh --env`, failed
  `HOUSEHOLD_RENT_ALERT_AMOUNTS=yes` and an `ftp:` `HOUSEHOLD_ALERT_URL`,
  each by name. It noted notices sent to another service's URL, plain by
  default and with amounts while `true`.
- Later that day the sending moved from `scripts/rent.sh` into
  `scripts/notices.py`, which the bills share. `../tests/notices.sh` ran it
  with rent's own notice, noun and setting among its checks (The bills,
  below).

Not run: the job in its built image, and `scripts/rent.sh` against the Pi's
own ntfy rather than a stand-in.

On 2026-12-21, the job's `rent` command and `scripts/rent.sh`, under root's
Podman 4.9.3 with actual-server 26.12.0, before a notice carried both
bodies:

- `tools/household/test/rentbook.test.mjs`, the arithmetic, cards and
  notices with no server: 19 of 19. `rent.test.mjs`, the job against two
  budgets holding payments from a bank's file and from Up's feed: 11 of 11
  from source and 11 of 11 with the job in its built image. The whole tree
  then passed 94 of 94 in 115 s from source on this host's Node 22.
- Eleven faults, each planted alone in a copy, failed at least one step: no
  transfer guard, no guard for the mirror's rows, split lines counted apart,
  money in counted, both date bounds in one object, the job's cards never
  found again, `rent.json` rewritten on every run, a repeating schedule
  named `Rent due` taken over, the first reference winning over a longer
  one, a reminder a day earlier than `HOUSEHOLD_RENT_REMIND` says and a
  funds notice a day early.
- Both date bounds in one object counted a payment typed ahead as made.
  ActualQL applies the first operator of an object and drops the rest
  unsaid (`compileConditions`, `@actual-app/core` 26.12.0), so the job
  gives each bound an object of its own (docs/decisions.md).
- `scripts/rent.sh`, with a stub `household.sh`, against a stand-in for
  ntfy on a loopback port: today's four notices were sent, their keys kept
  in `/var/lib/personal-rent/sent.json`, mode 0600 in a folder of 0700. A
  second run sent none, nor did a `rent.json` of yesterday's.
- One notice answered with 500 failed the run with exit 1 and kept no key.
  The next run sent that one alone. A title and a body holding CR, LF and
  quotes each arrived on one line, with no header added.
- `rent.json` as a link, a priority of 9 or `true`, 21 notices, notices as
  an object and a key holding a slash were each refused, with nothing sent.
  20 notices were all sent. With `ALERT_URL` empty, with no `rent.json` and
  with no notice today it said so and exited 0. With the job failing it
  still sent the day's notices, then exited with the job's status.
- `restore.sh`'s stop of the household's timers and its `finish`, against a
  stub `systemctl` with neither timer enabled, one or both: each enabled one
  was stopped and started again, and a restore left half done kept them
  stopped, naming each.
- `validate.sh` named each of 20 wrong values planted across three `.env`
  files, among them a reference under four characters, the non-rent
  reference the rent's own, a statement after today, a
  `HOUSEHOLD_RENT_REMIND` not under `HOUSEHOLD_RENT_EVERY` and a budget of
  `C`. It also failed `up-fetch` given `HOUSEHOLD_RENT_REFERENCE`.
- In Actual's web app, under Chromium, the page `Rent` drew both cards'
  tables, and with a statement 200 days old the history card scrolled
  within its box. The schedule `Rent due` showed as Missed, at `~910.00`.
- The arithmetic agreed to the cent with a landlord's real statement: its
  paid-to day, its days behind and its rent accrued. Its figures stay off
  this page.
- The job's image, built from the tree's Dockerfile with this host's proxy
  certificate mounted for `npm ci`: the lock's 35 packages, `rent.js` and
  `rentbook.js` in it and `Australia/Sydney` resolved. The mounts left two
  empty files behind, so that image served the test alone.

Not run: `personal-rent.timer` under systemd. `household.sh rent` through
`stack_run`, with Up's feed fetched first (docs/gaps.md, item 53). A notice
through ntfy.sh to a phone. `smoke.sh`'s check of the timer on a host.
Quadlet's render of the stack, which wants the hosts' Podman 5.4.2.

### The bills (2026-12-22)

The job's `bills` command, the calendar's server, `scripts/notices.py`
sending for both the rent and the bills, and the Pi's route to the calendar
(docs/06-household.md, section 14), under root's Podman 4.9.3 with
actual-server 26.12.0, on this host's Node 22.

- `tools/household/test/billbook.test.mjs`, the notices, shortfalls and
  calendar with no server: 15 of 15. `calendar.test.mjs`, the server: 6 of
  6. `bills.test.mjs`, the job against a budget whose schedules were made
  through Actual's API, a payment linked by the rule Actual made for its
  schedule: 6 of 6 from source, and 6 of 6 with the job and the server in
  the image built from the tree, each read only with no capability. The
  whole tree passed 122 of 122 in 133 s from source.
- Eleven faults, each planted alone in a copy, failed at least one unit
  test: money in counted on the day it arrives, a transfer counted as a
  bill, a late notice past 31 days, an account a credit limit covers
  counted short, a UID without its day, a reminder a day earlier than
  `HOUSEHOLD_BILLS_REMIND` says, the rent book's schedule told as a bill,
  any token served, a link in the calendar's place followed, a `POST`
  answered and no limit on the file's size.
- `../tests/notices.sh`, the sender against a stand-in for ntfy on a
  loopback port: 21 of 21. The amounts went to a URL under `DOMAIN` and
  were kept from any other unless `HOUSEHOLD_BILLS_ALERT_AMOUNTS` is
  `true`, and rent's own setting chose nothing for the bills. A URL that
  did not answer, and a 403, failed the run with nothing recorded. A
  `bills.json` of another day, a key the job never writes, a title no
  header may carry, 101 notices and a link in the file's place were each
  refused. The sender made to send the amounts to any URL failed it.
- `validate.sh`, given planted values by `tests/validate.sh --env`, failed
  eight, each by name: `HOUSEHOLD_BILLS=yes`, a budget of `C`, a reminder of
  15 days, a token of three characters, the profile `bills` on with
  `HOUSEHOLD_BILLS` false or with no token,
  `HOUSEHOLD_BILLS_ALERT_AMOUNTS=yes` and an empty name in
  `HOUSEHOLD_BILLS_CREDIT`. Given `--patch`, it failed six changes to the
  stack, each by name: the calendar given `ACTUAL_PASSWORD`, its folder
  writable, on `apps` too, running the job, on a writable root and Up's
  fetch given `HOUSEHOLD_BILLS_REMIND`. With the bills on and the
  household's names given, it passed.
- The gateway's route, rendered under Traefik v3.8.3 in front of the server
  in its image, verified against a certificate made for the test: the
  address answered 200, the file byte for byte with the security headers,
  and every other path on the host Traefik's 418, a mistyped address
  among them. None was logged (the gateway's docs/records.md).

Not run: `personal-bills.timer` under systemd. A phone's subscription
through the Pi, and a notice through its ntfy (docs/gaps.md, item 54).
`smoke.sh`'s checks of the timer and the calendar on a host. Quadlet's
render of the service, which wants the hosts' Podman 5.4.2.

### The tests under Podman (2026-11-27)

The tests run their containers with Podman unless `HOUSEHOLD_TEST_ENGINE`
names another, each rootless one given the caller's own IDs with `--userns
keep-id`. The test server's tmpfs is owned by its user with `U`, as Podman
refuses the `uid=` and `gid=` Docker took. In a Debian 13 test host under
systemd, as an account of UID 2000 on Podman 5.4.2 with actual-server
26.11.0, all 52 then in the suite passed and no container was left.

Not run: the steps in the built image. On this VM.

### The harness's cancellation (2026-12-25)

On 2026-12-25, with the handler in `test/harness.mjs`, on Node 22 under
root's Podman 4.9.3, SIGINT to the process group of a run of `rent.test.mjs`
and SIGTERM to the runner of `bills.test.mjs` alone, each with its server
up, left neither server nor work directory.

On 2026-10-30, on Node 26.13.0, SIGINT to the run's process group after six
and after twenty tests, npm exiting 130, and SIGTERM after twelve, 143, had
done the same. Where the handler sits, and why, is in docs/decisions.md. Why
one run was cancelled whole is docs/gaps.md, item 37.

### The guards broken on purpose (2026-10-09)

- Ten mutations, each on a scratch copy, each made the harness fail: no
  stamping of split lines (#4805), a check that always agrees, a mirror
  touching any row, no pending allowance, an amount in the output,
  `HOUSEHOLD_SINCE` ignored, no drift reported, no stray detection, rules
  recreated rather than corrected and the lock opened without `O_EXCL`.
- Three cases added after review each failed against the code before them.
  In one, a settlement's two sides were dated 20 and 22 days ago. In
  another, T lost its text condition, and then a copy of T moved to another
  stage. In the third, a category of a `Shared` name was added in a group
  after `Shared`.
- The worked example of docs/06-household.md, section 2, imported and
  mirrored through `scripts/household.sh`, gave "Bob owes Alice 54.00" from
  both budgets, "IOU Bob and IOU Alice agree" and the category totals that
  section states. Of two runs at once, the second waited for the lock and
  both exited 0, leaving no lock.
- On 2026-12-25, a run whose lock another took over ended with 75 after 15
  seconds. Before that day's change it was still running after 40.
- No line of the mirror's output carried an amount or a payee.

## Backups and checks

### Backups, the drill and a restore (2026-10-09)

On the real stack under Docker, with data seeded in each app. Under Podman,
the install of 2026-11-28 ran a backup and its drill.

- `backup.sh` wrote five SQLite databases, linkding's in WAL mode among
  them, Postgres's dump, a `MANIFEST`, `OWNERS` and `config.tar`, with
  numeric owners and no live database. Its `env.age` decrypted with the test
  key.
- It failed as designed with Ghostfolio's Postgres stopped, `BACKUP_KEEP=0`,
  the restore marker present or the recipient empty.
- The drill passed, and each of these tamperings failed it: a `MANIFEST`
  mismatch, a corrupted page, an `OWNERS` line (missing, extra or garbled),
  a truncated dump, a bad statement, an appended `DELETE`, a `DROP` with
  foreign keys off, every `INSERT` removed, an archive with no database and
  an image that could not be pulled.
- A restore, after the apps' data had changed, brought each app's data back
  with every service healthy and the owners and modes of every archived
  entry as before.

Not run: a restore under Podman (docs/gaps.md, item 28).

### A file rewritten while it is archived (2026-11-30)

The tar step as `backup.sh` holds it, against a 64 MiB `file-a.blob` of
Actual's rewritten in place: a rewrite through the first pass alone was
archived whole by the second, a minute later, and one through all three kept
the third, each with tar's warning.

### The copy off the VM, against S3 (2026-12-02)

Against SeaweedFS 4.56's S3 gateway with versioning on, as the gateway's
docs/records.md records it, with rclone 1.60.1 and age 1.1.1 as Debian 13
ships them. This VM's push and `../tools/offbox-verify.sh` ran from the
tree.

- The scope docs/05-operations.md gave had every upload refused. rclone
  1.60.1 sends an ACL with each, `private` when none is set, which needs
  `s3:PutObjectAcl`, and reads each upload's head back by the version it
  returned, which needs `s3:GetObjectVersion`. The push now passes `--s3-acl
  bucket-owner-full-control`, and the page grants both, `s3:PutObjectAcl`
  for that ACL alone.
- Under that scope the push exited 0 with its probe's delete refused, and a
  second run with nothing new probed again. The read-back passed. The copy,
  fetched with the key and decrypted, was the archive byte for byte.
- Under a key that could delete, `--force` pushed and then failed, exit 1,
  naming docs/05-operations.md.

Not run: on this VM. Against B2 (docs/gaps.md, item 11) or AWS itself.

### The drill's parse and the probe with no capability (2026-12-19)

Under Podman 4.9.3 with every capability dropped, as both now run:

- `pg_restore` on Postgres 19.0's image read a custom-format dump on its
  standard input, as the drill passes it, and returned 3 for one cut to
  300 bytes.
- The probe on Alpine 3.25.1 held no effective capability. In one
  container, `nc` told an open port from a refused one and `wget` fetched
  a page.

Not run: as the VM's account, rootless.

### The smoke test's read of Up's feeds (2026-12-19)

The feed check in `smoke.sh`, before and after the change, cut out and run
as root on a scratch tree, and then its whole block with the pass and fail
helpers stubbed.

- Before, a FIFO at a partner's `.state.json` held the check until it was
  killed. After, a FIFO and a link there each read as no fetch, the FIFO in
  29 ms, and a plain file last fetched 90 minutes before read as 90.
- The block passed a plain feed, and said the feed had never fetched for a
  FIFO and for `household/feeds` replaced with a link.
- The same day, with the read moved to `../tools/nofollow.py`, in Debian
  13's image: a plain file, a link at it, a link in a folder's place, a
  FIFO, a link to `/dev/zero`, a file of 64 MiB and a byte and a missing file
  each gave what the code before the move gave.

Not run: in the personal box or on this VM.

### The smoke test's probe on Alpine 3.25.0 (2026-12-04)

On it and on 3.24.4, on Docker 29.9.2 (the gateway's docs/records.md, under
Alpine 3.25.0, for what changed): checks run at once in one probe, each
printing its label and status, gave the same statuses on both. `nc` told an
open, a refused and an unanswered port apart, `wget` a page from a 404, and
`timeout` stopped a command that ran on.

Not run: the HTTPS trace from Cloudflare, which the test host could not
reach directly.

### `check-tags.sh --json` and `--min-age` (2026-10-23)

- With no option, and with `--min-age 0`, each tree's report and exit status
  were the unchanged script's, byte for byte.
- With `--min-age 3`, releases out for hours were waiting and not counted,
  and a pin was behind on the newest release at least three days old, with
  the newer one named as waiting. A major behind was marked `major`. With
  100000, every update was waiting.
- Every `--json` run printed one document, which `python3 -m json.tool`
  read, and exited 0, with the registries unreachable as well. A usage error
  exited 2 with nothing on stdout.

### `validate.sh` made to fail (2026-10-09)

210 crafted breakages, each a fresh copy with one change, each gave its
failure or note, and none a note where a failure belonged: `.env`'s syntax,
the firewall's values, the values check, rendering and nft, the Proxmox
walk, the stacks, the invariants, the live networks and the scripts. With
`.env.example` copied as `.env` it failed on the generated secrets, the
sign-in secrets and the recipient. Later rounds planted their own, above.

Not run: the whole set again since the move to Podman.

### `smoke.sh` made to fail (2026-11-30)

- On 2026-10-09, nine runs drove each check's pass and its failures. Faults
  planted each failed their line: the firewall widened four ways,
  Ghostfolio's database on `personal_direct`, Valkey without its password, a
  client's discovery slug removed, a password row in Actual's `auth` table
  and an administrator's `HOUSEHOLD_TOKEN`, Wallos's password sign-in back,
  a linkding account with a usable password, a DHCP lease, the Pi's 80
  answering, an archive 30 hours old with no `.pushed` mark, an undeclared
  network, a missing or stray timer, an Actual started while discovery
  answered 404 and a household run that failed, went stale or never ran.
- On 2026-11-30, the faults those runs had not driven, each check run as
  `smoke.sh` holds it: Wallos's page with no link to Authentik and a
  listener on 9000, Ghostfolio's `/api/v1/info` without `enableAuthOidc` and
  with `enableAuthToken`, linkding's accounts unreadable, Ghostfolio's
  database publishing 5432, its cache on `personal_direct` and an engine
  `smoke.sh` does not know. Each failed naming its fault, and each control
  passed.

Not run: on this VM.

### Read in the source, not run (2026-10-10)

- Actual's interface menus named in docs/06-household.md, and its category
  learning, pitfall P11 there.
- Where Actual runs rules: the web interface's save of a new row alone and
  the phone's the same, but never the server's batch update. **Run Rules**
  in the register's selection menu.
- `validateSession`, which checks a token against Actual's own sessions and
  `users.enabled` alone, so `actual-bot` deactivated in Authentik keeps its
  token (docs/decisions.md).
