# Operations

## Updating

Every image is pinned to an exact release. `make check-tags` asks each
registry what is newer and changes nothing. A release published only in
another tag shape is reported as such. linuxserver publishes Jellyfin 12.4
with no plain `12.4`, as build tags such as `12.4ubu2604-ls57` and as
`version-12.4ubu2604`, which follows that release's newest build as the
other linuxserver pins' plain tags do. That is Jellyfin's pin, so the next
release in its shape reads as newer (docs/decisions.md). A tag that names
only a line, with fewer parts than the pin, counts once that line has a
release: one that points at a release candidate alone is not newer. To move
a pin, edit its stack file, reading the release notes first when the leading
version changes (marked `!`), and note anything surprising in
docs/records.md. Then:

```bash
make update        # validate, pull, recreate what changed
make smoke
```

`./scripts/check-tags.sh --min-age DAYS` counts a newer release only once it
was published DAYS days ago or more, and reports a pin whose newer releases
are all younger as waiting. `--json` prints the same as one JSON document
and exits 0. The Pi's admin dashboard runs it that way, as
`--json --min-age 3` from a directory beside the gateway's, and shows which
pins have an update at least three days old.

linuxserver rebuilds a release tag weekly with its base image's security
fixes. Renovate proposes the new digests once a week, so they arrive with a
`git pull`, then `make update`. Two pins are held on purpose, each with its reason in `scripts/check-tags.sh`:
Postgres (a major is a migration once there is data) and Profilarr (V2 is a
closed beta).

Dispatcharr runs from one image twice, as its web container and as its
Celery workers, so its two pins in `stacks/vpn.yaml` move together, and
`make validate` fails them apart. On a VM that ran Dispatcharr's all-in-one
image, the first `make up`, `restart` or `update` after the move carries its
database into Dispatcharr's own Postgres (`scripts/dispatcharr-db.sh`). It
stops Dispatcharr while the carry runs and leaves the old cluster and its
dump where they were, the way back. Once Dispatcharr has run well
on the new cluster, `make dispatcharr-db DROP_OLD=1` removes both.

Dozzle's agent moves with the gateway's Dozzle, never alone: the hub only
marks an agent on another release outdated, and an RPC either adds is one
the other lacks, so the gateway's `make validate` fails the two apart while
`logs` is on. Move both pins in one sitting, pull both checkouts, then run
`make reload` on the gateway and here.

Two pins are not images: Jellyfin's SSO plugin and Intro Skipper, each with
its version and two hashes together, in `scripts/jellyfin-sso.sh` and
`scripts/jellyfin-plugins.sh`. Intro Skipper's also carry
`INTRO_SKIPPER_ABI`, the Jellyfin release its build targets.
`make check-tags` reports a newer release of either built for the pinned
Jellyfin. A Jellyfin major needs a plugin built for it first, which is why
`check-tags` compares only releases the pinned Jellyfin loads: built for its
release line, and for no later release than it. Jellyfin 12.4 loads the SSO
plugin's 4.0.0.4, built for 10.11, and none is built for 12 yet, so
`check-tags` compares builds for 10.11 until one is.

To move the SSO plugin, read its changelog, set `SSO_VERSION`, download the
release and set `SSO_SHA256` to its `sha256sum`, then `make sso`. The script
refuses a download that does not match, and then an archive whose assemblies
do not match `SSO_ASSEMBLIES`, naming their hash. Set `SSO_ASSEMBLIES` to
that and run `make sso` again: it installs the new version, removes the old
one and restarts Jellyfin once.

Intro Skipper moves the same way, with `make plugins` in place of
`make sso`, and `INTRO_SKIPPER_ABI` set to the later of the release its
manifest names and the Jellyfin release whose assemblies it references:
12.0.6.0's manifest named 12.0 while it referenced 12.2's. A build may
migrate the plugin's own databases as it loads, as 12.0.8.0 does, and the
older build does not undo that, so `make backup` first: the archive holds
them.

Jellyfin and Homarr each migrate their database forward as they start, and
never back, so run `make backup` before moving either. To go back, check out
the commit before the move and restore that archive, which takes every app
back to it, not that one alone. `scripts/homarr.sh` also speaks Homarr's own
internal API, which a release may change without notice: after
`make update`, run `make dashboard` and `make smoke`, which name any call
the new release refuses, and any background job it adds or drops.

A pull that adds a variable the stacks require stops every command that
renders them, `make up`, `make update`, `make restart` and `make validate`
among them, until `.env` holds it: `tools/quadlet.py` reads every service
whatever the profiles. The command names the variable, as in
`required variable HOMARR_SECRET_ENCRYPTION_KEY is missing a value`. The
units already installed run on, and heal's timer with them. After such a
pull, run `make reload` first, whose `env` step fills in the keys it
generates, or `./scripts/setup.sh --only env` for that step alone.

A pull that moves a secret into a file the host step writes is the same.
gluetun reads its key from `/etc/selfhost-media/wireguard_private_key`, and
`make up`, `make update` and `make restart` refuse while the file is
missing, rather than let systemd stop gluetun and fail to start it again.
With the `qui` profile on, qui reads its session secret from
`/etc/selfhost-media/qui_session_secret`. While that is missing, the first
two leave qui out, or as it is where it runs, and `make restart` refuses.
Run `make reload` after such a pull, and after changing
`WIREGUARD_PRIVATE_KEY` or `QUI_SESSION_SECRET`.

To give the VM a new Mullvad key, empty `WIREGUARD_PRIVATE_KEY` and
`WIREGUARD_ADDRESSES` and run `make reload` on a terminal: its `vpn` step
registers a new device with the account number. The old device stays on the
account, and counts towards its limit, until it is removed on Mullvad's
account page.

## The download side

`make downloads` converges what `config/static/downloads/downloads.yaml`
declares, and `make downloads CHECK=1` compares it, as `make smoke` does
daily. To add an indexer, declare it under `indexers:` with any account in
`.env`, then `make downloads`: Prowlarr tests it against its site, and every
\*arr that can search it gets a copy. To keep one switched off, give it
`enable: false` there, as the next `make downloads` switches on one that was
switched off in Prowlarr's page alone. A private tracker is refused while
`seeding` is false (docs/03-services.md, seeding). One whose site refuses its
account fails, and a new one stays switched off until `.env` is right. Each
`make downloads` asks such a site again, as only its answer tells. One whose
site does not answer is kept, switched on, since Prowlarr asks it again by
itself. A Usenet one alone waits switched off, for the next `make downloads`.
After a failure Prowlarr holds an indexer back for a while, and each \*arr its
copy, longer after each failure, so a search can come back empty until then.

What went by is named again at the end of `make downloads`, under up to
three headings: what a fault on this VM keeps from being in place, what
waits for something outside that did not answer, and what is in place while
its site or server does not answer. The first two fail it, and it tries
again when it is next run. The third fails nothing and needs nothing run.

A change to a definition in `config/static/prowlarr` reaches Prowlarr at its
next definition update, which `make downloads` asks for, or which Prowlarr
runs daily and as it starts. A word added to an indexer's `must_not_contain`
reaches each \*arr's release profile for it. Jellyfin's connection in Sonarr,
Radarr and Lidarr waits for `JELLYFIN_API_KEY`, and Seerr's Radarr and Sonarr
for Seerr's setup and `SEERR_API_KEY`. Bazarr's integration waits for
`BAZARR_API_KEY`. The `jellyfin` and `firstrun` steps make each before the
`downloads` step, which otherwise says what it waits for.

qui's instance, qBittorrent by its API key with Local file access,
and its orphan scan's grace and Auto-cleanup, are `make downloads`'s too,
under `qui:`, so a change to them in qui's Settings fails `make smoke`
until `make downloads` puts it back. Everything else in qui is the
household's own.

Aurral's sources are `make aurral`'s, from `.env`: qBittorrent, Prowlarr,
SABnzbd and slskd with their profiles on, and its Lidarr plugin with
`music`. A change to them in Aurral's Settings fails `make smoke` until
`make aurral` puts it back, as does turning on yt-dlp's source, aurral.org's
accounts or the local network bypass there. Everything else in Aurral, its
discovery, playlists, flows and users among them, is the household's own. A
key that changes in `.env`, Prowlarr's or Lidarr's, reaches Aurral at the
next `make reload`, whose `aurral` step follows `downloads`.

Audiobookshelf's sign-in and where it keeps covers and details are `make
audiobooks`'s, from `.env`, as is a library on `/data/media/books`. A change
to either in Audiobookshelf's settings fails `make smoke` until `make
audiobooks` puts it back, as does a missing library. Everything else in
Audiobookshelf, its users, collections, playlists and each listener's
progress among them, is the household's own. `make audiobooks` signs in as
`AUDIOBOOKSHELF_ADMIN_USER`, so a password changed in Audiobookshelf goes in
`.env` as well.

Profilarr's database stays at the commit `make downloads` cloned, and its
daily sync repeats that commit's profiles. A newer one is pulled in
Profilarr's UI, which the next sync carries into Sonarr and Radarr.
`make downloads` holds the branch, each instance and that each \*arr holds
the profiles `quality:` names, so a profile the database renames fails
`make smoke` until the file names it too. A request for something the
curated profiles refuse, a film only the Internet Archive or YTS holds,
waits in Radarr: give that film Radarr's own Any profile.

## Backups

`media-backup.timer` runs `scripts/backup.sh` nightly at about 03:15, each
time on this page being `TZ`'s, named in its timer whatever zone the VM
keeps ([the estate's docs/decisions.md](../../docs/decisions.md)):

- every SQLite database under `CONFIG_ROOT`, found by its header rather than a
  list, copied through SQLite's online backup API and checked with
  `quick_check`: a database file copied while it is written can restore to
  something that does not open, or opens and is wrong.
- Jellystat's and Dispatcharr's Postgres, through `pg_dump`. With its
  profile on, a server that is not running fails the backup: its data
  directory is never copied as files, so the archive would hold no trace of
  it. The night a database cannot be copied, the rest is written all the
  same, as `media-<date>-<time>.incomplete.tar.gz`, whose `LACKS` names what
  is missing. It counts as no backup, prunes no whole one and is not copied
  off the VM, the newest three are kept until a backup passes, and
  `restore.sh` takes one when it is named.
- the rest of `CONFIG_ROOT` as files, leaving out caches, logs, transcodes,
  `dispatcharr/recordings`, Homarr's Valkey dump, the live database files,
  the old cluster Dispatcharr's carry keeps, Ollama's models, which the
  `ollama` step pulls again at their pinned digest, and `rendered/`, which
  every `up` writes again.
- `.env` encrypted to `BACKUP_AGE_RECIPIENT`, or only its variable names when
  there is none: an archive is a weaker place for the stack's credentials
  than the VM. With a recipient that cannot be used, as `age` is missing or
  refuses it, the archive is written with the names, and the backup then
  fails and says why.
- a `MANIFEST` of checksums over all of it.

It keeps the newest `BACKUP_KEEP` archives in `BACKUP_DEST`, the one it has
just written always among them, and refuses to start unless `BACKUP_KEEP` is
a positive number: its timer never runs `make validate`. The library and
Dispatcharr's recordings, both in `DATA_ROOT`, are not backed up here.
docs/01-proxmox.md section 4 covers rebuilding the VM from the archive.

`media-drill.timer` runs `restore.sh --drill` weekly: it unpacks the newest
archive into a scratch directory in `BACKUP_DEST` (never `/tmp`, which
Debian 13 holds in memory), verifies every checksum, runs `integrity_check`
on every database and has `pg_restore`, in the Postgres image the stacks
pin, read every dump to its end. It
touches nothing live, which is why it can run unattended. Both refuse a
corrupted database and a tampered archive. That was tested.

`media-backup-push.timer`, installed only with `BACKUP_OFFBOX_REMOTE` and
`BACKUP_AGE_RECIPIENT` both set, runs `scripts/backup-push.sh` nightly at
about 04:15: each archive since the last it pushed, encrypted to the
recipient, copied with `rclone copyto` and its size checked on the remote,
then a `.pushed` marker beside it, which the prune removes with its archive.
It refuses to send anything in the clear, and fails when its key can delete.
docs/01-proxmox.md section 4 says which key to give it and how to fetch a
copy back. `media-offbox-verify.timer`, installed with it, reads the newest
copy back on the 1st and the 15th of the month at about 11:20 and fails
unless every byte is what left (`make backup-verify` runs it now). So an
expired, replaced or truncated object shows then and not on the day it is
needed, as does a key that can no longer read. `make smoke` fails when the
newest archive is more than 27 hours old, and, with a remote set, when the
newest copied off the VM is more than 28.

A backup, a drill and a restore take one lock,
`/run/selfhost-media/backup.lock`, so that only one runs at a time. A backup
waits up to an hour for the run that holds it and a drill up to half an hour,
each saying so, and then fails naming the lock. A restore refuses at once, so
run it again once the other has finished. A restore left at its prompt holds
the lock too, and a backup that starts meanwhile fails once its hour is up.
Holding the lock, each first removes what a run killed outright left in
`BACKUP_DEST`, and names it: a backup's `.staging-*` directory and
`media-*.tar.gz.partial`, and a drill's or a restore's `.unpack-*`. SIGKILL,
or a power cut, runs none of a run's own cleanup, and these are a copy of
`CONFIG_ROOT` or a whole archive unpacked.

To restore:

```bash
make restore ARCHIVE=/srv/backup/media/media-20260927-031500.tar.gz
```

It stops the stack, moves `CONFIG_ROOT` aside rather than deleting it,
unpacks the archive, reloads each Postgres dump into a fresh server in one
transaction, once its container has settled and with its app still down, and
starts everything again. The drill runs first. A restore of
an archive that fails it does not begin. From the moment it moves
`CONFIG_ROOT` aside until every app's data is back and the stack started, it
holds `/var/lib/selfhost-media/restore-unfinished`, and while that stands
`backup.sh` refuses and `make smoke` says so: a restore that stopped
part-way is finished by running it again, and its half-restored tree never
becomes the newest archive. A service that does not come up at the end does
not leave it unfinished. The restore names it and exits 3, and `make up`
tries it again.

A dump from before a move restores under the new release. Each loads into
its database's schema emptied first, in the one transaction with the load,
and the app's next start migrates it forward. A dump from Dispatcharr's
release before last loaded under the pin this way, its account and channel
kept (docs/records.md). A dump that does not load commits nothing, and fails
the restore naming the dump.

Dispatcharr's recordings are in no archive. They are in
`DATA_ROOT/recordings`, on the HDD, which Dispatcharr mounts at
`/data/recordings`, so a restore of `CONFIG_ROOT` leaves them where they
are. A recording made after the archive comes back as a file the restored
database does not list.

## Reinstalling from nothing

`make reinstall` removes what this VM's install made and installs it again, as
the gateway's own does for the Pi (`../tools/reinstall.sh`).

1. It validates `.env`, then takes a backup and drills it, and stops before it
   changes anything if either fails. `FROM=<archive>` uses that archive
   instead, and `NO_BACKUP=1` takes none. It refuses an archive that the
   backup at the install's end would delete, as the oldest of `BACKUP_KEEP`,
   and says how far to raise that.
2. It asks you to type `reinstall`, then stops the timers and the stack, and
   removes every `media-` container and `media_` volume and network, the
   stack's units, environment files and target, the schedule's units, the
   failure counters and `CONFIG_ROOT`, every app's data with it. AppArmor's
   profile for crun, which the host step turned off, comes back on.
3. It runs `setup.sh` from the start, so every app starts empty, as on a first
   install, and the install's last step archives that. With `RESTORE=1` it then
   restores step 1's archive over the new install. A step that setup went on
   without, such as an indexer that does not answer, does not hold that back.

It keeps `.env`, the backups, the media library in `DATA_ROOT`, the keys in
`/etc/selfhost-media` beside the stack's environment (the VPN's and Dozzle's
pairing among them), the firewall, the images and the packages. A run that
stops part way is recorded, and the next refuses until it is told what the
first started from, which it names: `make reinstall FROM=<archive>`, never a
backup of what the first left. `make purge` stops and removes alone, with no
backup: `make backup` first. `YES=1` asks nothing, for either. Run in a test
host on Debian 13 with Podman 5.4.2, against stand-ins for `setup.sh`, the
backup and the restore (the personal VM's docs/records.md).

## The namespace repair

A member joins gluetun's network namespace once, as it starts. Each member's
unit requires gluetun's, so systemd restarts the members with gluetun,
whether its unit was restarted or its container died and its `Restart=`
brought it back, and even a `podman restart` outside systemd comes back that
way: the unit sees its container stop and restarts, and the members follow
(observed on Podman 5.4.2). Whatever else leaves a member in an old
namespace, with no interfaces at all, has it fail closed and stay broken.
`media-heal.timer` runs `scripts/heal.sh` every two minutes. It compares
each member's namespace with gluetun's by inode and restarts only the
stranded members' units, as well as any member's unit that systemd stopped
restarting while gluetun was down and any whose start ended with it. A
member stopped by hand, or with its
profile out of `COMPOSE_PROFILES`, stays stopped. A container no unit runs,
one started by hand into gluetun's namespace, has nothing to restart it:
heal leaves it and rejoins the rest, then fails naming it.

`media-health.timer` runs `../tools/host-health.sh` every five minutes. It
checks each filesystem's space and inodes against `HEALTH_DISK_PCT`, which
may give a mount its own figure, and the memory available against
`HEALTH_MEM_PCT` of the total. It also checks any container's tasks against
`HEALTH_PIDS_PCT` of its PID limit. The figures are 85, 10 and 75 unless
`.env` says otherwise. Its first failure is held, since a library scan, an
import or a transcode can cross a threshold for a moment. The second in a
row is reported, naming what it crossed in sizes and per cents, and then a
reminder hourly while it lasts. A success clears the count. `make smoke`
reads the same figures, and fails while the timer is not running.

## Alerts

With `ALERT_URL` set, `scripts/alert.sh` reports each timer's unit that
fails: the unit, how it ended and the age of the newest backup, never a log
line. A unit that never started is reported as one, with how its start job
ended. Heal, the backup, the drill and the smoke test each wait for
`media.target` while the stacks start, at boot say, and the target's start
ends only once each unit of the stacks has started or failed to:

- `did not start: its start job ended 'timeout' after 20min`: the stacks
  took longer to start than the unit waits, fifteen minutes beyond its own
  time limit: heal 20 minutes, the smoke test 45, the drill 1 h 15 min and
  the backup 2 h 15 min, which then has no archive that night.
  `systemctl list-jobs` names what is still starting, and `make ps` each
  unit's state.
- `is still starting: its start job ended 'timeout'`: the stacks came up so
  late that the unit was still running when its job's bound ran out. Its
  own end is reported as well, should it fail.

With the stacks stopped, by `make down` say, none of them waits: each runs
at its time, and the smoke test fails naming what is down. Each runs again
at its next timer, so heal reports again every hour while the stacks hang in
their start.

## When something is wrong

| Symptom | Likely cause |
|---|---|
| `make smoke` fails a package not at its version, or setup's packages step stops | The step's own message names the package and what to do: one installed past its pin by hand is refused rather than downgraded, a version no source offers installs nothing, and a release other than Debian 13 (trixie) or a host with Docker's engine is refused, and the VM is installed again from a clean image. `make packages` runs the step alone. The gateway's docs/failure-modes.md has a row for each |
| Every namespace member unreachable after gluetun restarted | They hold the old namespace. `make heal`, or wait two minutes for the timer |
| `make downloads` notes that SABnzbd's news server waits for its host | `.env` names no news provider. Set `SABNZBD_SERVER_HOST`, `SABNZBD_SERVER_USERNAME`, `SABNZBD_SERVER_PASSWORD` and the port and connections the plan allows, then `make reload` |
| SABnzbd's news server fails its test, naming an untrusted certificate or a hostname mismatch | The provider's certificate names another host than `SABNZBD_SERVER_HOST`, or no public authority signed it. Use the host name the provider's own guide gives for TLS, which its certificate names. Lowering the check is not the fix: the account's password crosses that connection |
| SABnzbd's news server fails its test with an authentication error | The provider refused `.env`'s account: `make reload` sends `.env`'s password again once it is right. One changed in SABnzbd's UI is replaced by `.env`'s at the next converge |
| `make downloads` or `make smoke` notes that SABnzbd's news server does not serve it | The provider did not answer, or has no connection to spare, as the note says. SABnzbd asks it again by itself. Where it lasts, hold `SABNZBD_SERVER_HOST`, its port and its connections in `.env` against the provider's own guide |
| `make reload` stops at its seed step naming SABnzbd's port or API key | `sabnzbd.ini` was changed by hand. Stop it, `sudo ../tools/stack.sh . down sabnzbd`, then `sudo ./scripts/seed.sh --converge` puts back the port and `.env`'s key |
| `make reload` notes that SABnzbd believes `X-Forwarded-For` from more than the Pi, or SABnzbd's page through the gateway answers "Access denied" and its log names a peer not in `xff_trusted_hosts` | Its `sabnzbd.ini` was written before SABnzbd 5.2.0 took the list, or `PI_LAN_IP` changed since. Stop it, `sudo ../tools/stack.sh . down sabnzbd`, then `sudo ./scripts/seed.sh --converge` writes `.env`'s `PI_LAN_IP` there |
| `make smoke` fails because slskd is not signed in to Soulseek and has stopped asking | Its log says why: `sudo ../tools/stack.sh . logs slskd`. A refused login means another account holds `SLSKD_SOULSEEK_USERNAME`: empty both it and `SLSKD_SOULSEEK_PASSWORD`, and `make reload` makes a new account. A login elsewhere with the same account ends slskd's: `sudo ../tools/stack.sh . restart slskd` signs it in again |
| `make smoke` notes that Soulseek's server gives slskd no answer | It is down, or the tunnel's provider blocks it. slskd asks it again by itself for as long as that lasts |
| soularr fetches an album Lidarr then refuses | Lidarr's profile for music does not take that format: soularr's `allowed_filetypes` must follow it (docs/03-services.md, soularr). The album waits in `/data/soulseek/downloads/failed_imports`, and soularr skips it next time |
| `media-heal` fails with "no unit runs them to restart" | A container no unit of the stacks runs, one started by hand into gluetun's namespace, was stranded when gluetun restarted. The members have rejoined. `sudo podman rm -f` the container it names |
| `backup.sh` refuses, or `make smoke` says, a restore has not finished | A restore stopped part-way. Run it again, or, with `CONFIG_ROOT` known good, remove `/var/lib/selfhost-media/restore-unfinished` |
| `backup.sh` or a drill refuses, or the health alert says, that `/srv/media/data` or `/srv/backup` is not mounted | The library disk failed or came loose, and the VM booted without it (docs/01-proxmox.md, section 2). The host's **Disks** page shows its S.M.A.R.T. health, and `lsblk -f` in the VM whether `scsi1` is there. Once it is back, `make storage` mounts both, and `make up` starts the containers that waited |
| `media-drill` fails with "podman could not run pg_restore" | Podman could not pull the Postgres image the stacks pin, which nothing else keeps unless `stats` or `iptv` is on, and Docker Hub limits anonymous pulls. Podman's own line before it says why. The archive was not judged: `make drill` once the pull succeeds |
| `make up` or the `stack` step names a unit that keeps failing to start | That unit never turns healthy, and systemd restarts it for good. The lines under its name say why: the last of its log and of its unit's journal, which the commands beside it show whole. For `media-gluetun`, the next rows. Once it is fixed, `make up` waits again |
| `make up` or the `stack` step says a service is left out, or stays as it is, as its image is not here | The registry refused the image, holds none or did not answer: the lines above say which. Docker Hub limits anonymous pulls by address, and a pull tried again later passes. `make up` tries each again, and builds one made here (docs/registry.md at the root) |
| `make up` or the `stack` step says a service is left out, or stays as it is, as what comes before its start failed | The script that makes the service's first account, or Dispatcharr's database folder, did not finish, and its own lines above say why. Started all the same, the service would give that account to its first visitor. One that ran runs on, and one that did not has no unit until the script passes. `make up` runs it again |
| gluetun never becomes healthy. Its log shows handshake or i/o timeouts | The tunnel's port is not `VPN_ENDPOINT_PORT`, so the VM drops it: `sudo nft list chain inet media forward` shows the "nothing else leaves the VPN bridge" counter rising. Or the provider rejected the key or address |
| The `vpn` step says AdGuard on the Pi answers `api.mullvad.net` with `0.0.0.0` | The gateway's lists refuse Mullvad's names, and its `VM_MEDIA_HOST` is empty or not this VM's address. Set it there to this VM's address, run `make reload` on the gateway, then `./scripts/setup.sh --from vpn` here (the gateway's docs/decisions.md, The media VM resolves the names its own scripts call) |
| The `vpn` step says the account already has as many devices as Mullvad allows | It names each device with the date it was added. Remove one on Mullvad's account page, then `./scripts/setup.sh --from vpn` |
| The `vpn` step says `SERVER_COUNTRIES` or `SERVER_CITIES` names a place where Mullvad has no WireGuard relay, or that the two match none | A misspelt or retired location, with which gluetun would find no server, or with `OWNED_ONLY` on, a country where Mullvad owns no relay. The message lists Mullvad's cities in those countries. Correct `.env`, choosing a country where Mullvad owns relays before turning `OWNED_ONLY` off (docs/decisions.md), then `make reload` |
| gluetun healthy, but nothing resolves in the namespace | The DNS-over-TLS upstream is unreachable through the provider. gluetun's log names it |
| A LAN host other than the Pi reaches a UI directly | `table inet media` is not loaded: `make firewall-check`, then `make firewall` |
| An app given another at `VM_MEDIA_HOST` and its port times out, as Profilarr's Sonarr might | The VM's firewall drops a container's connection to a published port, which would otherwise reach the app round Authentik: give it the other's name (`http://sonarr:8989` and so on), or `localhost` inside gluetun's namespace (docs/03-services.md). `sudo nft list chain inet media forward` shows the count of "no container reaches a published port" rising |
| `make smoke` says a container opened ports published at `VM_MEDIA_HOST` | That drop is not in force: `make firewall-check`, then `make firewall` |
| An ad hoc `sudo podman run` reaches the internet but nothing at home, nor any container | `podman0`, the bridge of Podman's own network, is held to the internet and `DNS_SERVERS` by design. Run the container on the stack's network it means to test instead, `--network media_apps` say |
| `make smoke` says `PI_LAN_IP`:80 answered this VM | Proxmox's firewall around the VM is not in force: the datacenter's firewall is off, `/etc/pve/firewall/<vmid>.fw` is missing or lacks `enable: 1` (as an empty one does) or the VM's network device has Firewall unticked, or ticked but pending until the VM is shut down and started from Proxmox (docs/01-proxmox.md, section 6) |
| `make smoke` says this VM could not open `PI_LAN_IP`:443 | The Pi or Traefik is down, the gateway's CrowdSec banned the VM's address, or the host's Proxmox file predates a change of `PI_LAN_IP`: `make proxmox-firewall`, and write it again |
| `make smoke` says `VM_MEDIA_HOST` is a DHCP lease | The VM took its address from the router. Proxmox's firewall passes no DHCP, so the lease would lapse. Fix the address in the VM (docs/01-proxmox.md, section 1) |
| Something on the VM no longer reaches an address at home | Proxmox's firewall refuses the VM everything at home but `DNS_SERVERS`' 53 and the Pi's 443 and 3128, by design (docs/01-proxmox.md, section 6). The VM's **Firewall > Log** names what was dropped |
| SSH to the VM is refused from an admin machine that used to reach it | `ADMIN_SUBNET` changed and the host's Proxmox file did not: `make proxmox-firewall`, and write it again. The Proxmox console still works |
| `make smoke` says `traefik.`, `dns.` or `vpn.${DOMAIN}` answered this VM anything but 418 | The gateway serves this VM its recovery tools: its `recovery-refused` is missing, the Pi has not run `make reload` since it was pulled, or the gateway's `VM_MEDIA_HOST` is not this VM's address. The gateway's `make validate` names which (gateway/AGENTS.md section 8) |
| `make smoke` says `traefik.`, `dns.` or `vpn.${DOMAIN}` served this VM a certificate it does not trust | What answers at `PI_LAN_IP`, port 443, is not the gateway's Traefik with its wildcard: `PI_LAN_IP` in `.env` is not the Pi's address, or the Pi serves Traefik's default certificate because ACME has not issued, which the gateway's `make smoke` names |
| `make up` says `media-dozzle-agent` failed, and its journal says `statfs /etc/selfhost-media/dozzle-pair/...: no such file or directory` | The `logs` profile is on and the agent's pair is not written: `.env` lacks `DOZZLE_AGENT_CERT` or `DOZZLE_AGENT_KEY`, which `make validate` names, or `host-prep.sh` has not run since `logs` was added. Copy the pair from the gateway's `.env`, then `make reload` |
| `make up`, `make update` or `make restart` stops: "/etc/selfhost-media/wireguard_private_key, gluetun's key, is missing", or gluetun's journal says `statfs /etc/selfhost-media/wireguard_private_key: no such file or directory` | The host step has not run since this checkout moved gluetun's key into a file, or `.env`'s `WIREGUARD_PRIVATE_KEY` is empty, which `make validate` names. `make reload` writes it and restarts gluetun on it |
| The gateway's Dozzle lists no container of this VM, or shows it gone | The agent refuses its pair: the two `.env` files differ, or one side has not run `make reload` since the pair changed. The gateway's `make validate` compares them, and its `make smoke` asks the agent. `make smoke` here says whether the agent serves this `.env`'s pair. Or `logs` is off here and on in the gateway's `MEDIA_PROFILES` |
| The gateway's Dozzle shows this VM's logs but no action works | Intended: the agent's socket proxy refuses every write, whatever the gateway's Dozzle allows (docs/04-security.md, "Dozzle's agent") |
| `make smoke` says `media-dozzle-socket-proxy` started from another policy than `config/static/socket-proxy/dozzle-agent.cfg` | The policy changed in the checkout since the proxy started, a pull among the ways, and a comment counts: the proxy reads its policy only as it starts. `make up` restarts it, as it does each container that binds a file of the checkout changed since it started |
| Imports take as long as the download, and the disk fills twice | `torrents/` and `media/` are on different filesystems, or an \*arr sees them through two mounts. `host-prep.sh` refuses the first and `validate.sh` the second |
| `make smoke` says Bazarr hands its API key to anyone who opens it | Bazarr has no login, and with none its page carries the key to whoever loads it. The `firstrun` step of `make reload` adopts the key into `BAZARR_API_KEY`, and the `downloads` step then gives Bazarr the login `ARR_USER` |
| `make downloads` or `make smoke` notes that an indexer gave Prowlarr nothing | Its site is down, refuses the tunnel's address or shows Cloudflare's page, and `make downloads` says which. The indexer is in place, and Prowlarr asks it again by itself, so there is nothing to run. Where none of the sites answers, look at the tunnel first: `sudo ../tools/stack.sh . logs gluetun`. One that never answers can go from `indexers:` in `downloads.yaml`, then `make downloads` removes it everywhere |
| `make downloads` ends with "Not in place, for want of an answer from outside this VM" | Each line under it names what did not answer: the site Prowlarr fetches its definitions from, without which it cannot make an indexer, a Usenet indexer's site, or GitHub, where Profilarr's database is and whose profiles Seerr's servers wait for. Everything else is in place. `make downloads` tries again, and `make smoke` fails until it is done |
| Radarr finds releases for a film and grabs none | Its quality profile is one Profilarr syncs, which asks a score only a release from a ranked group reaches, and refuses YTS's and a release naming no group. Radarr's Interactive Search shows each release's score. Give the film Radarr's own Any to take what it finds |
| An \*arr's UI asks for a login after Authentik | Intended: Authentik authenticates the route, the app authenticates its user, because everything on the Pi reaches the VM as the Pi does |
| "Sign in with Authentik" returns to Jellyfin with an error | The provider's redirect URI is not exactly `https://media.${DOMAIN}/sso/OID/redirect/authentik`, or its slug is not `jellyfin`. `sudo ./scripts/jellyfin-sso.sh --check` says which half fails |
| Authentik signs someone in but Jellyfin refuses them | They are in neither `JELLYFIN_SSO_USER_GROUP` nor `JELLYFIN_SSO_ADMIN_GROUP` in Authentik |
| `make sso` or `make smoke` fails a local Jellyfin account `sso-…` | It was made in the dashboard with the prefix single sign-on gives Authentik's users, and whoever holds that Authentik username would sign in as it. Rename or delete it. A household member signs in through Authentik instead |
| `make smoke` says an account linked to Authentik also signs in with a password, or an empty one | Someone saved it on its user page in Jellyfin's dashboard, a rename included, which writes Jellyfin's default provider back, or single sign-on made or took it before `make sso` set the plugin's default provider. `make sso` marks it again, and Jellyfin then refuses every password for it. One without a password first gets a random one, which signs out its devices: each signs in again, a television by Quick Connect |
| `make sso` or `make smoke` cannot tell whether accounts have a password | Jellyfin's API does not say, so `jellyfin-sso.sh` reads `CONFIG_ROOT/jellyfin/data/data/jellyfin.db`, and could not. The reason follows the path. `database is locked` is Jellyfin writing for longer than the ten seconds the read waits: run it again. A missing table or column is a Jellyfin release that changed its database, which the script must follow before the pin moves. A link, a FIFO or anything but a plain file there is not Jellyfin's doing. Until it reads, no account is called sealed and no password is set |
| The local administrator's password is refused, or it is no longer an administrator | It was linked to Authentik on the plugin's `/SSOViews/linking` page and has since signed in through Authentik. That marks it as the plugin's, and sets its administrator right from the Authentik identity's groups, which takes the right away unless the identity is in `JELLYFIN_SSO_ADMIN_GROUP`. "Restoring the local administrator", below |
| The plugin's `/SSOViews/linking` page links or unlinks nothing | Jellyfin 12 refuses the header its client sends, `X-Emby-Authorization`. Remove a link through the API, as "Restoring the local administrator" does |
| Jellyfin's log warns that an `sso-` user has an invalid or missing authentication provider | Intended: the account names the SSO plugin as its provider, which Jellyfin does not have, so its own login refuses every password for it. Authentik and Quick Connect still sign it in |
| `make sso` says Jellyfin cannot read Authentik's discovery document | The line names which. `auth.${DOMAIN}` may not resolve (`DNS_SERVERS`, or AdGuard's rewrite on the Pi), or nothing accepts a connection (the gateway is down). No answer may come within 10 seconds, because this VM's firewall drops the request when its exception for `172.30.1.96` is not loaded as `.env` renders it (`make firewall-check`), or because the gateway is slow. The certificate may not be trusted yet, or the gateway answers 502 to 504 while Authentik starts. A 404 means no route yet, or Authentik without the `jellyfin` application, which the gateway's `make reload` declares. A 403 is the gateway refusing this VM's address. Otherwise an issuer names another `DOMAIN` |
| Every command that renders the stacks, `make up` and `make validate` among them, stops with `required variable HOMARR_SECRET_ENCRYPTION_KEY is missing a value` | `.env` has no key for Homarr. Run `make reload`, whose `env` step generates it, or `./scripts/setup.sh --only env` |
| `make dashboard` or `make smoke` says Homarr refuses `HOMARR_API_KEY` | The key was deleted in Homarr, or `.env` lost it, or a restore brought back a database made with another key: after a lost disk, the install made a new key for the empty database it found. Put back the key the database was made with, or empty `HOMARR_API_KEY` and run `make dashboard`: it resets `homarr-converge`'s password through Homarr's own CLI, on a one-off, and makes a new key |
| Homarr's check says it cannot read an integration's stored key | `HOMARR_SECRET_ENCRYPTION_KEY` is not the key Homarr stored it with, after a restore with another `.env`, say. `make dashboard` stores every key again |
| The `env` step refuses because Homarr's database exists and `HOMARR_SECRET_ENCRYPTION_KEY` is empty | `.env` lost the key. Put the old value back, or set a new one (`openssl rand -hex 32`) and run `make dashboard`, which stores every secret Homarr keeps again. Its API key survives a new encryption key |
| `make up`, `make update` or `make restart` says "/etc/selfhost-media/qui_session_secret, qui's session secret, is missing", or qui's journal says `statfs /etc/selfhost-media/qui_session_secret: no such file or directory` | The `qui` profile is on and the host step has not run since: `make reload` writes it from `.env`, generating `QUI_SESSION_SECRET` first if `.env` lacks it, and restarts qui on it |
| The `env` step refuses because qui's database exists and `QUI_SESSION_SECRET` is empty | `.env` lost the secret. Put the old value back, or set a new one (`openssl rand -hex 32`), `make reload`, then `make downloads`, which gives qui qBittorrent's API key again: under another secret its stored key does not decrypt, and qui's sessions end |
| `make firstrun` or `make smoke` says Seerr's settings name another Jellyfin, or none | Someone reached Seerr's setup before the `firstrun` step did, and named a Jellyfin of their own or signed in with Plex. They own that Seerr, and each Jellyfin password typed at it went to the address the message names: change those. Then start Seerr again from nothing: `sudo systemctl stop media-seerr`, `sudo mv` its folder in `CONFIG_ROOT` aside, as the message says, then `make reload`, whose `firstrun` step claims the new one. If the household gave it that address, put `jellyfin` and `8096` in Seerr's Settings, Jellyfin, then `make firstrun` |
| `make smoke` says qui serves its setup page | qui started with no account, outside `make up`, `make restart`, `make update` and the `stack` step, which make it first. `./scripts/qui-account.sh` stops qui and makes `QUI_USER`'s with `QUI_PASSWORD`, then `make up` starts it again. If anyone opened the page first, the account is theirs: stop qui, move its `qui.db` aside and run the two again |
| qui's password is lost | `sudo podman exec -it media-qui qui change-password --config-dir /etc/qui/config.toml --username <name>`, which asks for the new one. Without `--config-dir` it writes a configuration of its own into `/config`, which qui never reads |
| qui's Settings, Logs, will not save a change | Intended: its configuration file is the repository's, read-only, and the stack file sets the level |
| qui cannot reach qBittorrent | `make downloads CHECK=1` names what in qui's instance differs from `downloads.yaml`, or that its test fails and why, and `make downloads` puts it back, a changed `QBITTORRENT_API_KEY` among it. Otherwise qBittorrent is down, or gluetun, which carries its name, is restarting |
| qui's orphan scan, MediaInfo or file downloads say Local file access is off | Someone turned it off in Settings, Instances, which `make smoke` fails: `make downloads` turns it on again. qui sees `/data/torrents` as qBittorrent does |
| An \*arr finds an extract gone before it imports it | qui's orphan scan deleted it: Unpackerr's extracts sit beside their archive, named by no torrent, until imported. `make downloads` keeps its Auto-cleanup off and its grace period at 1440 minutes, and `make smoke` fails either changed. Read each preview before confirming it |
| `make downloads` or `make smoke` notes that qui keeps its own password, not `QUI_PASSWORD` | qui's password was changed in qui, and `.env` holds the old one, so qui's instance is neither compared nor converged. Put the new one in `.env` as `QUI_PASSWORD`, then `make downloads` |
| `qbit.${DOMAIN}` shows qBittorrent's own sign-in page, not qui | Intended while qui does not answer: the gateway's Traefik asks qui's `/health` every 10 seconds and sends `qbit.${DOMAIN}` to qBittorrent's WebUI until qui answers again, within seconds. qui's journal says why it stopped. With the `qui` profile off, qBittorrent's page is the one there is |
| qui's sign-in through Authentik fails before Authentik's page, and qui's journal says `OIDC provider discovery failed` | qui could not read Authentik's discovery document, and tries again at the next sign-in. As for Homarr's above, with qui's `172.30.2.76` as the address the firewall must admit to the Pi's 443. While it fails, qui's password form is hidden: take `QUI_SSO_CLIENT_SECRET` out of `.env` and `make reload` to sign in with the password |
| qui's sign-in through Authentik comes back to qui and fails, `failed to exchange token` | `QUI_SSO_CLIENT_SECRET` is not the gateway's `QUI_OIDC_CLIENT_SECRET`: `SSO_SEED` here is not the gateway's `MEDIA_SSO_SEED`, or one of the two secrets was set by hand. Or the gateway has not run `make reload` since its client was added. The gateway's `make validate` compares the two where it can read this `.env` |
| `make reload` says `SSO_SEED` is empty, so no sign-in secret is derived | The gateway's `MEDIA_SSO_SEED` has not reached this `.env`: pipe the gateway's `make vm-env VM=media` into `make env-import` here (docs/02-install.md, section 3), then `make reload`. Until then Jellyfin and qui keep their own logins |
| `make reload` notes that autobrr refused `AUTOBRR_USER` with `AUTOBRR_PASSWORD`, so no key was made | autobrr's account was made before them, or its password was changed in autobrr: put its own name and password in `.env` and `make reload`, or make a key in autobrr's **Settings > API keys** with the four scopes the note names and put it in `AUTOBRR_API_KEY` |
| `make reload` says Jellyfin refused `JELLYFIN_ADMIN_USER` with `JELLYFIN_ADMIN_PASSWORD` | `JELLYFIN_API_KEY` is empty or refused, and `.env` holds no administrator Jellyfin accepts: its wizard was completed by hand, or the password was changed in Jellyfin. Put the administrator's own in `.env`, or make a key in Dashboard, API Keys and put it in `JELLYFIN_API_KEY` |
| Authentik refuses someone who asks for qui | Intended: qui's client admits `gateway-admins` alone, as `qbit.${DOMAIN}`'s forward auth does |
| `make up`, `make restart` or `make update` says Aurral is not on this host yet | The `aurral` profile went into `COMPOSE_PROFILES` with no `make reload` since, so `CONFIG_ROOT/aurral` is not made, or Aurral's image could be neither pulled nor built, as the lines above say. `make reload` does both, then onboards Aurral before it serves |
| `make up`, `make restart`, `make update` or the `stack` step says where onboarding stands in Aurral's database could not be read | The image's `node` could not open `CONFIG_ROOT/aurral/aurral.db`, and the lines below the message say why. Aurral is left as it is until that is fixed |
| `make smoke` says Aurral offers its onboarding | Aurral started on an empty or reset database outside `make up`, `make restart`, `make update` and the `stack` step, which complete it first. `make up` stops Aurral, completes the onboarding on a one-off and starts it again. Until then the gateway refuses the onboarding to everyone |
| `make aurral` or `make smoke` says slskd does not name its download folder to Aurral | slskd holds Aurral's key without the administrator role. Put `role: administrator` back in `config/templates/slskd/slskd.yml.tmpl`, then `make reload`: slskd reads the rendered file again within seconds |
| `make aurral` or `make smoke` notes that slskd is not logged in to Soulseek | slskd's first start, or Soulseek's server refused its account, which `make smoke` names (docs/03-services.md, slskd). Aurral's Soulseek downloads wait for it, and nothing else does |
| `make aurral` says Aurral refused `AURRAL_API_KEY` | Aurral runs with a key other than the one in `.env`, as after a change to `.env` with no restart since: `make up` gives it `.env`'s |
| `make aurral` says Aurral has no Lidarr plugin | `config/static/aurral/plugins/lidarr` is missing from the checkout or not mounted: `git status` shows the first, and `make up` mounts it |
| Aurral's sign-in through Authentik fails as it comes back to Aurral | `AURRAL_SSO_CLIENT_SECRET` is not the gateway's `AURRAL_OIDC_CLIENT_SECRET`: `SSO_SEED` here is not the gateway's `MEDIA_SSO_SEED`, or one secret was set by hand. The gateway's `make validate` compares them |
| Authentik refuses someone who asks for Aurral | Intended for anyone in none of `jellyfin-users`, `jellyfin-admins` and `gateway-admins`, the groups Aurral's client admits. The gateway's `make invite` adds a person to one |
| `make up`, `make restart` or `make update` says Audiobookshelf is not on this host yet | The `audiobooks` profile went into `COMPOSE_PROFILES` with no `make reload` since, so `CONFIG_ROOT/audiobookshelf/config` is not made, or Audiobookshelf's image could be neither pulled nor built, as the lines above say. `make reload` does both, then makes Audiobookshelf's account before it serves |
| `make up`, `make restart`, `make update` or the `stack` step says whether Audiobookshelf's database has a root account could not be read | The image's `node` could not open `CONFIG_ROOT/audiobookshelf/config/absdatabase.sqlite`, and the lines below the message say why. Audiobookshelf is left as it is until that is fixed |
| `make smoke` says Audiobookshelf has no root account | Audiobookshelf started on an empty or reset database outside `make up`, `make restart`, `make update` and the `stack` step, which make the account first. `make up` stops Audiobookshelf, makes the account on a one-off and starts it again. Until then the gateway refuses `/init` to everyone |
| `make smoke` says Audiobookshelf's home leads elsewhere than `/login` | Audiobookshelf runs upstream's image, whose web client is built for a path below its host, not the one `images/audiobookshelf` builds: `make build`, then `make up` |
| `make audiobooks` or `make smoke` says Audiobookshelf refused `AUDIOBOOKSHELF_ADMIN_USER` with `AUDIOBOOKSHELF_ADMIN_PASSWORD` | The password was changed in Audiobookshelf's users page: put the one it holds in `.env` |
| `make audiobooks` or `make smoke` says Audiobookshelf is turning sign-ins away | Ten passwords failed at its form in ten minutes, whoever typed them (docs/04-security.md). Run it again once that time has passed |
| `make audiobooks` says Audiobookshelf kept its own value for a setting | Audiobookshelf skipped a value it does not accept, as a release that changes its settings would. Its log names the value: read the release's notes for the change |
| A book Bookshelf filed is missing from Audiobookshelf | Its watcher missed the change. Scan the library from its menu in Audiobookshelf, which reads the folder again and writes nothing in it |
| Audiobookshelf's sign-in through Authentik fails as it comes back to Audiobookshelf | `AUDIOBOOKSHELF_SSO_CLIENT_SECRET` is not the gateway's `AUDIOBOOKSHELF_OIDC_CLIENT_SECRET`: `SSO_SEED` here is not the gateway's `MEDIA_SSO_SEED`, or one secret was set by hand. The gateway's `make validate` compares them |
| Authentik refuses someone who asks for Audiobookshelf | Intended for anyone in none of `jellyfin-users`, `jellyfin-admins` and `gateway-admins`, the groups Audiobookshelf's client admits. The gateway's `make invite` adds a person to one |
| `make up`, `make restart`, `make update`, `make reload`, `make restore` or `make dashboard` says where onboarding stands in Homarr's database could not be read | The image's `node` could not read `CONFIG_ROOT/homarr/db/db.sqlite` as `PUID`: the reason is above the line. `make restart` and `make restore` stop there and start no service, and the others go on without Homarr. `database is locked` is Homarr writing for longer than the five seconds the read waits: run the command again. Otherwise `sudo ls -ln ${CONFIG_ROOT}/homarr/db` shows the owner |
| `make dashboard` says Homarr's onboarding is at its group step, or that the database has no `homarr-converge` | Homarr started before its bootstrap, and someone onboarded it on its own page. Nothing in it is kept outside the declaration: `sudo rm -r ${CONFIG_ROOT}/homarr/db`, then `make dashboard` |
| `make dashboard` says Homarr cannot read Authentik's discovery document | As for Jellyfin's single sign-on above, after the same wait, with Homarr's `172.30.2.75` as the address the firewall must admit to the Pi's 443, and a name that does not resolve meaning the `extra_hosts` pin is missing. The line names which |
| Homarr's check says its test of an integration failed and the service is down or not answering | That service is stopped or restarting, or, for one in gluetun's namespace, the namespace is being rebuilt after gluetun restarted (`make heal`). Nothing in Homarr differs. The check passes once it answers. A key it refuses is named as a difference instead, which `make dashboard` repairs: Jellyfin's too, which Homarr's own test cannot see, so the check also asks Jellyfin's `/System/Info` with it |
| `make dashboard`, `make validate` or `make smoke` says an integration waits for its key | Its key, which only the app itself makes, is empty in `.env`: the line names the variable and where the app shows it. Put it in `.env` and run `make dashboard`. Until then that integration and the widgets on it are left out, and nothing fails |
| A change made in Homarr's UI is gone | Intended: `make reload` and `make dashboard` put the declaration back, and `make smoke` names the difference until then. Change `config/static/homarr/dashboard.yaml` instead, or `custom.css` beside it for the look |
| The boards show no banner | The header image is not in Homarr as `config/static/homarr/dashboard.yaml` names it: removed from Homarr's images, or changed in the repository and not converged yet. `make smoke` names it, and `make dashboard` uploads it again and removes any it replaced. Without `header:`, no banner is drawn, by design |
| Someone taken out of a group still sees its board in Homarr | Homarr reads the groups at sign-in, so they keep it until their next one, at most 12 hours |
| Nobody new can sign in to Jellyfin, but devices already signed in play on | Authentik is down. Sign in as the local administrator, `JELLYFIN_ADMIN_USER`, until it is back |
| A torrent seeds on after it completes | It was force-started, which no share limit stops, and `make smoke` names it: stop it, and keep the \*arrs' qBittorrent client at Initial State "Started". Otherwise it seeds by share limits of its own or its category's: its indexer's Seed Ratio, its autobrr action's Ratio limit or what is set in qBittorrent: a limit, an action of Enable super seeding or a time limit matched as all. With the ratio at 0, `make smoke` fails a public torrent that seeds so: stop it and clear the limit, an indexer's in Prowlarr. A private tracker's torrent is noted |
| A private tracker reports a hit-and-run | Its indexer in Prowlarr has no Seed Ratio, so its torrents stopped as they completed. `make seeding` names each one. A torrent autobrr pushes straight to qBittorrent takes its limits from that action's Limits instead: a Ratio limit of 0 there leaves it to qBittorrent's 0, and a Seed time limit, or a time limit on its category, can stop it first. `make seeding` names the action. One autobrr hands to Sonarr seeds to Sonarr's indexer named as the autobrr indexer's External Identifier, `<name> (Prowlarr)` for a synced one. Radarr and Lidarr are presumed the same, not verified |
| Finished torrents stay in qBittorrent, stopped | The \*arr has not imported them (**Activity > Queue** says why), or its download client has Remove Completed off |
| `make smoke` says media-decluttarr exited and was restarted within five minutes: it exits some thirty seconds after each start | Every client it was given was refused at start, its key or password wrong, or an \*arr's language not English: `../tools/stack.sh . logs decluttarr` names each. One refused alone, or one that does not answer, is skipped instead, with a warning every cycle |
| `config-render` exited 1 | A template needs a token that is empty, usually one of the keys Janitorr reads, which `make firstrun` makes. `../tools/stack.sh . logs config-render` names it |
| A container cannot write `/config` | Its tree belongs to another account, typically after a migration: `sudo chown -R PUID:PGID` that directory |
| `make smoke` says the data tree is not as `host-prep.sh` leaves it | A folder it names was given to another account, by a container's start or by hand, or a link stands where one was. `make reload` gives each its owner back and names any link, which it changes nothing through. Then find what did it: an image whose start gives its mounts to `PUID` must mount no folder that holds another (docs/decisions.md) |
| `make smoke` or the health alert says a container runs under another AppArmor label than Podman's profile alone | It started while Debian's profile for crun was loaded, which the `host` step turns off. Its processes cannot signal one another, so a database hangs as it starts and is killed as it stops. `make setup` turns the profile off and makes each such container again (the estate's docs/decisions.md, Root's containers under Podman's AppArmor profile alone). Where the line names a `containers.conf`, take its `apparmor_profile` out first: with it, Podman gives no container a profile |
| `make smoke` notes that AppArmor refused containers' processes | Podman's profile refused a signal, a trace or the like, as it did to none of the ten services run under it for docs/records.md (AppArmor under Debian's kernel). `sudo journalctl -k -g DENIED` shows the program, what it tried and the label it met. A fault that `make setup` has put right since is noted for an hour, so look at the time of the latest |
| Removing an entry directly in `torrents/`, `usenet/complete/`, `media/` or another folder that holds others says "Operation not permitted" | Those folders are root's and sticky, so no service can rename a folder another mounts. An app's entry there is the app's: remove it in the app, or with `sudo` |
| A step, `dispatcharr-db.sh` or a restore stops on a path in an app's folder: a link, a file in a folder's place, a file that is not a regular one, or, for a restore, something already where a snapshot goes. Nothing was read, changed or put back through it | No app makes one on its own, so treat the app as compromised. Look with `sudo ls -la` at the path named, put the app's own file back from the tree a restore set aside or from a backup, and run the step again. An archive that carries one fails each restore the same way: restore an earlier one |
| Jellyfin shows every client as the Pi | `network.xml` lost the Pi from Known Proxies: Dashboard, Networking |
| Jellyfin or Seerr cannot fetch metadata | `media_direct` resolves only through `DNS_SERVERS`. Check that AdGuard answers there |
| An app or script of your own is refused 401 by Jellyfin | Jellyfin 12 takes a key or token only as `Authorization: MediaBrowser ...` or `?ApiKey=`, and refuses `X-Emby-Authorization`, `X-Emby-Token`, `X-MediaBrowser-Token` and `?api_key=`. Update the client |
| After Jellyfin's pin moved back, its log says `no such column` | It started on a database a later release migrated, which it cannot read. Restore the archive taken before the move ("Updating", above) |
| Tdarr downloads FFmpeg at every start | `ffmpegVersion` is set. Leave it unset for the FFmpeg the image carries |
| No skip button on an episode | Intro Skipper has not analysed it yet: episodes are analysed as they arrive, and the rest nightly by Dashboard > Scheduled Tasks > *Detect and Analyze Media Segments*. Otherwise this device's Settings > Playback > Media Segment Actions say *None*, or the library's Media segment providers leave Intro Skipper unticked |
| Intro Skipper's task fails at once, or Jellyfin no longer lists the plugin after an update | Its build does not match Jellyfin's. `make validate` fails a pin that does not. `make check-tags` names the build for the new Jellyfin, and its version, both hashes and `INTRO_SKIPPER_ABI` move together in `scripts/jellyfin-plugins.sh`, as the SSO plugin's version and hashes do. A missing Chromaprint in Jellyfin's FFmpeg also stops the task, and `make plugins` checks for it |
| `make plugins`, `make reload` or `make smoke` says Jellyfin's plugins directory holds something | Jellyfin loads a plugin from every directory there, through a link too, and from an assembly anywhere in `configurations`, so nothing belongs there but the pinned plugins and Jellyfin's own `.jellyfin-plugin` and `configurations`. The line after the list names them. Nothing was removed. Another version of a pinned plugin, left from before its pin moved: `make sso` or `make plugins` installs the pin and removes it. Beside the pin, nothing here put it there. The SSO plugin while `JELLYFIN_SSO_CLIENT_SECRET` is empty still signs people in through the providers on its page, with nothing holding it to its pin: uninstall it under Dashboard > Plugins and restart Jellyfin, or put the secret back and `make sso`. A plugin from Jellyfin's catalogue: uninstall it the same way. Anything nobody installed was written as Jellyfin's account, by Jellyfin or something in its container: copy it somewhere only root reads before removing it, as the record of what that account did |
| Films play until Jellyfin transcodes them, and `make smoke` fails the NVIDIA card | A kernel or driver update left the card without its module: `make gpu` says whether DKMS built it for the running kernel and loads it, and `make transcode` says what the card still does. docs/01-proxmox.md, section 3, has the rest |
| Jellyfin's unit fails, its journal saying `setting up CDI devices: unresolvable CDI devices nvidia.com/gpu=all` | `/var/run/cdi/nvidia.yaml`, the card's spec for Podman, is missing. The toolkit's `nvidia-cdi-refresh` writes it at each boot and after each driver upgrade, and `make gpu` runs it again. `journalctl -u nvidia-cdi-refresh` says why it failed |
| Containers lose all networking after firewall work | Something flushed the whole ruleset, netavark's table and the VM's own with it. `sudo systemctl restart nftables` loads the VM's table again, and `sudo podman network reload --all` netavark's, for every running container. `firewall.sh` never flushes, and its drop-in stops `systemctl restart nftables` doing it |

## Restoring the local administrator

When the local administrator, `JELLYFIN_ADMIN_USER`, was linked to Authentik
and has signed in through it, Jellyfin refuses its password, and it may no
longer be an administrator, so the dashboard cannot help. `JELLYFIN_API_KEY`
acts as an administrator. From the repository on the VM, list the accounts.
The key reaches curl in a file only you can read, written by `printf`, a
shell builtin: as an argument it would show in `/proc/<pid>/cmdline` to
every account on the VM while curl ran.

```bash
key="$(sudo sed -n 's/^JELLYFIN_API_KEY=//p' .env)"
api="http://$(sudo sed -n 's/^VM_MEDIA_HOST=//p' .env):8096"
hdr="$(mktemp)"    # mode 0600
printf 'Authorization: MediaBrowser Token="%s"\n' "${key}" > "${hdr}"
curl -fsS -H @"${hdr}" "${api}/Users" \
  | python3 -c 'import json, sys; [print(u["Id"], u["Name"]) for u in json.load(sys.stdin)]'
```

Then give the administrator's account, by its ID, Jellyfin's own provider
and the administrator right:

```bash
id=...
curl -fsS -H @"${hdr}" "${api}/Users/${id}" \
  | python3 -c 'import json, sys; p = json.load(sys.stdin)["Policy"]; p.update(IsAdministrator=True, AuthenticationProviderId="Jellyfin.Server.Implementations.Users.DefaultAuthenticationProvider"); print(json.dumps(p))' \
  | curl -fsS -H @"${hdr}" -H 'Content-Type: application/json' -d @- "${api}/Users/${id}/Policy"
```

Its password works again: sign in with it, not through Authentik. Before
anything signs in through Authentik as it again, remove its link and then
the file. Jellyfin 12 refuses the client of the plugin's `/SSOViews/linking`
page, so this does it through the plugin's own Add, which `make sso` writes
the provider with, keeping every other setting and link:

```bash
curl -fsS -H @"${hdr}" "${api}/sso/OID/Get" \
  | python3 -c 'import json, sys; c = json.load(sys.stdin)["authentik"]; c["CanonicalLinks"] = {k: v for k, v in c["CanonicalLinks"].items() if v.replace("-", "") != sys.argv[1].replace("-", "")}; print(json.dumps(c))' "${id}" \
  | curl -fsS -H @"${hdr}" -H 'Content-Type: application/json' -d @- "${api}/sso/OID/Add/authentik"
rm -f "${hdr}"
```
