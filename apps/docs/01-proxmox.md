# The Proxmox VM

The stack runs in a VM on the Proxmox host, not in a container on it and not
on the host itself. The VM has its own kernel, so its nftables table and its
containers are its own: a mistake in either cannot touch the hypervisor or
the other guests, and the gateway's model ("an ordinary LAN member at
`VM_APPS_HOST` that answers the Pi alone") is literally true of it.

The host itself is set up in the gateway's docs/08-proxmox.md: installing
it, its address, gateway and resolver, the VLAN-aware bridge and who may
reach its web UI. Everything here is done in that web UI. The few steps that
need a shell on the host use its **Shell** (the node, then Shell).

## 1. Create the VM

Debian 13 (trixie) is what the scripts are written for, and what the
estate runs on every VM: the root's AGENTS.md, section 6, says why.

The gateway's `scripts/proxmox-vm.sh` creates the VM on the Proxmox host
with these settings and installs Debian on it (the gateway's
docs/08-proxmox.md, section 10). The web UI shows them under the VM's
**Hardware** and **Options**. The gateway's `make proxmox-vm` runs the
script from the Pi, then installs the VM as docs/02-install.md does, asking
first for what only the operator knows.

| Setting | Value | Why |
|---|---|---|
| Machine | `q35`, BIOS `OVMF (UEFI)`, with an EFI disk on `local-lvm` holding Secure Boot's keys | nothing is passed through here, so either would run it. These are the media VM's, so the host has one kind of guest and one procedure |
| CPU | type `host`, 2 cores | the default `x86-64-v2-AES` model hides AVX and AVX2, which ConvertX's converters choose at run time where the CPU has them (its log at start lists `djxl v0.11.2 [AVX2,SSE4,SSE2]` on a CPU that does). Two cores: ConvertX converts one file at a time, which ffmpeg spreads over both (about 200% CPU for a video in a test, docs/records.md), and nothing else here is busy for long |
| Memory | 2 GiB (2048 MiB), *Ballooning Device* ticked, *Minimum memory* 1 GiB (1024 MiB). With the `convert` profile 3 GiB, minimum 2 GiB, and with the `omada` profile 2 GiB more of each | the seven services idle in about 225 MiB together. ConvertX's converters and its 512 MiB `/tmp`, and the Omada controller's Java and MongoDB, are the large consumers (section 2). The host is a 16 GB desktop that holds every guest and Proxmox itself, with the media VM's 6 GiB pinned by its card, so this VM takes no more than it uses: no device is passed through, and the balloon hands back what it is not using when the host runs short (the gateway's docs/08-proxmox.md, section 10, has the whole budget) |
| OS disk | Debian 13's cloud image, grown to 32 GiB, SCSI controller VirtIO SCSI single, Discard, IO thread and SSD emulation on, on `local-lvm` | Debian and `CONFIG_ROOT`, kept on the SSD for the databases' latency. Where the VM has no data disk, the images and the nightly archives as well (section 4) |
| Data disk | 64 GiB as `scsi1` on `hdd`, the thin pool on the host's second HDD, Discard and IO thread on, *Backup* unticked. Attached where the host has that storage, and only there | the images, from 2.5 GB for the core to 9.9 GB with every profile, their containers and the nightly archives, which would crowd the host's SSD. `make setup`'s `storage` step formats and mounts it (section 4). The host's weekly dump leaves it out: the images are pulled again, and the archives are themselves the backup |
| Network | VirtIO on `vmbr0`, the LAN bridge, VLAN Tag `1`, *Firewall* ticked | Proxmox filters the VM from outside it once section 6 gives it rules. Until then the tick passes everything. With no tag the VM's port joins every VLAN the bridge carries, the DMZ's included, and Proxmox's firewall checks a tagged frame's source MAC alone (the gateway's docs/08-proxmox.md, section 5) |
| Options | Qemu Agent on. **Start at boot** yes, which the script sets once the first boot has passed its checks. **Use tablet for pointer** off, which the script sets | clean shutdowns from the host, and the VM's address shown in the web UI. No USB pointer for the host to keep up while the VM idles (the estate's docs/decisions.md, The LAN VMs made by script) |

Leave the kernel's IPv6 alone: section 3.

From the admin machine's checkout, in `gateway/`:

```bash
ssh root@<the Proxmox host> bash -s -- apps 192.168.0.21 <you> --dns 192.168.0.2 < scripts/proxmox-vm.sh
```

Add `--convert` before `<` for the `convert` profile's memory, and `--omada`
for the `omada` profile's (section 2). `--hdd <GiB>` sizes the data disk,
and `--hdd 0` makes the VM without one (the gateway's docs/08-proxmox.md,
section 10).

`<you>` is your own account, the operator. The script gives it your SSH keys
and a password for sudo, and gives root a password that opens the VM's
console alone, the way back in should sudo or SSH ever fail (section 5).
It prints both once: keep them in your password manager. It also installs
`qemu-guest-agent`, `sudo`, `git`, `make` and `ca-certificates`, enough to
clone the repository and run `make setup`, whose first step installs the
rest, Podman included (docs/02-install.md, section 1).

The VM's fixed address is `VM_APPS_HOST`, `192.168.0.21` in the examples,
outside the router's DHCP pool. The gateway expects it there (its `.env`
carries the same value), and the router reserves it, as the gateway's
docs/08-proxmox.md section 1 and docs/05-router.md section 1 set out. The
script sets it in the VM itself rather than leaving a lease to be renewed:
section 6's firewall passes no DHCP, so a lease would lapse, and `make smoke`
fails one. On Proxmox the virtio NIC is `ens18`. That is `LAN_IF`.

`--dns` is the VM's resolver, the one the containers use, `DNS_SERVERS`: the
Pi's AdGuard at `192.168.0.2`, or the gateway's `DNS_VIP` with its failover
on. Proxmox's firewall around the VM admits DNS to those addresses and to no
other at home. `ip addr show ens18` lists the address without the `dynamic`
that marks a lease.

## 2. Memory and disk

Measured on the stack with every profile on, after a minute's idle
(docs/records.md):

| Service | Memory at idle | Under load |
|---|---|---|
| SearXNG | 95 MiB | a search asks each engine at once. Its caches are in a 64 MiB `/tmp` |
| changedetection.io | 61 MiB | one fetch per watch as each falls due, without a browser |
| PrivateBin | 29 MiB | - |
| ConvertX | 27 MiB | 113 MiB for six documents through LibreOffice, one at a time (182 MiB two at a time). 518 MiB for a one-minute 1080p clip to WebM, which took over nine minutes. Each with its page cache and `/tmp` |
| CyberChef, IT-Tools, BentoPDF | 5, 5 and 3 MiB | each serves files. The work is in the browser |
| the Omada controller | 1.4 to 1.5 GiB, alone in a test with no device | its Java takes up to 1 GiB, and MongoDB sizes its cache from the VM's memory, filling it only as the database grows |

So the core needs little: 2 GiB leaves Debian, Podman and the page cache
their share. ConvertX is the exception. Its converters run in the container,
LibreOffice, calibre and ffmpeg each taking hundreds of megabytes, one file
at a time, and its `/tmp` is a tmpfs of up to 512 MiB, held in memory. Give
the VM 3 GiB, and raise its *Minimum memory* to 2 GiB, before adding
`convert` to `COMPOSE_PROFILES`: in the VM's **Hardware > Memory**, then shut
it down and start it from Proxmox. The floor matters as much as the ceiling:
the balloon may take a guest down to its minimum when the host runs short,
and a tmpfs and a running LibreOffice are memory it cannot hand back.

The Omada controller is the other exception: Java and MongoDB idle at about
1.5 GiB before a device is adopted. Give the VM 2 GiB more, and 2 GiB more
minimum, before adding `omada` to `COMPOSE_PROFILES`, the same way. Its
MongoDB needs AVX, which the CPU type `host` passes through (section 1).

The images take the data disk, unpacked, or the OS disk where the VM has
none. For the core, SearXNG takes 387 MB, BentoPDF 1.39 GB (upstream's is 736
MB, with the engines and fonts it serves itself), IT-Tools 565 MB with My
IP's data, and CyberChef about 185 MB. PrivateBin takes 215 MB,
changedetection.io 1.66 GB, the Omada controller 947 MB and ConvertX 5.59 GB
on its own. Building BentoPDF's keeps some 0.6 GB of npm's packages, its
fonts and its working copy in the build's cached layers, which
`../tools/stack.sh . podman image prune -a` frees with the stack up, and the
next build takes back. An image a pin moved away from stays until removed the
same way (docs/05-operations.md). ConvertX also keeps each upload and its
result in `CONFIG_ROOT/convertx` for a day, so a few large videos converted
at once take gigabytes there, on the OS disk. `df -h /` shows what is left
there, and `df -h /var/lib/selfhost-apps/podman` on the data disk.

## 3. IPv6 stays in the kernel

BentoPDF's, IT-Tools' and PrivateBin's nginx listen on `[::]:8080` as well as
on IPv4, and nginx stops at start when it cannot open one of its listens. On
a kernel without IPv6 all three stop at start. Their own switches for
dropping that line rewrite files as they start, which their read-only roots
refuse, so the kernel keeps IPv6 instead, and `host-prep.sh` refuses one
without it. Nothing passes over it all the same: Proxmox's firewall for this
VM (section 6) accepts no IPv6 either way, and `make smoke` fails if a LAN
host answers the VM over it. That check was never run before release, as
the test kernel had no IPv6. Section 6, step 5 has you see it fail once.

If `host-prep.sh` says the kernel has no IPv6, the VM was booted with
`ipv6.disable=1`. Remove that from `GRUB_CMDLINE_LINUX` (and
`GRUB_CMDLINE_LINUX_DEFAULT`) in `/etc/default/grub`, then:

```bash
update-grub
reboot
ls /proc/sys/net/ipv6        # exists
```

## 4. Backups, and rebuilding the VM

Inside the VM, `backup.sh` writes a consistent copy of `CONFIG_ROOT`, the
settings in `config/static` and `.env`, encrypted or as its variable names,
every night to `BACKUP_DEST` (docs/05-operations.md). That archive and this
repository are everything the VM needs to be rebuilt.

The archives are on the data disk, on the host's second HDD, apart from the
SSD that holds what they protect. They undo a mistake made in an app (a paste
deleted, a watch broken), and the weekly drill proves each one restores. They
outlive the SSD but not the host. A VM made without a data disk keeps them on
its OS disk beside `CONFIG_ROOT`, where they outlive neither. The copy that
outlives the host is off the VM: with `BACKUP_OFFBOX_REMOTE` and
`BACKUP_AGE_RECIPIENT` both set, `apps-backup-push.timer` encrypts each
night's archive to the recipient and copies it to an rclone remote. Both are
optional here: what is at stake is the household's pastes, ConvertX's one
account and a day's files, and the list of pages watched. `make validate`
notes while the remote is empty. The decision is recorded in AGENTS.md
section 5.

**The host's weekly dump holds this VM's OS disk**, as the gateway's
docs/08-proxmox.md, section 12, sets it up: to storage off the SSD, never
`local`, which is on it. The data disk is left out. A lost SSD is then a
restore rather than a rebuild: the dump restored, the data disk attached
again as that section's step 6 says, and the newest archive on it restored
over the dump for the nights since.

**Setting up the off-box copy:**

1. **The key pair, its private half on no host.** The gateway's setup makes
   it, or takes the public half of yours (its docs/01-install.md, "The
   backups' key pair"), and `make env-import` brings that half here as
   `BACKUP_AGE_RECIPIENT` (docs/02-install.md, section 3). `make validate`
   refuses any but a post-quantum one, `age1pq1...` (the estate's
   docs/decisions.md). The VM has `age` and `rclone` once setup's packages
   step has run.
2. **A remote, named in root's configuration**: `sudo rclone config`, as the
   push runs as root. `BACKUP_OFFBOX_REMOTE` is that name and a path,
   `b2:house-backups/apps` say. A connection string written into the value
   instead is refused: it would carry the key into rclone's command line
   and the journal.
3. **A key that can write, list and read, and cannot delete.** Root on a
   compromised VM reads the same `rclone.conf`, so what keeps the copies is
   a key that cannot remove them. The gateway's docs/01-install.md, "Copying
   it off the device", argues each permission. On B2, use an application key
   restricted to the bucket, with `listBuckets`, `listFiles`, `readFiles`
   and `writeFiles`. Give it none of `deleteFiles`, the file-lock
   capabilities or `writeBuckets`, which could set a lifecycle rule that
   deletes on its behalf. On S3, turn versioning on. Grant `s3:ListBucket`
   on the bucket, and `s3:PutObject`, `s3:GetObject`, `s3:GetObjectVersion`
   and `s3:AbortMultipartUpload` on its objects. Grant `s3:PutObjectAcl` on
   them only where `s3:x-amz-acl` is `bucket-owner-full-control`, the one
   ACL the push sets. Grant none of `s3:DeleteObject`,
   `s3:DeleteObjectVersion`, `s3:PutLifecycleConfiguration`,
   `s3:PutBucketVersioning` or `s3:BypassGovernanceRetention`. The gateway's
   page gives that policy as JSON. Each push writes a small probe,
   `.apps-delete-probe-<time>`, then tries to delete it and fails if it can.
   The read-back twice a month needs the reads.
4. **Retention is the provider's**: set the bucket's lifecycle rules to
   expire old versions and the probes, as the push only ever adds. The
   estate's docs/backups.md, section 3, gives B2's rules, and a key for
   each host held to that host's prefix.
5. `make reload`. Its `schedule` step installs the timer, and
   `make backup-push` sends the newest archive now. Each run after it sends
   every archive made since the last one it sent (docs/05-operations.md).

**Fetching one back**, on a machine of your own with rclone, age and the
private half in `~/.age/estate.key`, as the gateway's page puts it there:

```bash
rclone copyto b2:house-backups/apps/apps-<stamp>.tar.gz.age ./apps-<stamp>.tar.gz.age
age -d -i ~/.age/estate.key -o apps-<stamp>.tar.gz apps-<stamp>.tar.gz.age
sudo ./scripts/restore.sh --drill ./apps-<stamp>.tar.gz     # on the VM, to prove it
```

**Keep `.env` where a lost disk cannot take it with it:** in your password
manager, or with `BACKUP_AGE_RECIPIENT` set, so that each archive carries it
encrypted. Its two secrets can be made again at no cost, but its addresses
and settings are yours.

**After a lost VM or SSD**, with a dump of this VM on the host's backup
storage, restore the VM rather than rebuild it: the gateway's
docs/08-proxmox.md, section 12, "After a lost SSD", which attaches the data
disk again, then the newest archive on it over the dump, as step 4 below
restores it, for the nights since. Without a dump:

1. Reinstall Proxmox VE if the SSD went (the gateway's docs/08-proxmox.md),
   then create this VM again (section 1). Where the host's HDD kept this
   VM's data disk, `hdd:vm-<vmid>-disk-0`, give the script
   `--vmid <vmid> --hdd keep` to attach it as it is.
2. Take the newest archive from the kept data disk, which the storage step
   mounts at `/srv/backup` (`sudo mount -o ro LABEL=backup /mnt` reads it
   before then), or fetch it back as above. Recover `.env` from it with the
   private key:

   ```bash
   tar -xzOf apps-<stamp>.tar.gz ./env.age | age -d -i ~/.age/estate.key > .env
   ```

   Without a recipient the archive holds only `.env`'s variable names: fill
   it in from `.env.example` and your password manager.
3. Install the stack with that `.env` (docs/02-install.md, section 3).
4. Restore the archive over the empty trees:
   `make restore ARCHIVE=/path/to/apps-<stamp>.tar.gz`, then
   `sudo make smoke`.

## 5. The way back in

The VM firewall admits SSH from the Pi and from `ADMIN_SUBNET` only. If that
is wrong, `firewall.sh` reverts it after 120 seconds unless you typed
`keep`. If you did, the Proxmox console (the VM's Console tab) needs no
network at all:

```bash
nft delete table inet apps       # the containers' own rules are untouched
```

Then correct `.env` and run `sudo ./scripts/firewall.sh` again.

If Proxmox's firewall shuts SSH out instead, the console still works, and on
the host the VM's **Firewall > Options > Firewall: No** lifts that layer at
once while table inet apps stays in force. Then print and write the file
again, as section 6 says.

## 6. Proxmox's firewall around the VM

table inet apps is written by root on this VM, so whoever takes root here can
rewrite it, and the account's namespace with it. Proxmox can hold a second
firewall at the VM's network device, outside the VM, where nothing the VM
runs reaches. `make proxmox-firewall` prints it from `.env`:

- **In**: `ADMIN_SUBNET`'s SSH and ping, and the Pi, which carries Traefik,
  Uptime Kuma and its SSH. With the `omada` profile, `OMADA_DEVICES` too,
  to the controller's own ports alone (docs/03-services.md). No other LAN
  host reaches the VM at all.
- **Out**: `DNS_SERVERS` on 53, the Pi's 443 and its 3128 for Squid, which
  refuses every destination at home, and the public IPv4 internet, listed
  range by range. Every other address in the house, broadcast, multicast and
  all of IPv6 are dropped. Nothing here signs in to Authentik. The Pi's 443
  is the control `make smoke` opens beside its canary on the Pi's 80.
- **As itself**: only from `VM_APPS_HOST` and the VM's own MAC, and no DHCP,
  since the address is fixed (section 1).

The file is the media VM's, with this VM's values, so the gateway's view of
every VM is the same. A compromised SearXNG that escaped its container and
took root here would then reach about what a DMZ host reaches: the internet,
and the Pi's DNS, HTTPS and Squid. `validate.sh` walks the file over some
2,000 flows. The rules end in a drop each way, both policies drop as well,
and the internet is listed rather than granted as "everything but home", so
a line Proxmox could not parse, rule or option, would take reach away, never
grant it.

1. **The datacenter firewall is on**: the gateway's docs/08-proxmox.md,
   section 8. Without it the VM's rules do nothing, which step 5 catches.
2. **Print it** on the VM: `make proxmox-firewall`, and read it.
3. **Write it on the host** as `/etc/pve/firewall/<vmid>.fw`, `<vmid>` being
   this VM's ID, in the host's **Shell**:

   ```bash
   cat > /etc/pve/firewall/<vmid>.fw    # paste the file, then Ctrl-D
   ```

   Or, from an admin machine that reaches both over SSH, printed to a file
   there and checked before it is copied. A pipe straight to the host would
   write it an empty file whenever the printing failed, and Proxmox reads a
   VM's file without `enable: 1` as its firewall off:

   ```bash
   ssh <apps-vm> 'cd /opt/selfhost/apps && make -s proxmox-firewall' > <vmid>.fw &&
     grep -qx 'enable: 1' <vmid>.fw && tail -n 1 <vmid>.fw | grep -q '^OUT DROP ' &&
     ssh root@<proxmox> 'cat > /etc/pve/firewall/<vmid>.fw' < <vmid>.fw
   ```

   Then, in the host's Shell,
   `grep -x 'enable: 1' /etc/pve/firewall/<vmid>.fw` must print that line,
   and `pve-firewall compile >/dev/null` must print nothing about
   `<vmid>.fw`. Proxmox skips a line it cannot parse and names it there
   alone. Its daemon logs nothing of the kind.
4. **Tick the device.** The VM's **Hardware > Network Device (net0) > Edit**:
   **Firewall** ticked and VLAN Tag `1`. Section 1 creates the VM with both.
   If Hardware shows the change pending, in orange, shut the VM down and
   start it from Proxmox. A reboot from inside the VM does not apply it. In
   the host's Shell, `bridge -c vlan show | grep -A1 fwpr<vmid>p0` must then
   list VLAN 1 alone. `2-4094` beneath it is the VM still without its tag.
5. **Prove it** on the VM: `sudo make smoke`. Its Proxmox block must pass:
   the Pi's 443 answers, the Pi's 80, which the Pi answers every LAN host,
   does not, and no IPv6 neighbour answers. From a LAN machine outside
   `ADMIN_SUBNET`, the VM no longer answers ping (docs/04-security.md).

   The IPv6 line was never seen to fail before release (AGENTS.md section
   8), so see it fail once here. Set the VM's **Firewall > Options >
   Firewall** to No, which lifts this layer at once while table inet apps
   stays in force, and run `sudo make smoke`: it must name the Pi's 80 and
   each LAN host that answered `ff02::1`. Set it back to Yes and run it
   again. Linux answers a multicast ping by default. On a LAN where no host
   does, none is named, and the IPv6 line proves nothing there.

Proxmox does not read `.env`. When `VM_APPS_HOST`, `PI_LAN_IP`,
`ADMIN_SUBNET` or `DNS_SERVERS` changes, print and write the file again. What
the VM sends and Proxmox drops is logged in the VM's **Firewall > Log**: a
burst there names what something on the VM tried to reach.
