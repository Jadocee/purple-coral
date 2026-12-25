# Backups

Every host that holds anything worth keeping backs itself up each night,
drills that backup each week and, once two values are set in its `.env`,
sends an encrypted copy out of the house. This page counts those copies
against the 3-2-1 rule, then sets up the two ways to complete it: Backblaze
B2 out of the house (§3) and copies kept in the house (§4). Each host's own
page gives its commands and argues each permission its key needs. This page
links to them rather than repeating them.

## 1. The rule

Keep **three** copies of what matters, on **two** different kinds of media,
with **one** of them somewhere else. Each number answers a different loss,
and none is enough alone:

| Number | Survives | Not enough alone, because |
|---|---|---|
| 3 copies | a copy that turns out bad on the day it is needed | three copies on one disk die with that disk |
| 2 media | a card, SSD or disk that fails and takes everything on it | two disks in one house burn together |
| 1 elsewhere | fire, flood, theft or a surge through the whole rack | a far copy nobody has read may be stale, empty or unreadable |

The estate holds itself to two more terms, a form of the rule sometimes
written 3-2-1-1-0:

- **One copy no host can erase.** Ransomware, or an intruder with root on a
  host, reaches every copy that host can write and delete. So the copy out of
  the house is written with a key that cannot delete (§3), and its lifecycle
  is set with a credential no host holds.
- **Zero errors, proved.** A backup is not one until it has been restored.
  Every host drills its newest archive each week and reads its copy out of
  the house back twice a month, and the operator decrypts one each quarter
  (§5).

## 2. Where each host stands

| Host | Nightly archive, kept on the host | Pushed out of the house | Weekly dump of the whole VM |
|---|---|---|---|
| The Pi ([gateway/](../gateway/)) | `BACKUP_DEST` on the Pi's own disk, 03:00, fifteen kept | `gateway-backup-push.timer`, 03:45 | none: the Pi is not a VM |
| Media VM ([media/](../media/)) | `BACKUP_DEST` on the library HDD, 03:15, fourteen kept | `media-backup-push.timer`, 04:15 | to `vmbackup`, the HDD left out |
| Apps VM ([apps/](../apps/)) | `BACKUP_DEST` on the VM's disk, 02:40, fourteen kept | `apps-backup-push.timer`, 03:30 | to `vmbackup` |
| Personal VM ([personal/](../personal/)) | `BACKUP_DEST` on the VM's disk, 02:00, fourteen kept | `personal-backup-push.timer`, 03:50 | to `vmbackup` on a USB disk alone, never a NAS share |
| The standby ([standby/](../standby/)) | none: it holds nothing the Pi does not | none | none: it is not a VM |
| Renovate's VM ([renovate/](../renovate/)) | none: it holds nothing to keep | none | left out |

Times are `TZ`'s, before each timer's random delay. The push and its read-back
are installed only once `BACKUP_OFFBOX_REMOTE` and `BACKUP_AGE_RECIPIENT` are
both set. The dump is the Proxmox host's job (gateway/docs/08-proxmox.md §12),
not a VM's. The personal VM also makes an archive before a service in place
first runs on another image, one of its fourteen
(personal/docs/05-operations.md, Updating).

Counted against the rule, with the push set:

- **Every host that keeps anything meets 3-2-1 as written.** The live data,
  the archive on the host and the copy in the bucket make three, and the
  bucket is both a second medium and out of the house.
- **On the Pi, the apps VM and the personal VM, the first two copies share a
  disk.** A lost card or SSD leaves one copy, the one out of the house, and
  every restore then waits on a download. The weekly dump to a NAS or USB
  disk puts the VMs on a second local medium, a week old at most. A NAS that
  pulls from the bucket (§4) puts every host's nightly archives there, the
  Pi's among them.
- **The media VM's archives are on the HDD**, so they outlive the SSD. The
  library beside them is one copy. What is in it can be fetched again, so no
  rule here covers it. Anything in it that cannot be fetched again, a home
  video say, needs a copy of its own.

Without the push, no host meets the rule: every copy is in the house, and on
three of the four hosts that keep anything, on one disk.

## 3. Out of the house: Backblaze B2

Any provider whose key can write and read without deleting will do. The
gateway's docs/01-install.md, "Copying it off the device", gives the S3
policy that does it and argues each permission. B2 is shown here because its
keys say the same thing in four capability names, with no policy language to
get wrong, and because a key can be held to one bucket and one name prefix.

Everything in this section runs on a machine of your own, never on a host:
the account's master key must never be on a host. The commands are the b2
tool's at 5.0.4 <!-- not a pin -->, read from its source.

### The account and the tool

1. Make a Backblaze account with B2 turned on. The account's region is
   chosen at sign-up and holds all of its buckets.
2. Turn on two-factor sign-in for the account, and keep a way back into it
   that a lost phone or a burnt house does not take (§6).
3. Install the b2 tool and give it the master application key, made on the
   web console's Application Keys page. It asks for the key's ID and the key
   on the terminal, so neither lands in the shell's history:

   ```bash
   pipx install b2
   b2 account authorize
   ```

### The bucket

Bucket names are global across B2, so choose your own and use it wherever
this page and each `.env` say `house-backups`. The bucket is private, and
every host writes under a prefix of its own name.

Retention belongs to the bucket's lifecycle rules, since no host can delete.
These keep each archive visible for 90 days, then hidden for 30 more before B2
deletes it, and clear each night's delete probe (§3, Each host) after two days.
The prefixes are chosen so that no rule's is the start of another's: one for
each host's archives and one for its probes, whose names start with a full stop.

```bash
rules=()
for h in gateway media apps personal; do
  case "${h}" in
    gateway) archives="gateway/2" ;;
    *) archives="${h}/${h}-" ;;
  esac
  rules+=(--lifecycle-rule "{\"fileNamePrefix\": \"${archives}\", \"daysFromUploadingToHiding\": 90, \"daysFromHidingToDeleting\": 30}")
  rules+=(--lifecycle-rule "{\"fileNamePrefix\": \"${h}/.${h}-delete-probe-\", \"daysFromUploadingToHiding\": 1, \"daysFromHidingToDeleting\": 1}")
done
b2 bucket create "${rules[@]}" house-backups allPrivate
```

The Pi's archives are named by their date alone,
`gateway/20260101-030000.tar.age`, and each VM's by its own name first,
`media/media-<stamp>.tar.gz.age`. A `b2 bucket update` replaces every rule
at once, so pass all eight again to change one.

The 30 hidden days are what stand between a compromised host and its
copies. Any key that can write can also hide a file, and a hidden file is
deleted when its days run out. Each host's read-back runs on the 1st and the
15th and fails when the newest copy is hidden or changed, so 30 days leaves
two read-backs and time to act on them. Shorten it only with that in mind.
The read-back reads the newest copy alone, so an older copy hidden by a host
shows only in a listing (below), and survives only on a NAS that pulled it
first (§4).

**Object Lock**, optional, closes the one gap left: the master key itself.
With it, no key deletes a locked version before its period ends, the master
key included. It can be turned on only as the bucket is made, so make the
bucket this way in place of the create above, then set a default period
shorter than the 90 visible days:

```bash
b2 bucket create --file-lock-enabled "${rules[@]}" house-backups allPrivate
b2 bucket update --default-retention-mode compliance --default-retention-period "30 days" house-backups
```

Compliance mode, not governance, because a key with `bypassGovernance` can
lift governance and nothing lifts compliance. Two things change with it.
Every version is billed until its period ends, whatever the rules say. And
the push's probe can no longer tell a key that can delete from one that
cannot, since the lock refuses both, so check each key's capabilities by
eye, as below.

### A key for each host

One key for each host, held to the bucket and to that host's prefix:

```bash
b2 key create --bucket house-backups --name-prefix gateway/ gateway-push listBuckets,listFiles,readFiles,writeFiles
```

and the same for `media`, `apps` and `personal`. Each prints the key's ID and
the key once. Make each when you are ready to give it to its host, so that it
goes straight into that host's `rclone.conf` (below) and nowhere else. Then
check them:

```bash
b2 key list --long
```

Each `<host>-push` line must show the bucket, its own prefix in quotes and
exactly those four capabilities: never `deleteFiles`, `writeBuckets` or a
file-lock capability. The gateway's page says why each of the four is needed
and why each of the others must not be there.

The prefix is what a key of its own buys. A compromised media VM can then list,
read and hide nothing but the media VM's copies, and the Pi's stay out of its
reach. **This has not been run against B2.** rclone 1.60.1, <!-- not a pin -->
the version Debian 13 ships, checks a restricted key's bucket and not its prefix
(`backend/b2/b2.go`), leaving the prefix to B2, and every request the push and
the read-back make stays under the remote's path, inside it. If a host's first
push fails with `unauthorized` or a 401, make its key again without
`--name-prefix`: held to the bucket alone, as each host's page gives it, it
works, and the hosts share the bucket's reach.

When the last key is made and given out:

```bash
b2 account clear
```

so that the master key does not stay in the tool's cache on your machine.

### Each host

On the host, as root, since the push runs as root:

```bash
sudo rclone config
```

Answer `n` for a new remote, name it `b2`, choose the storage `b2` and give
the host's key ID as `account` and its key as `key`. Leave everything else
at its default. Then in the host's `.env`:

```bash
BACKUP_AGE_RECIPIENT=age1pq1...                  # the Pi's, on every host (§6)
BACKUP_OFFBOX_REMOTE=b2:house-backups/gateway    # the remote, the bucket and this host's prefix
```

The path after the bucket must be the key's prefix without its slash:
`media` on the media VM, and so on. Install the timers, then send and read
back the first copy now rather than tonight:

```bash
sudo ./scripts/schedule.sh    # the Pi, or: make reload, on a VM
make backup-push              # the newest archive, encrypted and copied, then the probe
make backup-verify            # every byte of it read back
```

Every push writes a probe of a few bytes, `.<host>-delete-probe-<time>`,
beside the archives and tries to delete it. It fails, after the copy is made
and recorded, if the key can. A probe that stays is the proof, one a night,
and the bucket's rules clear them.

### When a copy has been hidden or replaced

The read-back fails by name when the newest copy has gone, shrunk or
changed. On your own machine, with the master key authorised again, list
every version under the host's prefix:

```bash
b2 ls --long --versions b2://house-backups/gateway/
```

A hidden file is brought back by removing its hide marker, which needs a key
that can delete, so only the master key:

```bash
b2 file unhide b2://house-backups/gateway/20260101-030000.tar.age
```

A file written over keeps its older versions until the rules delete them,
and `rclone lsl --b2-versions` lists them for a restore. If a host was
compromised, restore a copy older than the compromise, then make that host's
key again.

## 4. In the house

### Whole VMs, weekly

The Proxmox host dumps each VM's system disk weekly to `vmbackup`, a NAS
share or a USB disk of its own, keeping the last two, four weekly and three
monthly (gateway/docs/08-proxmox.md §12). A lost SSD is then a restore and
not a rebuild, with each VM's newest nightly archive over it for the nights
since. The dumps are not encrypted, so the personal VM's go to the USB disk
alone, never a NAS share.

### A NAS that pulls the archives

The best local copy of the nightly archives is one no host can reach. A NAS,
or any machine that stays on and has a disk of its own, can fetch each new
archive from the bucket with a key that can only read:

```bash
b2 key create --bucket house-backups nas-pull listBuckets,listFiles,readFiles
```

Then on the NAS, nightly from 06:00, after the last push:

```bash
rclone copy --immutable b2:house-backups /volume1/backups/house-backups
```

`copy` never deletes on the NAS, and `--immutable` refuses to overwrite an
archive it already holds, so a copy changed in the bucket is reported, not
taken, and one hidden in the bucket stays on the NAS. Prune it with the NAS's
own tools, by age, keeping at least as long as the bucket does. Every host's
archives then sit on a second medium in the house, still encrypted, and a
restore after a lost disk need not wait on the internet. Nothing on a host can
delete them, and nothing on the NAS can delete the bucket's. This has not been
run against B2 here.

### Why no host pushes to the NAS

Each VM's firewall lets it reach nothing in the house but the resolvers and the
Pi (`proxmox_firewall` in each VM's `scripts/lib.sh`), so that a compromised VM
cannot reach the NAS or anything else. A NAS as a VM's push target would undo
that, and the push fails every night on a remote whose key can delete, which a
plain share or an SFTP account always is. The Pi alone can reach the house. An
S3 server on the NAS that enforces the gateway page's policy could be the Pi's
remote, with the probe confirming its key cannot delete. That policy has run
against a SeaweedFS stand-in (gateway/docs/records.md, "The copy off the Pi,
against S3"), not a NAS.

### Without a provider

Without an account out of the house, the nightly archives never leave their
hosts, and the copies of record are the weekly dumps. Two USB disks in rotation
make those a copy elsewhere: one plugged into the Proxmox host as `vmbackup`,
the other at work or with family, swapped monthly. Encrypt both with LUKS, since
a dump holds its VM's secrets in the clear: unlocked on the host by a key file
kept there, with a passphrase in a second slot, kept as §6 keeps the age key,
for the day the host is gone too. The copy elsewhere is then up to a month old,
and the Pi has none at all: its certificates are issued again, but its WireGuard
peers and its Authentik database, with every account and passkey, are not. A
bucket for the Pi alone is the smallest step that closes that.

## 5. Proving it

| Check | When | What it proves |
|---|---|---|
| Each host's drill | weekly, on Sunday morning | the newest archive restores, into throwaway containers, touching nothing live |
| Each host's read-back | the 1st and the 15th of each month | every byte of the newest copy out of the house is what left |
| Each VM's `make smoke` | daily | the newest archive, and with a remote set the newest copy pushed, is about a day old at most |
| Decrypting a copy | quarterly, by the operator | a copy fetched from the bucket opens with the private key and drills ([operator-checklist.md](operator-checklist.md)) |
| Restoring a dump | quarterly, by the operator | a VM's dump boots, under a scratch ID, cut off from the LAN (gateway/docs/08-proxmox.md §12) |

The drill and the read-back each fail their unit, which alerts. Neither can
show that a copy decrypts, since no host holds the private key. That is the
quarterly decryption's job, and the one check that proves the copy out of
the house is a backup.

## 6. The keys to the copies

The copies out of the house are worth only what opens them. If every way in
is in the house, the fire that takes the hosts takes the keys, and the
bucket holds archives nobody can read. Keep the keys to the same rule:

- **The age private key**, which no host keeps: in the password manager, and
  on paper or a USB stick kept elsewhere. It is a single line of text. The
  Pi's setup makes the pair in its `agekey` step and shows this half once, or
  takes the public half of a pair you made ([the backups' key
  pair](../gateway/docs/01-install.md#the-backups-key-pair)). That public half
  is every host's `BACKUP_AGE_RECIPIENT`, so this one key opens them all, and
  `make validate` refuses any but a post-quantum one. Keep an older key for as
  long as the bucket or a host holds anything encrypted to it.
- **The B2 account**: its password and a way past its second factor that
  survives the loss of one phone.
- **Each host's `.env`**: in the password manager, or carried in each
  archive, encrypted to the same recipient.

Someone else in the household should know where the paper copy is.

## 7. What does not count

- **A mirror.** Syncthing, a cloud drive's sync or RAID repeats a deletion,
  or ransomware's encryption, on the far side within minutes.
- **`BACKUP_DEST` on a network share.** A link that drops mid-run leaves no
  local copy, and the drill has nothing to verify (the gateway's
  docs/01-install.md, "Copying it off the device").
- **A remote whose key can delete.** OneDrive, Google Drive, Dropbox, an
  SFTP account or a plain share: the push makes the copy, then fails and
  alerts every night.
- **A copy nobody has restored.** §5.
