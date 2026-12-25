# The Proxmox VM

The stack runs in a VM on the Proxmox host, not in a container on it and not
on the host itself. The VM has its own kernel, so its nftables table and its
containers are its own: a mistake in either cannot touch the hypervisor or
the other guests, and the gateway's model ("an ordinary LAN member at
`VM_PERSONAL_HOST` that answers the Pi alone") is literally true of it. It
is a VM of its own, too, rather than more containers on the media or apps
VM: the couple's finances share no kernel with a download client or with
tools the whole household reaches (AGENTS.md section 5).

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
| Machine | `q35`, BIOS `OVMF (UEFI)`, with an EFI disk on `local-lvm` holding Secure Boot's keys | nothing is passed through to this VM, so it needs neither. They are the media VM's, and one recipe for every guest on the host leaves one firmware to reason about |
| CPU | type `host`, 2 cores | `host` gives the guest the host CPU's own instructions, which costs nothing on one host with nowhere to migrate to, and leaves no image here to find one missing. Two cores: idle, each container was measured under 0.5% of one, and the busy moments (a first start's migrations, the household job's run every fifteen minutes, the nightly backup) are short |
| Memory | 3 GiB (3072 MiB), *Ballooning Device* ticked, *Minimum memory* 2 GiB (2048 MiB) | the host is a 16 GB desktop that holds every guest and Proxmox itself, and the media VM's 6 GiB is pinned by its card, so this VM takes no more than it uses: the balloon hands back what it is not using when the host runs short (the gateway's docs/08-proxmox.md, section 10, has the whole budget). Measured, the nine containers idle at 0.9 to 1.1 GiB with no data, Ghostfolio the largest at about 400 MiB and Actual up to 240 MiB (AGENTS.md section 8). The rest of the 3 GiB is for the household job, a Node process of its own each run, the backup's dumps and compression, Debian and Podman, the page cache the three databases read through and data an empty install does not have. The 2 GiB floor keeps the idle stack and the job clear of the balloon. With 32 GB in the host, give it 4 GiB. Inbox Zero, under the profile `inbox`, adds about 0.6 GiB idle, measured on 2026-12-01: its server 491 MiB, its Postgres 55 MiB and its Valkey, bridge and relay 44 MiB between them. It takes more while a model's answers are parsed. With it on, give the VM 4 GiB and a 3 GiB floor where the host's budget allows, or keep 3 GiB with less page cache for the databases. openNutrition, under the profile `nutrition`, adds about 0.12 GiB idle, measured on 2026-12-08: its server 83 MB and its Postgres 37 MB. Dawarich, under the profile `places`, adds 0.3 to 0.4 GiB idle, measured on 2026-12-25: 222 to 309 MiB for the app, 34 to 110 for its Postgres and 4 for its Valkey. An import takes it to 0.55 to 0.9 GiB, and the most it was driven to is 1.1, which 3 GiB holds and the 2 GiB floor does not |
| OS disk | Debian 13's cloud image, grown to 32 GiB, SCSI controller VirtIO SCSI single, Discard, IO thread and SSD emulation on, on `local-lvm` | Debian and `CONFIG_ROOT` (222 MB after a first start, and Dawarich's 175 MB more, then 1.1 to 1.3 kB for each position), whose databases want the SSD's latency. Where the VM has no data disk, the images and `BACKUP_DEST` as well (section 2) |
| Data disk | 64 GiB as `scsi1` on `hdd`, the thin pool on the host's second HDD, Discard and IO thread on, *Backup* unticked. Attached where the host has that storage, and only there | the images (5.3 GB with the household job's, and Dawarich's two of its own 1.8 GB more), their containers and `BACKUP_DEST`, which keeps fourteen nightly archives of `CONFIG_ROOT`, off the host's SSD (section 2). The host's weekly dump leaves it out: the images are pulled again, and the archives are themselves the backup |
| Network | VirtIO on `vmbr0`, the LAN bridge, VLAN Tag `1`, *Firewall* ticked | Proxmox filters the VM from outside it once section 6 gives it rules. Until then the tick passes everything. With no tag the VM's port joins every VLAN the bridge carries, the DMZ's included, and Proxmox's firewall checks a tagged frame's source MAC alone (the gateway's docs/08-proxmox.md, section 5) |
| Options | Qemu Agent on. **Start at boot** yes, which the script sets once the first boot has passed its checks. **Use tablet for pointer** off, which the script sets | clean shutdowns from the host, the VM's address shown in the web UI and the couple's apps back after the host restarts. No USB pointer for the host to keep up while the VM idles (the estate's docs/decisions.md, The LAN VMs made by script) |

From the admin machine's checkout, in `gateway/`:

```bash
ssh root@<the Proxmox host> bash -s -- personal 192.168.0.23 <you> --dns 192.168.0.2 < scripts/proxmox-vm.sh
```

`<you>` is your own account, the operator. The script gives it your SSH keys
and a password for sudo, and gives root a password that opens the VM's
console alone, the way back in should sudo or SSH ever fail (section 5).
It prints both once: keep them in your password manager. It also installs
`qemu-guest-agent`, `sudo`, `git`, `make` and `ca-certificates`, enough to
clone the repository and run `make setup`, whose first step installs the
rest, Podman included (docs/02-install.md, section 1).

The VM's fixed address is `VM_PERSONAL_HOST`, `192.168.0.23` in the
examples. The gateway expects it there (its `.env` carries the same value),
and the router reserves it outside its DHCP pool, as the gateway's
docs/08-proxmox.md, section 1, and docs/05-router.md, section 1, set out.
The script sets it in the VM itself as well, rather than leaving a lease to
be renewed: Proxmox's firewall passes no DHCP (section 6), so a lease would
lapse, and `make smoke` fails one. On Proxmox the virtio NIC is `ens18`.
That is `LAN_IF`.

`--dns` is the VM's resolver, the one the containers use, `DNS_SERVERS`: the
Pi's AdGuard at `192.168.0.2`, or the gateway's `DNS_VIP` with its failover
on. Proxmox's firewall around the VM admits DNS to those addresses and to no
other at home. `ip addr show ens18` lists the address without the `dynamic`
that marks a lease.

The kernel may keep IPv6 or be booted without it: no network here carries
IPv6, and Proxmox's firewall passes none. Wallos's nginx listens on `[::]:80`
for both families where the kernel has IPv6, and from 5.10.2 its start
script moves it to IPv4 alone where it has none (`startup.sh` at 6.2.0).
openGym's nginx adds `[::]:8080` beside its IPv4 listen where the kernel
has IPv6, and skips it where it has none. It edits only the rendered
`conf.d/default.conf`, a tmpfs (`web/30-listen-on-ipv6.sh` at 1.4.7).

## 2. Storage

This VM has two disks, the OS disk on the host's SSD and the data disk on
its second HDD, a thin volume of the pool `hdd` that the gateway's
`scripts/proxmox-host.sh --hdd` makes there (the gateway's
docs/08-proxmox.md, section 10). Nothing is passed through to it. The other
HDD is the media VM's whole (media/docs/01-proxmox.md, section 2).

`make setup`'s `storage` step, `../tools/data-disk.sh`, gives a blank data
disk two ext4 partitions: `backup`, a fifth of the disk up to 200 GiB, and
`podman`, the rest. It mounts each by its label, `backup` at
`BACKUP_DEST`'s parent, `/srv/backup`, and `podman` at the `personal`
account's home, `/var/lib/selfhost-personal/podman`, where Podman keeps the
images and containers, and moves what either held there onto it. The
account's services then wait for the home's mount, so a data disk missing at
boot keeps the stack down rather than letting Podman start afresh on the OS
disk. `make smoke` checks both mounts. A disk grown on the host is taken up
by the same step, `podman` grown into it while mounted (the gateway's
docs/08-proxmox.md, section 10). A VM made without a data disk is told so,
and keeps both on its OS disk.

`CONFIG_ROOT` (`/srv/personal/config` by default) is a directory on the OS
disk, and `BACKUP_DEST` (`/srv/backup/personal`) one on the data disk's
`backup` partition. Neither needs a filesystem of its own. `host-prep.sh`
makes the trees under `CONFIG_ROOT`, each owned by the account its container
writes as. `backup.sh` makes `BACKUP_DEST` at 0700, root's alone, since every
archive holds the household's finances. `validate.sh` refuses either inside
the other, or either nested with the repository: `BACKUP_DEST` under
`CONFIG_ROOT` would put every archive into the next one, and `CONFIG_ROOT`
under `BACKUP_DEST` would put the stack's state among what the backup prunes.

## 3. Backups, and the copy off the VM

Inside the VM, `backup.sh` writes a consistent copy of `CONFIG_ROOT` every
night to `BACKUP_DEST` (docs/05-operations.md, Backups). On the data disk,
apart from the SSD that holds what it copies, that archive undoes a mistake
made in an app, gives the weekly drill something to prove and outlives the
SSD. It does not outlive the host. A VM made without a data disk keeps it
beside what it copies, where it outlives neither. What outlives the host is
the copy off the VM: with `BACKUP_OFFBOX_REMOTE` set, `backup-push.sh`
encrypts each night's archive whole and copies it to an rclone remote, by a
key it proves cannot delete. Whether to set it is a decision,
recorded with its reasons in AGENTS.md section 5. While it is empty,
`make validate` and `make smoke` each say that every archive stays on this
host.

`BACKUP_AGE_RECIPIENT` is required either way: an archive holds the budgets,
the portfolio and the address book, and `.env` inside it holds the single
sign-on seed and secrets and the keys that open Ghostfolio's and Inbox
Zero's data, so `.env` goes in only encrypted to it, and `make validate`
fails while it is empty. It is the Pi's own. The `agekey` step of the
gateway's setup asks for it, or makes the key pair and shows its private
half once (the gateway's docs/01-install.md, "The backups' key pair"), and
`make env-import` brings it here (docs/02-install.md, section 3). No host
keeps the private half, which section 4 reads from `~/.age/estate.key` on a
machine of your own. `make validate` takes a post-quantum recipient alone
(the estate's docs/decisions.md).

**The host's weekly dump takes this VM only to the host's own USB disk**,
never to a NAS share (the gateway's docs/08-proxmox.md, section 12). A dump
is the VM's disk unencrypted, the finances and `.env` in the clear, and this
VM's data leaves it encrypted or not at all. On a USB disk of the host's it
is no more exposed than this disk already is to the host's root. It holds the
OS disk alone: the data disk is left out. Never on
`local`, which is on the SSD it would protect. With a NAS, or no dump, the
rebuild in section 4 is the recovery.

**Keep `.env` where a lost disk cannot take it with it:** in your password
manager. Every archive carries it as well, as `env.age`, which the private
key opens.

## 4. Rebuilding the VM

With a dump of this VM on the host's USB disk (section 3), restore the VM
rather than rebuild it: the gateway's docs/08-proxmox.md, section 12, "After
a lost SSD", which attaches the data disk again, then the newest archive on
it over the dump for the nights since, restored by step 6. Where the data
disk went as well, fetch the newest archive off the VM and put it in place
as steps 3 and 4 below do.

Without one, after losing the SSD or only this VM's disk, the newest archive
and this directory are everything the VM needs. Where the host's HDD kept
this VM's data disk, `hdd:vm-<vmid>-disk-0`, step 2 gives the script
`--vmid <vmid> --hdd keep` to attach it as it is, and the newest archive is
on it: `sudo mount -o ro LABEL=backup /mnt` reads it before step 5 mounts
it at `/srv/backup`. Take it to the machine with the key for step 3, and
leave it where it is in step 4. Otherwise it comes from off the VM:

1. Reinstall Proxmox VE on the new SSD (the gateway's docs/08-proxmox.md).
   Skip this after losing the VM alone.
2. Create this VM again (section 1), with its fixed address, and clone the
   repository to `/opt/selfhost`, with `personal/` and `tools/` checked out,
   as in docs/02-install.md, section 3. Not by the Pi's `make proxmox-vm`
   yet, which would install over an empty tree.
3. On the machine that holds the private key, fetch the newest archive,
   decrypt it, and take `.env` out of it if your own copy is gone. The
   remote lists the archives as `personal-<stamp>.tar.gz.age`, beside the
   push's delete probes, `.personal-delete-probe-<time>`, which an English
   locale's sort would put after them. The filter and a byte order keep the
   newest archive last:

   ```bash
   rclone lsf --files-only --include 'personal-*.tar.gz.age' b2:house-backups/personal | LC_ALL=C sort | tail -n 1
   rclone copyto b2:house-backups/personal/personal-<stamp>.tar.gz.age ./personal-<stamp>.tar.gz.age
   age -d -i ~/.age/estate.key -o personal-<stamp>.tar.gz personal-<stamp>.tar.gz.age
   tar -xzOf personal-<stamp>.tar.gz ./env.age | age -d -i ~/.age/estate.key > personal.env
   scp personal-<stamp>.tar.gz personal.env <you>@192.168.0.23:
   ```

4. On the VM, put both in place:

   ```bash
   sudo install -d -m 0700 /srv/backup/personal
   sudo mv ~/personal-<stamp>.tar.gz /srv/backup/personal/
   mv ~/personal.env /opt/selfhost/personal/.env && chmod 600 /opt/selfhost/personal/.env
   ```

   With `BACKUP_OFFBOX_REMOTE` set in that `.env`, the rclone remote it
   names went with the old disk: `rclone.conf` is root's, lives on the VM
   and is in no archive. Configure it again as root, which the push's timer
   runs as, under the name before the colon in `BACKUP_OFFBOX_REMOTE`, with
   a key that cannot delete (docs/05-operations.md, The copy off the VM),
   with `sudo rclone config` once step 5 has installed rclone.

5. Install the packages, prepare the host, mount the data disk and load the firewall, without
   starting the stack on an empty tree:

   ```bash
   cd /opt/selfhost/personal
   for s in packages preflight validate storage host firewall; do ./scripts/setup.sh --only "$s" || break; done
   make pull build
   sudo ../tools/stack.sh . install
   ```

6. Restore the archive:
   `make restore ARCHIVE=/srv/backup/personal/personal-<stamp>.tar.gz`. It
   drills the archive first, moves the empty tree aside, unpacks it with the
   owners it recorded, loads each database's dump into a fresh server and
   starts the stack (docs/05-operations.md, Backups).
7. Finish the install against the restored apps:
   `./scripts/setup.sh --from stack`. It builds the household job's image
   and Up's fetch's, waits for every container, checks the ledger if `HOUSEHOLD_MIRROR` is
   true, installs the timers, which the restore does not, and takes a
   fresh archive of the restored tree. Then `sudo make smoke`, whose
   Proxmox block fails on a new host until step 8. With
   `BACKUP_OFFBOX_REMOTE` set, it fails as well until an archive has gone
   off the VM again, "no archive has been copied off the VM", since the
   `.pushed` marks went with the old disk.
8. Write Proxmox's firewall around the VM again (section 6), since a new
   host has none. With `BACKUP_OFFBOX_REMOTE` set, `make backup-push` sends
   the fresh archive, the first through the remote configured in step 4.
   Then `sudo make smoke`.

This order was not run end to end. Each of its steps was, on its own, but
configuring rclone again in step 4 (AGENTS.md section 7, item 28). A
mistake made in an app, with the disk whole, needs step 6 alone, with the
archive from the night before it.

## 5. The way back in

The VM firewall admits SSH from the Pi and from `ADMIN_SUBNET` only. If that
is wrong, `firewall.sh` reverts it after 120 seconds unless you typed
`keep`. If you did, the Proxmox console (the VM's Console tab) needs no
network at all:

```bash
nft delete table inet personal   # the containers' own rules are untouched
```

Then correct `.env` and run `sudo ./scripts/firewall.sh` again.

If Proxmox's firewall shuts SSH out instead, the console still works, and on
the host the VM's **Firewall > Options > Firewall: No** lifts that layer at
once while table inet personal stays in force. Then print and write the file
again, as section 6 says.

## 6. Proxmox's firewall around the VM

table inet personal is written by root on this VM, so whoever takes root here
can rewrite it, and the account's namespace with it. Proxmox can hold a
second firewall at the VM's network device, outside the VM, where nothing
the VM runs reaches. `make proxmox-firewall` prints it from `.env`, exactly
as media/ prints its own:

- **In**: `ADMIN_SUBNET`'s SSH and ping, and the Pi, which carries Traefik,
  Uptime Kuma and its SSH. No other LAN host reaches the VM at all.
- **Out**: `DNS_SERVERS` on 53, the Pi's 443 for Authentik and its 3128 for
  Squid, which refuses every destination at home, and the public IPv4
  internet, listed range by range. Every other address in the house,
  broadcast, multicast and all of IPv6 are dropped.
- **As itself**: only from `VM_PERSONAL_HOST` and the VM's own MAC, and no
  DHCP, since the address is fixed (section 1).

A compromised Wallos or linkding that escaped its container and took root
here would then reach about what a DMZ host reaches: the internet, and the
Pi's DNS, HTTPS and Squid. `validate.sh` walks the file over some 4,200
flows, at every port the stacks publish and every port a rule names, from
and to every address one names, IPv6 included. The rules end in a drop each
way, both policies drop as well, and the internet is listed rather than
granted as "everything but home", so a line Proxmox could not parse, rule or
option, would take reach away, never grant it.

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
   ssh <personal-vm> 'cd /opt/selfhost/personal && make -s proxmox-firewall' > <vmid>.fw &&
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
   `VM_PERSONAL_HOST` is fixed, not a lease, and the Pi's 443 answers while
   the Pi's 80, which the Pi answers every LAN host, does not. No IPv6
   neighbour answers. From a LAN machine outside `ADMIN_SUBNET`, the VM no
   longer answers ping (docs/04-security.md).

   See both lines fail once, as they must without this layer. Set the VM's
   **Firewall > Options > Firewall** to No, which lifts it at once while
   table inet personal stays in force, and run `sudo make smoke`: it must
   name the Pi's 80 and each LAN host that answered `ff02::1`. Set it back
   to Yes and run it again. Linux answers a multicast ping by default. On a
   LAN where no host does, none is named, and the IPv6 line proves nothing
   there.

Proxmox does not read `.env`. When `VM_PERSONAL_HOST`, `PI_LAN_IP`,
`ADMIN_SUBNET` or `DNS_SERVERS` changes, print and write the file again. What
the VM sends and Proxmox drops is logged in the VM's **Firewall > Log**: a
burst there names what something on the VM tried to reach.
