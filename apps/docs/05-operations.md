# Operations

## Updating

Every image is pinned to an exact release. `make check-tags` asks each
registry what is newer and changes nothing. SearXNG tags every merge, as
`2026.10.27-cb74e7f81`, and IT-Tools releases by date, as `2026.11.22`: such a
tag is ordered by its date, and a later day's is reported as newer. SearXNG's
engines break as the search sites change, so expect to move its pin about
monthly. A pin moves by editing its stack file, reading the release notes
first when the leading version changes (marked `!`, never for a dated tag,
whose notes are worth reading at every move all the same), and recording
anything surprising in AGENTS.md. Then:

```bash
make backup        # the way back, should the new release migrate its data
make update        # validate, pull, restart what changed
make smoke
```

Nothing is held on purpose today. A hold would go in
`scripts/check-tags.sh`, as the media VM's do there, and name the release
line its pin stays in: a newer release in the line is reported as any other,
and one beyond it is shown and not counted. One pin is not in a stack file:
the smoke test's probe, `docker.io/library/alpine:3.25.1`, on the `PROBE=`
line of `scripts/smoke.sh`, which `make check-tags` reads and reports with
the rest. Move it there.

`scripts/check-tags.sh` takes two options. With `--min-age DAYS` a newer
release counts only once it was published that many days ago, by its
registry's date: Docker Hub's last push of the tag, or GHCR's created date
of the image. A pin whose newer releases are all younger is reported as
waiting, marked `~`, and not counted. One whose release cannot be dated is
unverified. With `--json` it prints one JSON document instead, each pin's
status (`update`, `waiting`, `current`, `held`, `rebuilt` or `unverified`),
the release it names and that release's date, and exits 0 whatever it
reports. A pin is its tag and its digest. `rebuilt` is a tag that now names
another image than that digest, which the weekly digest refresh takes. The
admin dashboard on the Pi runs `scripts/check-tags.sh --json --min-age 3`
from a directory beside the gateway's, so a release shows there three days
after it was published. `make check-tags` still reports it at once. A tag
pushed again, as a rebuild or with another architecture added, is dated by
its last push.

After a SearXNG move, `make smoke` runs a search and reads its page, and
`make validate` holds `config/static/searxng/settings.yml` to what the stack
relies on, but neither reads the new release's defaults: a setting upstream
renamed is passed over by SearXNG's merge without a word. Its own `/config`,
from a signed-in browser, shows what it runs with. After a BentoPDF move, a
browser may show the old version once, from its service worker, until it
reloads. After a changedetection.io move, send a test notification from its
Settings, Notifications: a release of apprise, which sends them, can refuse
a notification URL the one before took, as 2.0 does a setting it does not
know (docs/decisions.md), and changedetection.io counts any warning apprise
logs as a failed notification. A sign-in lasts only while the password it
was made under is set, so a change of password signs every member out, and a
notification that fails is tried again over two hours, then kept 15 days
among its failed notifications for a retry.

`make update` ends by removing the images earlier pins named, ConvertX's
alone being 5.6 GB. After a `make reload`, `../tools/stack.sh . prune` does
the same. For the rest, once `make smoke` passes, with the stack up,
`../tools/stack.sh . podman image prune -a` removes every image no
container uses. An image still pinned that it
removes, an optional service's switched off or the smoke test's probe, comes
back with the next `make reload` or `make update`, which pull and build
what is enabled, and the probe with the next `make smoke`. Never run it with
the stack down: each unit removes its container as it stops, so no image is
in use then, and every one goes, those built here among them.

A pull that adds a variable the stacks require stops every command that
renders them, `make up`, `make update`, `make restart` and `make validate`
among them, until `.env` holds it: `tools/quadlet.py` reads every service
whatever the profiles, as Compose did. The units already installed run on.
For a new secret, run `make reload` first, whose `env` step generates it,
or `./scripts/setup.sh --only env` for that step alone.

## Backups

`apps-backup.timer` runs `scripts/backup.sh` nightly at about 02:40, each
time on this page being `TZ`'s, named in its timer whatever zone the VM
keeps ([the estate's decisions](../../docs/decisions.md), Every timer keeps
`TZ`'s time). It runs again at 03:40 as `--nightly`, which does nothing when
that night's archive is there: on the night the clocks go forward 02:40
never comes, and that run is the backup. Each archive holds:

- every SQLite database under `CONFIG_ROOT`, found by its header rather than
  a list, copied through SQLite's online backup API and checked with
  `quick_check`: today ConvertX's accounts and jobs. A database file copied
  while it is written can restore to something that does not open, or opens
  and is wrong. With `convert` on, a backup that finds no ConvertX database
  fails rather than leave it out.
- the rest of `CONFIG_ROOT` as files: PrivateBin's pastes and
  changedetection.io's watches and their history, but not ConvertX's uploads
  and results, which it deletes after a day anyway, nor the live database
  files.
- `config/static` as it ran, an edit not yet committed included.
- `PROFILES` and `OWNERS`, the record the drill holds the archive to: the
  profiles that were on, and the owner of each tree. The drill holds every
  file `config.tar` records to that owner too, as the restore gives each to
  `PUID:PGID`, and names any other's.
- `.env` encrypted to `BACKUP_AGE_RECIPIENT`, or only its variable names when
  there is none: an archive is a weaker place for the stack's credentials
  than the VM. With a recipient that cannot be used, as `age` is missing or
  refuses it, the archive is written with the names, and the backup then
  fails and says why.
- a `MANIFEST` of checksums over all of it.

A database that cannot be copied costs the archive that one alone. The rest
is written as `apps-<date>-<time>.incomplete.tar.gz`, whose `LACKS` names what
is missing, and the backup fails. Such an archive counts as no backup, prunes
no whole one, is not copied off the VM and is restored only by name.

It writes `BACKUP_DEST/apps-<date>-<time>.tar.gz`, readable by root alone,
and keeps the newest `BACKUP_KEEP`, the one it has just written always among
them. It refuses to start unless `BACKUP_KEEP` is a positive number, since
its timer never runs `make validate`, and while a restore is unfinished
(below). With no optional profile on, an archive holds the empty trees, the
settings and `.env`, and is still whole.

`apps-drill.timer` runs `restore.sh --drill` on Sundays at about 05:10: it
unpacks the newest archive into a scratch directory in `BACKUP_DEST` (never
`/tmp`, which Debian 13 holds in memory), verifies every checksum, checks
that the files every archive holds are there, runs `integrity_check` on
every database, requires each database a recorded profile needs, and fails a
tree that belonged to an account other than the stack's. It touches nothing
live, which is why it can run unattended. `make drill` runs it now.

A backup, a drill and a restore take one lock,
`/run/selfhost-apps/backup.lock`, so that only one runs at a time. A backup
waits up to an hour for the run that holds it and a drill up to half an
hour, each saying so, and then fails naming the lock. A restore refuses at
once. Holding the lock, each first removes what a run killed outright left
in `BACKUP_DEST`, and names it: a backup's `.staging-*` directory and
`apps-*.tar.gz.partial`, and a drill's or a restore's `.unpack-*`.

To restore:

```bash
make restore ARCHIVE=/srv/backup/apps/apps-20261009-024000.tar.gz
```

It runs the drill's checks first, and a restore of an archive that fails
them does not begin. Answered `restore`, it stops the stack, records that a
restore is under way, moves `CONFIG_ROOT` aside rather than deleting it,
unpacks the archive, gives every tree to `PUID:PGID`, clears the record and
starts everything again. A file in `config/static` that differs from the
archive's is left as it is, the archive's copy beside it as `<file>.bak`:
the checkout's is git's. `.env` is never written over. docs/01-proxmox.md,
section 4, recovers it on a rebuilt VM. Remove the tree moved aside, named
in the output, once the apps are right.

A restore that stops part-way leaves its record,
`/var/lib/selfhost-apps/restore-unfinished`, and every backup refuses while
it stands, naming it, rather than archive a half-restored tree as the
newest. Run the restore again. If `CONFIG_ROOT` is known good without it,
remove the file.

## Reinstalling from nothing

`make reinstall` removes what this VM's install made and installs it again,
as the gateway's own does for the Pi (`../tools/reinstall.sh`).

1. It validates `.env`, then takes a backup and drills it, and stops before
   it changes anything if either fails. `FROM=<archive>` uses that archive
   instead, and `NO_BACKUP=1` takes none. It refuses an archive that the
   backup at the install's end would delete, as the oldest of `BACKUP_KEEP`,
   and says how far to raise that.
2. It asks you to type `reinstall`, then stops the timers and the stack, and
   removes every `apps-` container and `apps_` volume and network, the
   stack's units, environment files and target, the schedule's units, the
   failure counters and `CONFIG_ROOT`, every app's data with it.
3. It runs `setup.sh` from the start, so every app starts empty, as on a
   first install. With `RESTORE=1` it then restores the archive over the new
   install. A step that setup went on without does not hold that back.

It keeps `.env`, the backups, the keys in `/etc/selfhost-apps` beside the
stack's environment, the firewall, the service account with its images and
the packages. A run that stops part way is recorded, and the next refuses
until it is told what the first started from, which it names:
`make reinstall FROM=<archive>`, never a backup of what the first left.
`make purge` stops and removes alone, with no backup: `make backup` first.
`YES=1` asks nothing, for either. Run in a test host on Debian 13 with
Podman 5.4.2, against stand-ins for `setup.sh`, the backup and the restore
(the personal VM's docs/records.md).

## The copy off the VM

With `BACKUP_OFFBOX_REMOTE` and `BACKUP_AGE_RECIPIENT` both set
(docs/01-proxmox.md, section 4), `apps-backup-push.timer` runs
`scripts/backup-push.sh` nightly at about 03:30, after the backup. It sends
every archive newer than the newest one already pushed, oldest first. The
first run after the remote is set up, with none pushed yet, sends the newest
alone. Each is encrypted to the recipient, uploaded with `rclone copyto` as
`<remote>/apps-<stamp>.tar.gz.age`, its size checked against what the
remote reports, and given a marker beside it, `apps-<stamp>.tar.gz.pushed`,
naming where it went, when, its size and its checksum: `sudo ls -a` over
`BACKUP_DEST` shows which archives are off the VM, and the backup's prune
removes each marker with its archive. An upload that fails stops the run
there, before any newer archive, and leaves no marker, so the next run
starts from it again. A run that finds the backup still running waits up to
an hour for it. A run that sends them all, or finds nothing new, then
writes a small probe beside the copies and fails if its key can delete it.

The push is ordered after the backup only while both are queued at once.
After a night the VM was off, each timer catches up after a random delay of
its own, and the push may run before that day's backup: it then finds
nothing new, and the next night's run sends both archives.

`make backup-push` runs it now. With nothing new it says the newest is
already pushed, and `sudo ./scripts/backup-push.sh --force` sends the
newest again. It has a lock of its own, so a long upload never holds a
backup or a drill. Unset either variable and `make reload` removes the
timer. `make smoke` fails when the newest archive copied off the VM is more
than 28 hours old, so a push that stopped running shows as well as one that
failed.

`apps-offbox-verify.timer`, installed with the push, reads every byte of the
newest copy back on the 1st and the 15th of the month at about 10:40. It
fails unless the copy is the size and SHA-256 its marker recorded. So an
expired, replaced or truncated object shows then and not on the day it is
needed, as does a key that can no longer read. `make backup-verify` runs it
now. It streams the copy and writes nothing. It cannot show that the copy
decrypts, since the private key is never on the VM: that is the operator's
drill, with the key, as docs/01-proxmox.md, section 4, gives it.

## Alerts

With `ALERT_URL` set, `scripts/alert.sh` reports each timer's unit that
fails (the backup, the push, the drill and the smoke test) titled
`apps VM: <unit> failed`: the unit, how it ended and the age of the newest
backup, never a log line, as the logs hold addresses, the pages watched and
the names of files converted. A unit that never started is reported as one,
with how its start job ended and each unit it needs that is not active, as
media/docs/05-operations.md, Alerts, describes. An answer from
`ALERT_URL` other than 2xx counts as not delivered. A failed push is reported
from its second night in a row: one night is most often a blip in the home's
upstream, and the next night's push sends what it left.

`apps-health.timer` runs `../tools/host-health.sh` every five minutes. It
checks each filesystem's space and inodes against `HEALTH_DISK_PCT`, which
may give a mount its own figure, and the memory available against
`HEALTH_MEM_PCT` of the total. It also checks any container's tasks against
`HEALTH_PIDS_PCT` of its PID limit. The figures are 85, 10 and 75 unless
`.env` says otherwise. Its first failure is held, since a conversion or a
check's fetch can cross a threshold for a moment. The second in a row is
reported, naming what it crossed in sizes and per cents, and then a reminder
hourly while it lasts. A success clears the count. `make smoke` reads the
same figures, and fails while the timer is not running.

## When something is wrong

| Symptom | Likely cause |
|---|---|
| `make smoke` fails a package not at its version, or setup's packages step stops | The step's own message names the package and what to do: one installed past its pin by hand is refused rather than downgraded, a version no source offers installs nothing, and a release other than Debian 13 (trixie) or a host with Docker's engine is refused, and the VM is installed again from a clean image. `make packages` runs the step alone. The gateway's docs/failure-modes.md has a row for each |
| A LAN host other than the Pi reaches a UI directly | `table inet apps` is not loaded: `make firewall-check`, then `make firewall` |
| `make smoke` says the firewall, as loaded or as persisted, is not what `.env` renders | `.env` or `config/templates/nftables/apps.nft.tmpl` changed since the table was loaded, as a `git pull` that changes the template does, or a rule was changed by hand: `make firewall-check` shows the difference, and `make reload` or `make firewall` loads the table `.env` renders |
| `make smoke` says `PI_LAN_IP`:80 answered this VM | Proxmox's firewall around the VM is not in force. The datacenter's firewall may be off, or `/etc/pve/firewall/<vmid>.fw` missing or without `enable: 1`, as an empty one is. The VM's network device may have Firewall unticked, or ticked but pending until the VM is shut down and started from Proxmox (docs/01-proxmox.md, section 6) |
| `make smoke` says a LAN host answered `ff02::1` | IPv6 passes Proxmox's firewall for this VM. With the Pi's 80 answering as well, that firewall is not in force at all (the row above). Alone, the host's file was edited to pass IPv6, or the host does not apply its IPv6 rules: `make proxmox-firewall`, and write it again (docs/01-proxmox.md, section 6) |
| `make smoke` says this VM could not open `PI_LAN_IP`:443 | The Pi or Traefik is down, the gateway's CrowdSec banned the VM's address, or the host's Proxmox file predates a change of `PI_LAN_IP`: `make proxmox-firewall`, and write it again |
| `make smoke` says `VM_APPS_HOST` is a DHCP lease | The VM took its address from the router. Proxmox's firewall passes no DHCP, so the lease would lapse. Fix the address in the VM (docs/01-proxmox.md, section 1) |
| SSH to the VM is refused from an admin machine that used to reach it | `ADMIN_SUBNET` changed and the host's Proxmox file did not: `make proxmox-firewall`, and write it again. The Proxmox console still works |
| `make smoke` says `traefik.`, `dns.` or `vpn.${DOMAIN}` answered this VM anything but 418 | The gateway serves this VM its recovery tools: its `recovery-refused` is missing, the Pi has not run `make reload` since it was pulled, or the gateway's `VM_APPS_HOST` is not this VM's address. The gateway's `make validate` names which |
| `make smoke` says `traefik.`, `dns.` or `vpn.${DOMAIN}` served this VM a certificate it does not trust | What answers at `PI_LAN_IP`, port 443, is not the gateway's Traefik with its wildcard: `PI_LAN_IP` in `.env` is not the Pi's address, or the Pi serves Traefik's default certificate because ACME has not issued, which the gateway's `make smoke` names |
| `host-prep.sh` says the kernel has no IPv6, or BentoPDF, IT-Tools or PrivateBin stops at start with `socket() [::]:8080 failed (97: Address family not supported)` | The VM booted with `ipv6.disable=1`: docs/01-proxmox.md, section 3 |
| `host-prep.sh` or `make smoke` says a network is not the one `scripts/lib.sh` declares: another bridge, another subnet or range, internal or not, a name service on | It was made by hand, or before this repository said otherwise. Podman changes none of these on a network that exists. `make down && ../tools/stack.sh . podman network rm <network> && sudo ./scripts/host-prep.sh`, then `make up` |
| `make smoke` says `br_netfilter` is not loaded, or `net.bridge.bridge-nf-call-iptables` is not 1 | Something undid `host-prep.sh`'s setting: `sudo ./scripts/host-prep.sh` writes and checks it again |
| `make smoke` says a probe on one network opened a container or a published port | The line names the lock that is missing: inter-container communication on the network, or the firewall's drop within or between the bridges. `make firewall-check`. `make firewall` puts the table back |
| `make smoke` says ports at `VM_APPS_HOST` are not the account's relay's | Something else took them first: `make up`, then `sudo ss -ltnp` names what holds them |
| `host-prep.sh` says the account is another UID on this host | An account of that name was made by hand, before this repository made it, and the firewall and the files are kept by `PUID`. `usermod -u` and `groupmod -g` it to `PUID` and `PGID`, as the message says, then run it again |
| `make validate` says table inet apps decides some walked flows against its model, or cannot read a rule | `config/templates/nftables/apps.nft.tmpl` lets through, or drops, what AGENTS.md section 3 says it must not: each line names the part of the model broken, how many flows break it, and one of them. A rule the walk cannot read, such as a mark or a rate limit, fails by name rather than passing unread |
| A container run by hand on the VM, or a build, cannot reach a LAN host, the Pi or a published port here | By design: what the account starts outside the declared networks leaves as its own sockets, which the VM's output chain holds to `DNS_SERVERS`' 53 and the web on 80 and 443, nothing at home, and root's Podman runs nothing here (docs/04-security.md). Test the LAN from the VM itself |
| A route answers 502 or 503 | Its service is not running here: its profile is off in `COMPOSE_PROFILES`, or its container is down (`make ps`, `make logs`) |
| An optional service is down for good in Uptime Kuma, or one that runs is not watched | The gateway's `APPS_PROFILES` differs from `COMPOSE_PROFILES` here: copy it there and `make reload` on the Pi |
| SearXNG returns few or no results, or `/stats` shows an engine suspended | A search site refused the home's address or asked for a CAPTCHA, and SearXNG suspended that engine for an hour, a week or fifteen days. Often a SearXNG release has fixed it: `make check-tags`, and move the pin. An engine listed with "SSL error: certificate validation has failed" sent a certificate chain SearXNG does not trust: it trusts the roots Mozilla trusts for TLS and no others (docs/decisions.md), and only the site can mend its chain |
| SearXNG stops at start with `PermissionError` | `config/static/searxng/settings.yml` is unreadable by 977: `chmod 644` it, as git checks it out |
| `make smoke` says SearXNG's limiter is on, or a search answered 429 | `server.limiter` in `settings.yml`, or `SEARXNG_LIMITER` in the stack, says true: it must be false (docs/decisions.md) |
| `make smoke` says SearXNG signs with a key other than `.env`'s | `SEARXNG_SECRET` changed and its unit has not restarted since: `make up`, which restarts each unit whose environment changed. A results page already open loses its thumbnails |
| The browser will not add SearXNG as a search engine, or offers no suggestions | Both are fetched without the page's cookies, and forward auth answers them with its sign-in: add the engine by hand (docs/02-install.md, section 4, step 1) |
| `make smoke` says PrivateBin cannot read its configuration, or every member is told to wait ten seconds after anyone else's paste | `config/static/privatebin/conf.php` is unreadable by `PUID`, and PrivateBin runs on its defaults, keeping one limit for the whole household on the Pi's address: `chmod 644` it, then `../tools/stack.sh . restart privatebin` |
| `make smoke` says ConvertX has no account yet | `scripts/convertx-account.sh` has not run since `convert` was turned on, and whoever opens its setup first would take the account: `make up`, which makes it from `.env` |
| `make up` says ConvertX took another account a moment before, or `make smoke` says ConvertX refuses `CONVERTX_EMAIL` with `CONVERTX_PASSWORD` | The account was made before them, by a first visitor or in ConvertX's account page, and ConvertX holds no other: put that account's address and password in `.env` |
| `make smoke` says ConvertX does not run `/usr/bin/soffice` through `config/static/convertx/soffice`, or documents converted together fail one of each pair, the log saying `Command failed: soffice` | Two LibreOffice conversions ran at once on the one profile they share. The wrapper is not mounted at `/usr/local/bin/soffice`, is not executable (`chmod 755` it, as git checks it out, then `../tools/stack.sh . restart convertx`), or the image's `PATH` no longer puts `/usr/local/bin` ahead of its own `soffice`, or it has no `flock`, as a moved pin can do. `make validate` names the first two. An image with no `/usr/bin/soffice` for the wrapper to run fails every document instead |
| Document conversions in ConvertX wait for up to 16 minutes, then run | A LibreOffice conversion that hung holds the lock the rest wait on until the wrapper's time limit, 15 minutes and then a kill a minute on, ends it (docs/decisions.md). `../tools/stack.sh . restart convertx` ends it at once |
| Every LibreOffice conversion fails, its log saying `User installation could not be completed` | `UserInstallation` is missing from ConvertX's environment in `stacks/extras.yaml`: LibreOffice needs it for an account with no entry in the image |
| ConvertX shows none of the files converted earlier | Each browser's identity lasts a day, and ConvertX deletes files after a day in any case. Sooner, `CONVERTX_JWT_SECRET` changed, as a `make reload` after emptying it does, and every browser was given a new identity. Convert the file again |
| `make smoke` says ConvertX gave a visit no identity, or gave two browsers one | `ALLOW_UNAUTHENTICATED` or `UNAUTHENTICATED_USER_SHARING` in `stacks/extras.yaml` was changed, which `make validate` names: put it back, then `make up` |
| `make smoke` says changedetection.io's API answers without its key | Its "access token" check in **Settings > API** was unticked: tick it |
| changedetection.io refuses a password set in its Settings, or its Settings offer no way to change or remove it | `SALTED_PASS` from `.env` takes the place of a password set there (docs/decisions.md): change `CHANGEDETECTION_PASSWORD`, then `make reload` |
| A watch never fetches, or fails to connect | It names a port other than 80 or 443, or an address at home, which the firewall refuses by design, or a name that does not resolve through `DNS_SERVERS` |
| A watched page shows nothing | It builds itself in JavaScript, and changedetection.io here fetches without a browser |
| `make smoke` says a service cannot write its tree, or that the tree holds a file not `PUID:PGID`'s | A copy or a restore made by hand as root: `sudo chown -R PUID:PGID` that tree |
| `backup.sh` fails: the `convert` profile is on, and `CONFIG_ROOT/convertx/mydb.sqlite` holds no database | ConvertX has never started since `convert` was turned on: `make up`, then `make backup` |
| `backup.sh` refuses: a restore has not finished | A restore stopped part-way. Run it again, or, with `CONFIG_ROOT` known good, remove `/var/lib/selfhost-apps/restore-unfinished` |
| `make smoke` says there is no backup, or the newest is more than a day old | On a first install, `make setup`'s `backup` step makes one. If that step was skipped, `make backup`. Otherwise the timer stopped: `systemctl status apps-backup.timer apps-backup.service` |
| The push says its credential deleted the probe it wrote | The key can delete, so root on a compromised VM could delete every copy: give rclone a key that cannot (docs/01-proxmox.md, section 4) |
| The push says rclone has no remote of that name | The remote was configured as another account: `sudo rclone config`, as the push runs as root |
| A device never shows as pending in the Omada controller | Its Inform URL is not `VM_APPS_HOST`, or its address is not in `OMADA_DEVICES`, so the input chain or Proxmox's firewall drops it. Its discovery broadcast never reaches the controller, whatever the firewall holds (docs/03-services.md, The Omada controller). After a change to `OMADA_DEVICES`, `make reload`, then write Proxmox's firewall afresh |
| An adopted device goes back to pending or disconnected | The controller's **Controller Hostname/IP** is not `VM_APPS_HOST`, so it told the device to call back an address the device cannot reach, or the device's reserved address changed and `OMADA_DEVICES` still names the old one |
| `backup.sh` or `make smoke` says the Omada controller has written no backup | **Backup Schedule** is off, or has not run since it was turned on. It writes to `CONFIG_ROOT/omada/data/autobackup` (docs/03-services.md, The Omada controller) |
| The Omada controller stops at its start after its pin moved, its log saying the upgrade precheck failed | It was not run on the release before long enough to write `CONFIG_ROOT/omada/data/db/upgrade_precheck.json`, or that file counts devices whose firmware the new release drops. Move the pin back, start it, update those devices' firmware from it, then move the pin again. Its data is left as it was |
| Stopping the Omada controller takes the whole minute | Its own scheduler holds the stop after its database has closed, and Podman kills it at the grace period. Its MongoDB logs its shutdown in `CONFIG_ROOT/omada/logs/mongod.log` first (docs/records.md) |
| The disk fills | Superseded images (`../tools/stack.sh . prune`, under Updating), a day of ConvertX's uploads and results, or `BACKUP_KEEP` archives that have grown. `df -h /`, `../tools/stack.sh . podman system df` and `sudo du -sh CONFIG_ROOT BACKUP_DEST` say which |
| `make up` or the `stack` step says a service is left out, or stays as it is, as its image is not here | The registry refused the image, holds none or did not answer: the lines above say which. Docker Hub limits anonymous pulls by address, and a pull tried again later passes. `make up` tries each again, and builds one made here (docs/registry.md at the root) |
| Every command that renders the stacks stops with `required variable ... is missing a value` | `.env` lacks a variable a newer stack requires: `make reload` generates the secrets. Anything else, copy from `.env.example` |
| `sudo nft list tables` names no `inet apps` after firewall work | Something flushed the whole ruleset, and the VM's own table went with it: the hold on what reaches the published ports and on the account's egress. The containers run on, as their rules are in the account's own namespace. `sudo systemctl restart nftables` loads it again. `firewall.sh` never flushes, and its drop-in stops `systemctl restart nftables` doing it |
