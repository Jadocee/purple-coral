# Operations

## Updating

Every image is pinned to an exact release. `make check-tags` asks each
registry what is newer and changes nothing. It reads the household job's base
image, the `FROM` line of `tools/household/Dockerfile`, as a pin like any
other, and passes over the job's own image, which is built here and is on no
registry. A release published only in another tag shape is reported as newer
in another tag shape. A tag that names only a line, such as Valkey's
`9.2-alpine`, counts once that line has a release: one that points at a <!-- not a pin -->
release candidate alone is not newer. A pin moves by editing its stack file,
reading the release notes first when the leading version changes (marked
`!`), and recording anything surprising in AGENTS.md. Then:

```bash
make update        # validate, pull, archive the data, recreate what changed
make smoke
```

Some pins are held within a release line on purpose, each with its reason in
`HELD` in `scripts/check-tags.sh`: a newer release in the line is reported
as any other, and one beyond it is shown and not counted.

- **Postgres at 19**: a major moves by a dump with the old and a replay
  into the new, by hand and not by a tag: `pg_dump` through
  `sudo ../tools/stack.sh . exec`, `stack.sh . down`, the database's folder
  moved aside, the pin moved in every stack file that names it, the database up
  alone, `pg_restore`, then the app up. Dawarich's, which is PostGIS's image of it, is held at that major and
  at PostGIS 3.7 <!-- not a pin --> both. A newer build within them moves as
  any pin does, and `scripts/places.sh --settle`, in the `stack` step, then
  updates PostGIS's functions in the database.
- **Node at 26**, an LTS line from 2026-10-28 and in maintenance from
  2027-10-20, which the household job is built and tested on.

Inbox Zero's image is built here from upstream's, so its pin is the
`FROM ... AS upstream` line of `tools/inbox-zero/Dockerfile`, which moves
with the tag `personal-inbox-zero:<release>` in `stacks/inbox.yaml`, and
`make validate` fails the two apart. `make build` makes the image again,
checking that the new release's pages still carry the placeholders the
build writes and that the bridge and relay pass their tests on its Node. The
build has no database, so run `../tests/inbox-sso.sh` too, from any machine
with Podman: it has the sign-in helper write to the tables the new release
makes. Upstream has numbered no image since 2.30.0 (docs/gaps.md, item 44),
so `make check-tags` reports it current until it does.

Three pins move together, never one alone: Actual's server in
`stacks/budget.yaml`, `@actual-app/api` in `tools/household/package.json`
and its lock file, and the household job's tag,
`personal-household:<version>`. The job runs Actual's budget engine itself,
and a release apart it can refuse the server's migrations. `make check-tags`
and `make validate` both fail them apart, and docs/06-household.md, section
9, gives the steps, the job's own tests at the new version among them.

The gateway's admin dashboard reads the same check: a timer on the Pi runs
this directory's `scripts/check-tags.sh --json --min-age 3` and shows which
pins have an update at least three days old. `--min-age DAYS` counts a newer
release only once it was published that many days before, and reports a pin
whose newer releases are all younger as waiting, not behind. `--json` prints
one JSON document, an entry per pin with its status, candidate and the
candidate's date, and exits 0 whatever it found (docs/decisions.md). Without
either, `make check-tags` reports as it always has.

```bash
./scripts/check-tags.sh --min-age 3          # updates at least three days old
./scripts/check-tags.sh --json --min-age 3   # what the dashboard reads
```

Several apps migrate their databases forward as they start, and never back:
Ghostfolio through Prisma, Wallos by its start script, Nametag and Dawarich
by their entrypoints and openNutrition by its server, each at every start.
So an archive comes before the move, as the way back, with the previous pin:
the `stack` step, which `make up`, `make update` and `make reload` run,
takes one before the first start of any service in place on another image.
While none can be made, each service that would move stays on the image it
has, the rest start, and the run names both and exits 3. Mend what the
backup names, or run it with `NO_BACKUP=1`, which moves them with no
archive, where a new image is what mends it. `make restart` takes no archive
and starts each container on what the checkout pins, so after a pull run
`make up`. An older Wallos does start over a newer one's database, but never
fills the tables the newer one added, so what it saves meanwhile is missing
from them once the newer one is back: 5.10.1's filters by category and payer
then miss it (run on 2026-10-22). Actual migrates each budget in the copy
every client keeps, the household job's included, and an older release
refuses a copy a newer one migrated: going back, the job's copies go
(docs/06-household.md, section 9). Wallos stays at 5.8.2 or later, the first
release that refuses a posted password on the server.

A pull that adds a variable the stacks require stops every command that
renders them, the household timer's, `make smoke`'s and a restore's
included, until `.env` holds it: `tools/quadlet.py` reads every stack file
whatever the profiles, as Compose did. After such a pull, run `make reload`
first, whose `env` step generates a secret it can, or put in the value the
message names. The household job's image and Up's fetch's are built again by
`make household` and by the `stack` step.

## Backups

`personal-backup.timer` runs `scripts/backup.sh` nightly at about 02:00. Each
archive is `BACKUP_DEST/personal-<YYYYmmdd-HHMMSS>.tar.gz`, readable by root
alone, and holds:

| Member | Holds |
|---|---|
| `MANIFEST` | the SHA-256 of every other member. `sha256sum -c MANIFEST` checks them |
| `sqlite/<path>` | every SQLite database under `CONFIG_ROOT`, found by its header rather than a list (Actual's accounts and budgets, Wallos's, linkding's two), each copied through SQLite's online backup API and checked with `quick_check`, at its path |
| `OWNERS` | each of those copies' owner and mode, which a restore gives it back |
| `postgres/ghostfolio.dump` | Ghostfolio's Postgres, through `pg_dump`, in one transaction |
| `postgres/inbox-zero.dump` | Inbox Zero's Postgres, the same way, while the profile `inbox` is on: each mailbox's encrypted tokens, the rules, the assistant's history and memories. The tokens open only with `INBOX_ZERO_EMAIL_ENCRYPT_SECRET` and `_SALT`, which `env.age` carries |
| `postgres/nametag.dump` | Nametag's Postgres, the same way, while the profile `circle` is on: the people, how they know one another, their groups, dates, notes and reminders. Their photos are files, in `config.tar` |
| `postgres/opennutrition.dump` | openNutrition's Postgres, the same way, while the profile `nutrition` is on: each partner's diary, targets, recipes, supplements and weigh-ins, the foods it loaded or looked up, and the openGym session of each partner who linked the two, in plain text (docs/04-security.md). Meal photos are files, in `config.tar` |
| `postgres/dawarich.dump` | Dawarich's Postgres, the same way, while the profile `places` is on: every position, trip, visit and month of each partner, and the key of each account in plain text (docs/04-security.md). The files imported, exported and drawn are in `config.tar` |
| `config.tar` | the rest of `CONFIG_ROOT` as files, each with its owner by number: 33 for linkding's and 82 for Wallos's, as the VM numbers them, and the stack's for the rest |
| `env.age` | `.env`, encrypted to `BACKUP_AGE_RECIPIENT` |

`config.tar` leaves out caches and logs at any depth, the databases' data
directories, which are dumped instead, `household/budgets`, the household
job's copy of the budgets, which it downloads again, `dawarich-cache` and
`dawarich/tmp`, Dawarich's queue and what it was staging, and the live
database files, whose snapshots are under `sqlite/`. A database file copied
while it is written can restore to something that does not open, or opens
and is wrong. Everything else is copied live, without stopping anything. One
kind of file can still be caught mid-write: Actual rewrites a budget's
`file-*.blob` when the budget is made, reset or uploaded whole. tar says
when a file changed as it read it, and the backup then reads the tree again
a minute on, twice at most, keeping the first pass that saw no change, so a
rewrite torn in one pass is whole in the next. A file rewritten through all
three is archived as the third read it, and the log names it. openGym's JSON
files are not caught so: each is written to a temporary name, flushed and
renamed over the last, so tar reads one whole, though two of them may be a
moment apart.

A database server that is not running fails the backup: Ghostfolio's always,
Inbox Zero's, Nametag's, openNutrition's and Dawarich's while their profiles
are on. Its data directory is never copied as files, so the archive would
hold nothing of it. Until a backup passes again, what changed since the
newest archive is in none but the incomplete one. That night's run writes
the rest as `personal-<date>-<time>.incomplete.tar.gz`, whose `LACKS` names
what is missing. It counts as no backup, prunes no whole one, is not copied
off the VM and is restored only by name. With its profile off, a stopped
database that holds data is noted, and its data is in no archive from then
on.

`BACKUP_AGE_RECIPIENT` is required, and `make validate` fails it empty or
mistyped. On a night `backup.sh` cannot encrypt `.env`, it writes the
archive with `env.names` (the variable names alone), prunes and then fails,
saying why. The cause is an empty recipient, a missing `age` or a recipient
`age` refuses, mistyped since the last `make validate` or replaced by the
private key's line. An archive without `.env` is better than none, and the
alert says what it lacks.

It keeps the newest `BACKUP_KEEP` archives in `BACKUP_DEST`, the one it has
just written always among them, and refuses to start unless `BACKUP_KEEP` is a
positive number: its timer never runs `make validate`. Pruning an archive
removes its `.pushed` mark (below) with it.

`personal-drill.timer` runs `restore.sh --drill` weekly, on Sundays at about
04:10: it unpacks the newest archive into a scratch directory in
`BACKUP_DEST` (never `/tmp`, which Debian 13 holds in memory), verifies
every checksum, runs `integrity_check` on every SQLite database and matches
each to its `OWNERS` line, and has `pg_restore` read each Postgres dump to
its end, in a container of the image the stacks pin, read from its `image:`
line, with no network. It touches nothing live, which is why it runs
unattended. Tampered and truncated archives were made to fail it
(docs/records.md). `make drill` runs it now.

A backup, a drill and a restore take one lock,
`/run/selfhost-personal/backup.lock`, so that only one runs at a time. A
backup waits up to an hour for the run that holds it and a drill up to half
an hour, each saying so, and then fails naming the lock. A restore refuses at
once, so run it again once the other has finished. Holding the lock, each
first removes what a run killed outright left in `BACKUP_DEST`, and names
it: a backup's `.staging-*` directory and `personal-*.tar.gz.partial`, and a
drill's or a restore's `.unpack-*`.

To restore:

```bash
make restore ARCHIVE=/srv/backup/personal/personal-20261009-023012.tar.gz
```

It drills the archive first, and a restore of one that fails does not begin.
Then, once you type `restore`, it stops `personal-household.timer` and
`personal-rent.timer`, each if it is enabled, and refuses if a run of the
household job is under way. It stops every profile's containers, records
that a restore has begun and moves `CONFIG_ROOT` aside rather than deleting
it. It unpacks the archive in its place, every file with the owner and mode
it was archived with. It starts each database server on its own and empty,
then loads its dump. Postgres loads in one transaction, so a load that fails
commits nothing. Dawarich's cache starts empty, as it would otherwise answer
for the data it was filled from. A database whose profile is off is loaded
all the same, ready for the day it is on, then removed again. Then it starts
the stack, removes its record, starts the household's timers again and names
the tree it set aside. Remove that tree once the apps are checked.

A restore that stops before moving `CONFIG_ROOT` (refused for a run of the
stack's jobs, a stop of the stack that failed, a container still running
after it) has changed nothing in the tree, and starts the household
timer again as it leaves. The last has stopped the rest of the stack, and
says so: `make up` starts it again.

`/var/lib/selfhost-personal/restore-unfinished` is the record of one that
moved it. While it exists, `backup.sh` refuses to run, so a half-restored
tree never becomes the newest archive and, night by night, prunes the good
ones. `make smoke` fails meanwhile, quoting it. Such a restore says what
state it left and leaves the household timer stopped. Run it again to
finish. It names the first attempt's tree, which holds the stack as it was
before either.

### The copy off the VM

`BACKUP_DEST` is on the data disk, on the host's second HDD, so the archives
undo a mistake made in an app and outlive the SSD, but not a lost host. Set
both of these, and the `schedule` step installs `personal-backup-push.timer`,
which encrypts each new archive whole and copies it off at about 03:50, after
the backup and once the apps VM's own push and the media VM's backup have
started (Timers, below):

```bash
# .env
BACKUP_AGE_RECIPIENT=age1pq1...                  # already there, the Pi's (docs/01-proxmox.md, section 3)
BACKUP_OFFBOX_REMOTE=b2:house-backups/personal   # a remote named in root's rclone.conf, and a path
```

```bash
sudo rclone config                # as root: the timer runs as root, and the packages step installed rclone
make reload                       # its schedule step installs the timer
make backup-push                  # send what is new now
```

Each archive goes to `<remote>/personal-<stamp>.tar.gz.age`, staged first in
`BACKUP_DEST` as `.push-<archive>.age`. The push checks the remote's size of
it, then writes `<archive>.pushed` beside the archive, with where it went,
when, its size, its SHA-256 and the recipient. `ls` over `BACKUP_DEST` shows
which archives made it off the VM. An archive already pushed is not sent
again unless `--force` is given. The push sends every archive made since the
newest one it has sent, oldest first, so a night whose upload failed goes
with the next, and the first push sends the newest alone. One that finds the
backup still running waits up to an hour for it.

`personal-offbox-verify.timer`, installed with the push, reads every byte of
the newest copy back on the 1st and the 15th of the month at about 11:00. It
fails unless the copy is the size and SHA-256 its marker recorded. So an
expired, replaced or truncated object shows then and not on the day it is
needed, as does a key that can no longer read. `make backup-verify` runs it
now. It streams the copy and writes nothing, and cannot show that the copy
decrypts: the private key is never on the VM.

**The key must not be able to delete.** `copyto` stops the push deleting
anything, but root on a compromised VM reads the same `rclone.conf`, so what
keeps the copies off the VM is the key's scope. Every run, after the upload
or on finding the newest archive already pushed, the push writes a probe of
a few bytes beside the archives, `.personal-delete-probe-<time>`, and tries to
delete it for good. If it can, the unit fails, after the copy has been made
and recorded. A probe the key could not delete stays, one a night. A
lifecycle rule on that prefix, set with another credential, clears them.
The key each provider needs, as the gateway's docs/01-install.md, "Copying
it off the device", argues permission by permission:

- **Backblaze B2:** an application key restricted to the bucket, with
  `listBuckets`, `listFiles`, `readFiles` and `writeFiles`, and none of
  `deleteFiles`, `writeBuckets` or the file-lock capabilities. Any key that
  can write can also hide a file, which keeps its versions. So set the
  bucket's lifecycle with the master key, to keep hidden versions for longer
  than a compromise could go unnoticed.
- **S3:** versioning on (or Object Lock in compliance mode) and a policy for
  the VM's user allowing `s3:ListBucket` on the bucket, `s3:PutObject`,
  `s3:GetObject`, `s3:GetObjectVersion` and `s3:AbortMultipartUpload` on its
  objects, as well as `s3:PutObjectAcl` on them only where `s3:x-amz-acl` is
  `bucket-owner-full-control`, and nothing else: in particular not
  `s3:DeleteObject`, `s3:DeleteObjectVersion`,
  `s3:PutLifecycleConfiguration`, `s3:PutBucketVersioning` or
  `s3:BypassGovernanceRetention`. The gateway's page gives it as JSON, with
  the reason for each. The push passes `--s3-no-check-bucket`, so
  `s3:CreateBucket` is not needed. It also passes
  `--s3-acl bucket-owner-full-control`, the one ACL a bucket with ACLs
  disabled takes.

The estate's docs/backups.md, section 3, makes a B2 bucket, its lifecycle
rules and a key for each host held to that host's prefix, and counts this
copy against the 3-2-1 rule.

The probe asks for B2's `deleteFiles` and S3's `DeleteObject` alone. Check
the rest in the key's own listing once, by hand. A remote with no credential
that can write without deleting (OneDrive, Google Drive, Dropbox, a plain
SFTP account) makes the copy and then fails every night. Name the remote in
`rclone.conf`: an inline connection string, or a `remote,key=value:`
override, carries the key into rclone's command line and the journal, and
`make validate` and the push refuse both.

Getting one back is docs/01-proxmox.md, section 4. To prove a fetched
archive restores before using it, `sudo ./scripts/restore.sh --drill
./personal-<stamp>.tar.gz`, with `BACKUP_DEST` existing. The drill proves an
archive restores, not who wrote it: age to a public recipient says nothing
about the sender. If the VM was compromised, restore an archive older than
the compromise.

## Reinstalling from nothing

`make reinstall` removes what this VM's install made and installs it again, as
the gateway's own does for the Pi (`../tools/reinstall.sh`).

1. It validates `.env`, then takes a backup and drills it, and stops before it
   changes anything if either fails. `FROM=<archive>` uses that archive
   instead, and `NO_BACKUP=1` takes none. It refuses an archive that the
   backup at the install's end would delete, as the oldest of `BACKUP_KEEP`,
   and says how far to raise that.
2. It asks you to type `reinstall`, then stops the timers and the stack, and
   removes every `personal-` container and `personal_` volume and network, the
   stack's units, environment files and target, the schedule's units, the
   failure counters and `CONFIG_ROOT`, every app's data with it.
3. It runs `setup.sh` from the start, so every app starts empty, as on a first
   install. With `RESTORE=1` it then restores the archive over the new
   install. A step that setup went on without does not hold that back.

It keeps `.env`, the backups, the keys in `/etc/selfhost-personal` beside
the stack's environment, the firewall, the service account with its images
and the packages. A run that stops part way is recorded, and the next
refuses until it is told what the first started from, which it names:
`make reinstall FROM=<archive>`, never a backup of what the first left.
`make purge` stops and removes alone, with no backup: `make backup` first.
`YES=1` asks nothing, for either. Run in a test host on Debian 13 with
Podman 5.4.2, against stand-ins for `setup.sh`, the backup and the restore
(docs/records.md).

## Timers

Each time is `TZ`'s, named in its timer whatever zone the VM keeps
([the estate's decisions](../../docs/decisions.md), Every timer keeps `TZ`'s
time).

| Timer | When | Runs | Bound |
|---|---|---|---|
| `personal-backup.timer` | nightly at 02:00 (up to 20 minutes later) and at boot if a night was missed. Again at 03:00 as `--nightly`, which does nothing when that night's archive is there. That run is the backup on the night the clocks go forward | `scripts/backup.sh` | 2 hours. It starts without the account's session, which only the dumps need |
| `personal-backup-push.timer` | nightly at 03:50, likewise. With `BACKUP_OFFBOX_REMOTE` and `BACKUP_AGE_RECIPIENT` set | `scripts/backup-push.sh` | 2 hours. It needs the network, not the account's session |
| `personal-offbox-verify.timer` | the 1st and the 15th at 11:00, likewise. With the push | `../tools/offbox-verify.sh` | 1 hour |
| `personal-drill.timer` | Sundays at 04:10, likewise | `scripts/restore.sh --drill` | 1 hour |
| `personal-smoke.timer` | daily at 05:00, likewise | `scripts/smoke.sh` | 30 minutes |
| `personal-health.timer` | five minutes after boot, then every five. Always | `../tools/host-health.sh` | 2 minutes |
| `personal-household.timer` | five minutes after boot, then fifteen after each run ends. With `HOUSEHOLD_MIRROR=true` | `scripts/household.sh mirror` | 10 minutes |
| `personal-rent.timer` | daily at 08:15 (up to 15 minutes later), and at boot if a day was missed. With `HOUSEHOLD_RENT=true` | `scripts/rent.sh` | 15 minutes |
| `personal-bills.timer` | daily at 07:45 (up to 15 minutes later), and at boot if a day was missed. With `HOUSEHOLD_BILLS=true` | `scripts/bills.sh` | 15 minutes |
| `personal-wealth.timer` | five minutes after boot, then five after each run ends. Always | `scripts/wealth.sh` | 5 minutes |
| `personal-circle.timer` | daily at 07:45 (up to 15 minutes later), and at boot if a day was missed. With the profile `circle` | `scripts/circle.sh --run` | 15 minutes |

`scripts/schedule.sh`, the `schedule` step of `make setup` and
`make reload`, installs each one `.env` asks for and removes the push's, the
household mirror's, the rent book's and the bills' when their settings are
off, so none keeps firing on a setting that is gone. `make smoke` fails a
timer `.env` asks for that is not waiting, and one it does not ask for that
is. The backup's time keeps
clear of the apps VM's backup at about 02:40 and the media VM's at about
03:15 (each with its own twenty minutes), all reading the same host's SSD.
The push's starts after the apps VM's own push (03:30 to 03:50), which
shares the house's uplink, and after the media VM's backup (03:15 to 03:35)
has begun reading that disk. It waits for this VM's backup in any case. A
unit waiting for an account's session that never reports itself started
gives up fifteen minutes after its own bound, and its alert says so.


`personal-health.timer` runs `../tools/host-health.sh` every five minutes.
It checks each filesystem's space and inodes against `HEALTH_DISK_PCT`,
which may give a mount its own figure, and the memory available against
`HEALTH_MEM_PCT` of the total. It also checks any container's tasks against
`HEALTH_PIDS_PCT` of its PID limit. The figures are 85, 10 and 75 unless
`.env` says otherwise. Its first failure is held, since an import or a
nightly job can cross a threshold for a moment. The second in a row is
reported, naming what it crossed in sizes and per cents, and then a reminder
hourly while it lasts. A success clears the count. `make smoke` reads the
same figures, and fails while the timer is not running.

## Alerts

With `ALERT_URL` set, `scripts/alert.sh` reports each scheduled unit that
fails: the unit, how it ended and the age of the newest backup, never a log
line, since the logs hold session tokens, addresses and the household's
payees. An ntfy topic works as a bare URL, `https://ntfy.sh/<topic>`. The
topic is the credential, and goes to curl on its standard input rather than
its command line. A unit that never started is reported as one, with how its
start job ended and each unit it needs that is not active:

- `did not start: its start job ended 'dependency'. user@PUID.service is
  ...`: the account's session, whose Podman runs the stack, would not
  start, so neither did the drill, the smoke test or the household mirror.
  `systemctl status user@PUID` and `journalctl -b -u user@PUID` say why,
  `PUID` written out. The backup starts without it, and fails for the
  databases it cannot dump.
- `did not start: its start job ended 'timeout' after ...`: the account's
  session has not reported itself started.

The household mirror runs every fifteen minutes, and its first failure is
most often Actual being recreated under it by `make update`. So its first
failure is held, the second in a row reported, with how many, and then a
reminder at most hourly until a run succeeds, which clears the count
(docs/06-household.md, section 8). Every other unit reports every failure.

## When something is wrong

| Symptom | Likely cause |
|---|---|
| `make smoke` fails a package not at its version, or setup's packages step stops | The step's own message names the package and what to do: one installed past its pin by hand is refused rather than downgraded, a version no source offers installs nothing, and a release other than Debian 13 (trixie) or a host with Docker's engine is refused, and the VM is installed again from a clean image. `make packages` runs the step alone. The gateway's docs/failure-modes.md has a row for each |
| `make smoke` says Actual is not bootstrapped, or its account database holds no sign-in method | Actual's first start could not reach Authentik, and whoever reaches it first could set a password and own it. docs/02-install.md, section 4, step 1 |
| `make smoke` says Actual's account database has no tables | `account.sqlite` was removed and `CONFIG_ROOT/actual/.migrate` kept, so Actual ran no migration to make them again: every sign-in fails while its health check passes. Start it afresh with both removed, docs/02-install.md, section 4, step 1 |
| `make smoke` says Actual's account database holds `password` | Actual ran with a password once, and sessions it made still sign in: docs/02-install.md, section 4, step 1, with the budgets exported first |
| `make smoke` says a client cannot sign anyone in: its discovery document did not answer | The line names the client and how it failed. A name that does not resolve is a missing `extra_hosts` pin. A timeout is this VM's exception for that fixed address not loaded (`make firewall-check`), or Proxmox's file lacking the Pi's 443. A certificate failure means the certificate is not trusted yet, or the gateway is down. A 404 is no application of that slug in the gateway's blueprints, or the gateway not yet reloaded since they gained it |
| An app asks for Authentik, then refuses the account | It is not in `personal`: add it under **Directory > Groups > personal** in Authentik (docs/02-install.md, section 2) |
| An app's sign-in ends in an error once Authentik has approved it | Its client's secret here differs from the gateway's: `SSO_SEED` is not the gateway's `PERSONAL_SSO_SEED`, or one side's secret was set by hand. Copy the seed again, empty that secret and `make reload`. A gateway whose `.env` lacks the client's secret holds no client for it, which its `make validate` notes |
| Actual or Ghostfolio stops saving or syncing after being left open | The gateway's forward-auth session lapsed, after about an hour: reload the page |
| `make smoke` says Ghostfolio's sign-up is off | **User Signup** was switched off under **Admin Control > Settings**, and a partner's first sign-in through Authentik then makes no account. `personal-wealth.timer` turns it back on within five minutes, or `sudo ./scripts/wealth.sh` at once, and Ghostfolio takes it up within a minute, as it keeps its settings that long. The gateway refuses every other way to an account (docs/04-security.md) |
| A partner's first Ghostfolio account, the one Ghostfolio makes at sign-up, stays in USD | When `scripts/wealth.sh` first saw it, it held an activity or a balance, a second account stood beside it or the partner had chosen a base currency, so the script left it: change its currency under **Accounts** |
| `make smoke` counts Ghostfolio accounts holding a security token | One was made in an account's settings, or an account was made by the anonymous sign-up on a route round the gateway, and `POST /api/v1/auth/anonymous` would sign in with it, around Authentik, were the gateway's refusal of that route gone. Delete an account neither of you made under **Admin Control > Users**, then clear the rest: `../tools/stack.sh . exec ghostfolio-db psql -U ghostfolio -d ghostfolio -c 'UPDATE "User" SET "accessToken" = NULL'`. An account made through Authentik needs none to sign in |
| Ghostfolio's sign-in returns with an error | Its `OIDC_ISSUER` must equal Authentik's issuer exactly, trailing slash included, or it refuses the ID token. The gateway's `make validate` compares it |
| `make smoke` says Wallos has no account yet | The stack step's `scripts/wallos.sh` did not make it, and whoever reaches Wallos first would register the account you both share: `sudo ./scripts/wallos.sh` makes it now, and says why it could not |
| `make smoke` says Wallos holds more than one account, or none keyed to the claim | `sudo ./scripts/wallos.sh` keys the first account while none holds the key, and otherwise names each account and what is wrong. A key it did not set, from an account keyed by hand or under another `OIDC_USER_IDENTIFIER`, stays until cleared: `../tools/stack.sh . exec -u www-data wallos php -r '(new SQLite3("/var/www/html/db/wallos.db"))->exec("UPDATE user SET oidc_sub = NULL");'`, after which the script keys the first account alone. Delete an account neither of you uses in Wallos's admin page |
| `make smoke` says Wallos sent a stranger on rather than asking them to sign in | **Disable Login** is on in its admin page, which signs every visitor in as the shared account: switch it off |
| Wallos answers `oidc_user_not_found` after Authentik | No account holds the household's claim: `sudo ./scripts/wallos.sh` keys the couple's account to it |
| Wallos reports its OpenID settings invalid at sign-in | It could not reach Authentik from the server: `SSRF_ALLOWLIST` is not `auth.${DOMAIN}`, the `extra_hosts` pin is missing, or the firewall's exception for `172.29.1.12` is not loaded |
| Wallos is running and unhealthy, and serves nothing | A release older than 5.10.2 on a VM booted without IPv6: its nginx listens on `[::]:80` alone, and only from 5.10.2 does its start script move it to IPv4. Move Wallos to its pin, or remove `ipv6.disable=1` and reboot |
| `make smoke` says a linkding account has a usable password | Someone gave one a password, with `createsuperuser` or in its admin pages. It signs in by a posted form, round Authentik. As 33, `../tools/stack.sh . exec -u 33:33 linkding python3 manage.py shell -c "from django.contrib.auth import get_user_model; [(u.set_unusable_password(), u.save()) for u in get_user_model().objects.all()]"` |
| A partner cannot sign in to linkding | Their Authentik account has no e-mail address, or one another account here already holds |
| `make smoke` says openGym does not offer Authentik alone, or takes a profile from whoever reaches it | The running container predates the stack's settings, which `make validate` pins: `make reload` recreates it |
| An administrator's device lost its openGym passkey | Sign in through Authentik, as every profile can. A profile with no other way in: `../tools/stack.sh . exec opengym-api node recover.js "<profile name>"` prints a recovery code (good once, for a day) and signs that profile out everywhere. Open `https://gym.${DOMAIN}/?link=<code>` on the device and choose **Create passkey**: with Authentik the only way in, the sign-in screen has no **Lost access?**. With several profiles of that name, it lists them and `--id <id>` picks one |
| openGym holds a profile neither of you made | It was made by passkey before openGym signed in through Authentik, or by an invite code an administrator made. Put your own account ID (Settings, Account) in `OPENGYM_ADMIN_UIDS`, `make reload`, disable that profile in the admin dashboard, then empty `OPENGYM_ADMIN_UIDS` again |
| openGym's `/api/health` answers 503, or it saves nothing | Its server cannot write `CONFIG_ROOT/opengym`: the disk is full, or the tree belongs to another account, as in the row on a container that cannot write its own tree below |
| openGym's notifications never arrive, and `../tools/stack.sh . logs opengym-api` names each push that failed | Intended: its server reaches nothing outside the VM, so no push service can be reached. Turn notifications off in openGym's Settings on each device (docs/04-security.md, What remains) |
| The `env` step refuses: a directory holds a database and a secret is empty | `.env` lost the value the database was made with. Put it back from the `.env` it was made with, or from an archive's `env.age` (docs/01-proxmox.md, section 4), or remove that directory to start the database afresh, losing what it holds |
| The `env` step asks for `SSO_SEED`, or says it and a client secret are both empty | `.env` holds neither the seed nor a secret it would derive: pipe the gateway's `make vm-env VM=personal` into `make env-import` here (docs/02-install.md, section 3), or type it when the step asks, on a terminal, without echo |
| `make validate` notes a client secret is not what `SSO_SEED` derives | It was set by hand, as before the seeds, and still signs in while the gateway's copy is the same. Empty it and `make reload` to derive it, once the gateway's is derived too |
| `make up` or the `stack` step says a service is left out, or stays as it is, as its image is not here | The registry refused the image, holds none or did not answer: the lines above say which. Docker Hub limits anonymous pulls by address, and a pull tried again later passes. `make up` tries each again, and builds one made here (docs/registry.md at the root) |
| `make up` or the `stack` step says a service is left on the image it has | The archive that comes before its move failed, and the lines above say why. Mend it and `make up`, or `make up NO_BACKUP=1` where the new image is what mends it (Updating, above) |
| Every command that renders the stacks stops with `required variable ... is missing a value` | `.env` lacks it: one of the four sign-in secrets, which the `env` step derives from `SSO_SEED`, or a secret `make reload` generates |
| `make smoke` says a mailbox's Gmail watch has lapsed | Gmail ended it, seven days after Inbox Zero last asked, and no new mail there is processed. The relay renews each every six hours: `../tools/stack.sh . logs inbox-zero-relay` names a renewal Inbox Zero refused. Signing in to Inbox Zero again renews it at once |
| `make smoke` says the relay's last pull was not answered, or `inbox-zero-relay` is unhealthy | Its state names why: Pub/Sub refusing the pull (the service account lost Pub/Sub Subscriber on the subscription, or the subscription was deleted), Google refusing the key (deleted in the console: `make inbox-google` makes a new one) or no route to Google. Notifications wait in the subscription seven days, and Inbox Zero reads each mailbox's history from where it stopped, so none is lost in that time |
| `make smoke` says the webhook refused the relay's notifications | `INBOX_ZERO_PUBSUB_TOKEN` differs between the two containers, which `make validate` fails, or one was recreated before the other: `make reload` |
| Inbox Zero restarts at every start, its log ending in a migration's failure | It serves only once every migration has applied (docs/decisions.md). Its Postgres refused it, or a migration failed: the lines before name which. `make backup` keeps the dump of the database as it was |
| Connecting Gmail, or Google's own sign-in, says the app is blocked | The Google address is not a test user of the consent screen while it is in Testing: add it, or publish the app (docs/02-install.md, section 7, step 2) |
| Signing in to Inbox Zero ends on its error page with `missing_user_info` | Authentik gave no vouched-for address: the account has none, or its attribute `email_verified` is not `true`. An administrator sets it once the address is known to be that partner's (docs/02-install.md, section 2) |
| Signing in ends with `signup_not_allowed` | The address Authentik holds for that partner is not in `INBOX_ZERO_ALLOWED_EMAILS`: add it and `make reload` |
| Signing in ends with `account not linked` | Google's own sign-in made an account with that address since Inbox Zero last started, and the start links each one: `../tools/stack.sh . restart inbox-zero` |
| Signing in ends with `invalid_provider` and `token_response_not_found` | Authentik refused the client: this `INBOX_ZERO_SSO_CLIENT_SECRET` is not the gateway's `INBOX_ZERO_OIDC_CLIENT_SECRET`, or the gateway's `make reload` has not made the client yet. Copy the seed again, empty the secret and `make reload` here, or reload the gateway first |
| The household's sign-in page says signing in did not start | Inbox Zero holds no client to sign in through: `../tools/stack.sh . logs inbox-zero` names why in a line starting `[sso]`, most often an empty `INBOX_ZERO_SSO_CLIENT_SECRET`. **Sign in with Google instead** still works meanwhile. With `Too many requests`, this address started more than three sign-ins in ten seconds, three times over: wait a minute and open the page again |
| Each partner must link their mailbox again every week | The consent screen is still in Testing, where Google ends each refresh token after seven days: publish it, docs/02-install.md, section 7, step 2 |
| `make smoke` says Inbox Zero's bridge failed its round trip | `inbox-zero-kv` or `inbox-zero-cache` is down, or their password differs: `../tools/stack.sh . logs inbox-zero-kv`. Inbox Zero cannot link a mailbox meanwhile |
| `make validate` says `NAMETAG_SSO_CLIENT_SECRET` and `SSO_SEED` are both empty | `make circle` derives it once `SSO_SEED` is set, asking for the seed on a terminal while it is empty (docs/02-install.md, section 8) |
| Nametag sends a partner back to its sign-in page after Authentik, and its log says `OIDC login rejected: provider did not verify email` | Authentik sent `email_verified` other than `true`: an administrator sets the partner's account attribute `email_verified` to `true` once the address is known to be theirs (docs/02-install.md, section 2) |
| Nametag's sign-in page offers Authentik and the gateway answers it with an error | The VM's `NAMETAG_SSO_CLIENT_SECRET` is not the gateway's `NAMETAG_OIDC_CLIENT_SECRET`, as its `SSO_SEED` is not the gateway's `PERSONAL_SSO_SEED`. Copy the seed again, empty the secret and run `make reload` on the VM |
| `make smoke` says Nametag's daily calls last ended failed | `journalctl -u personal-circle.service` names the call. Reminders that failed are named in `../tools/stack.sh . logs nametag`, most often the mail server refusing the account. `sudo scripts/circle.sh --run` tries again |
| Nametag's reminders never arrive | `NAMETAG_MAIL_HOST` is empty, and each waits for it, which `make validate` notes, or the reminder is set to a channel other than mail, which the firewall stops (docs/03-services.md) |
| `make smoke` says Nametag's database lacks migrations, or Nametag restarts at every start | Its entrypoint migrates at every start and stops at a failure: `../tools/stack.sh . logs nametag` names it. `make backup` keeps the dump of the database as it was |
| `make smoke` says openNutrition's sign-up reads open, or allows another origin | `REGISTRATION_OPEN`, `LOGIN_REQUIRED` or `INTEGRATION_ORIGINS` in `stacks/nutrition.yaml` was changed, which `make validate` fails: put it back and `make reload` |
| `make smoke` says openNutrition has no account yet | Nobody has made one, and the first made is its admin: make yours now (docs/02-install.md, section 9, step 3) |
| `make smoke` says openNutrition's database lacks the bundled food data | Its load failed or never ran: `sudo scripts/nutrition.sh --seed` loads it, and `../tools/stack.sh . logs opennutrition-seed` names a failure |
| `make smoke` says openNutrition's database lacks migrations, or openNutrition restarts at every start | Its server migrates at every start and stops at a failure: `../tools/stack.sh . logs opennutrition` names it. `make backup` keeps the dump of the database as it was |
| openNutrition's **Connect openGym** says the code is wrong or expired, or `make smoke` says it cannot open openGym's server | A code from openGym lasts five minutes and works once: make another. Otherwise the profile `gym` is off, or openGym's server is down or not at its fixed address, which `make validate` fails |
| openGym's **Sister apps** cannot reach openNutrition | The browser is not on the LAN or the VPN, which the gateway's route for it requires, or the code has lapsed after ten minutes: make another in openNutrition |
| A partner wants openNutrition's hold on their openGym session ended | Disconnect openGym in openNutrition, then **Sign out everywhere** in openGym, which ends the session openNutrition copied (docs/04-security.md) |
| `make smoke` says Dawarich offers its first-run page | The running container predates the command that shuts it, which `make validate` holds: `make reload` recreates it. Until then the gateway refuses the page. If somebody opened it first, the check on Dawarich's accounts names theirs |
| `make smoke` counts Dawarich accounts not made by a sign-in through Authentik | Dawarich's administrator made one under **Settings, Users**, or somebody did on its first-run page. It takes no password, and its key still opens its API: delete it there. `../tools/stack.sh . exec dawarich-db psql -U dawarich -d dawarich -c "SELECT id, email, created_at, admin FROM users WHERE provider IS DISTINCT FROM 'openid_connect'"` lists them |
| `make smoke` says Dawarich's database lacks migrations, or Dawarich restarts at every start | Its entrypoint migrates at every start and stops at a failure: `../tools/stack.sh . logs dawarich` names it. The archive made before the move holds the database as it was |
| `make smoke` says PostGIS's functions are not the image's | The database's image was moved by hand or `scripts/places.sh --settle` failed as it moved: `sudo ./scripts/places.sh --settle` updates them, and says why it could not |
| A phone's positions do not arrive in Dawarich | The phone is off the LAN and its VPN is off, or its key was made anew: scan the code again (docs/02-install.md, section 10, step 4). The gateway answers 418 to a path it does not pass, and Dawarich 401 to a key it does not know. OwnTracks and Overland carry the key in the address, never as a password |
| An import into Dawarich says completed, with too few positions or none, or hours later still says processing, or failed | The VM or Dawarich stopped while it ran. One that was let stop runs again by itself, within an hour of the next start as a rule. One cut by a power cut or by Dawarich's memory limit does not, and Dawarich calls it failed after six hours: send the same file again, and nothing is stored twice |
| Dawarich stopped and started by itself in the middle of an import or an export | It reached its 1 GiB of memory, most often on one file read whole, such as an OwnTracks `.rec` past about 100 MB: `journalctl -k -g oom` names it. Send the file in parts, or as GPX, which is read piece by piece |
| `make validate` says the profile `inbox` is on and `.env` lacks a value, or `make inbox` refuses with no terminal | `make inbox` asks for each one on a terminal, a secret without echo, or takes them from a file with `FROM=`, as `KEY=VALUE` lines. While Inbox Zero is not wanted, `make inbox OFF=1` takes the profile out and keeps its data (docs/02-install.md, section 7) |
| The household mirror alerts, or `make smoke` says its last run failed | docs/06-household.md, section 8 |
| `make smoke` says the budgets differ from the household's model | A rule, the IOU account or the `Shared` group was changed in Actual, and the mirror copies whatever the rules now split. The lines after it are `make household-check`'s, naming each. `make household` puts back what is the job's and reports the rest (docs/06-household.md, section 3, step 6) |
| `make smoke` says a mirror run held the household job's lock throughout | A run outlasted the check's five-minute wait for the lock, or is stuck, and the check could not run: `journalctl -u personal-household`, and `../tools/stack.sh . podman ps` for a `personal-household-run-*` container |
| `make smoke` says `HOUSEHOLD_TOKEN` is an administrator's session | It is a partner's token, which would let the job open every budget on the server: use `actual-bot`'s (docs/06-household.md, section 3) |
| A LAN host other than the Pi reaches an app directly | `table inet personal` is not loaded: `make firewall-check`, then `make firewall` |
| `make smoke` says a container opened published ports at the VM's own address | The loaded `table inet personal` lacks its drop of a DNAT'd connection that is not the Pi's, an older ruleset or one edited by hand: `make firewall-check`, then `make firewall` |
| `make smoke` says a container reached its neighbour | Table inet personal_netns is not in the account's namespace, or its drop for that bridge is gone: `make validate` names a template without it. `make firewall` applies it to the namespace at once, and each unit applies it again as its container starts |
| `make smoke` says `PI_LAN_IP`:80 answered this VM | Proxmox's firewall around the VM is not in force. The datacenter's firewall may be off, or `/etc/pve/firewall/<vmid>.fw` missing or without `enable: 1`. The VM's network device may have Firewall unticked, or ticked but pending until the VM is shut down and started from Proxmox (docs/01-proxmox.md, section 6) |
| `make smoke` says this VM could not open `PI_LAN_IP`:443 | The Pi or Traefik is down, the gateway's CrowdSec banned the VM's address, or the host's Proxmox file predates a change of `PI_LAN_IP`: `make proxmox-firewall`, and write it again |
| `make smoke` says `VM_PERSONAL_HOST` is a DHCP lease | The VM took its address from the router. Proxmox's firewall passes no DHCP, so the lease would lapse. Fix the address in the VM (docs/01-proxmox.md, section 1) |
| Something on the VM no longer reaches an address at home | Proxmox's firewall refuses the VM everything at home but `DNS_SERVERS`' 53 and the Pi's 443 and 3128, by design (docs/01-proxmox.md, section 6). The VM's **Firewall > Log** names what was dropped |
| A container started by hand with `../tools/stack.sh . podman run` reaches the internet and nothing at home but the Pi's 443 | By design: it leaves through pasta as the account's own sockets, which table inet personal's output chain holds to `DNS_SERVERS`, the Pi's 443 and the internet (AGENTS.md section 2). Test a host at home from the VM itself, not from a container |
| `make validate` fails the firewall's shape: a chain accepts more than it should or lacks a drop, or a set holds more than `.env` gives it | `config/templates/nftables/personal.nft.tmpl` was changed so that the LAN, SSH or a bridge would reach more than the house allows. The line quotes the rule as nft prints it, and AGENTS.md section 3, invariant 16, gives the shape it must keep. Where nft could not list the table, `make validate` notes instead that the shape was not checked |
| `host-prep.sh`, or the `host` step, says the account is another UID on this host | An account of that name was made by hand, before this repository made it, and the firewall and the files are kept by `PUID`. `usermod -u` and `groupmod -g` it to `PUID` and `PGID`, as the message says, then run the step again |
| SSH to the VM is refused from an admin machine that used to reach it | `ADMIN_SUBNET` changed and the host's Proxmox file did not: `make proxmox-firewall`, and write it again. The Proxmox console still works |
| `make smoke` says `traefik.`, `dns.` or `vpn.${DOMAIN}` answered this VM anything but 418 | The gateway serves this VM its recovery tools: its `recovery-refused` does not name `VM_PERSONAL_HOST`, the Pi has not run `make reload` since it was pulled, or the gateway's `VM_PERSONAL_HOST` is not this VM's address |
| `make smoke` says `traefik.`, `dns.` or `vpn.${DOMAIN}` served this VM a certificate it does not trust | What answers at `PI_LAN_IP`, port 443, is not the gateway's Traefik with its wildcard: `PI_LAN_IP` in `.env` is not the Pi's address, or the Pi serves Traefik's default certificate because ACME has not issued, which the gateway's `make smoke` names |
| `make backup` fails: `personal-ghostfolio-db is not running` | The database was not dumped, and its files are never archived: `make up`, then `make backup` |
| `make backup` refuses, or `make smoke` says, a restore has not finished | A restore failed after moving `CONFIG_ROOT` aside. Run it again to finish it. If `CONFIG_ROOT` is known good without that, remove `/var/lib/selfhost-personal/restore-unfinished` |
| `make drill` fails with `podman could not run pg_restore` or `could not load` | Podman could not pull the stack's Postgres image into the account's images. Podman's own line before it says why. The archive was not judged: `make drill` once the pull succeeds |
| The push fails: the credential deleted the probe it wrote | The key can delete, so a compromised VM could delete every copy: give rclone a key that can write and list but not delete ("The copy off the VM", above) |
| The push fails: rclone has no remote named ... | `sudo rclone config`, as root, which the timer runs as |
| A container cannot write its own tree | Its owner was changed, typically by hand after a copy: `sudo ./scripts/host-prep.sh` gives each declared tree's top its owner back. For what is below, `PUID:PGID` for everything but `linkding/`, which is 33:33 |
| `sudo nft list tables` names no `inet personal` after firewall work | Something flushed the whole ruleset, and the VM's own table went with it: the hold on what reaches the published ports and on the account's egress. The containers run on, as their rules are in the account's own namespace. `sudo systemctl restart nftables` loads it again. `firewall.sh` never flushes, and its drop-in stops `systemctl restart nftables` doing it |
