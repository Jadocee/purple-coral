# The Proxmox VM

The stack runs in a VM on the Proxmox host, not in a container on it and not
on the host itself. The VM has its own kernel, so its nftables table and its
containers are its own: a mistake in either cannot touch the hypervisor or
the other guests, and the gateway's model ("an ordinary LAN member at
`VM_MEDIA_HOST` that answers the Pi alone") is literally true of it.

The host itself is set up in the gateway's docs/08-proxmox.md: installing
it, its address, gateway and resolver, the VLAN-aware bridge and who may
reach its web UI. Everything here is done in that web UI. The few steps that
need a shell on the host use its **Shell** (the node, then Shell).

## 1. Create the VM

Debian 13 (trixie) is what the scripts are written and tested against, and
what the estate runs on every VM: the estate's
[docs/decisions.md](../../docs/decisions.md) says why.

The host this is written for is a desktop PC: an AMD Ryzen 5 2600 (Zen+, 6
cores and 12 threads, AVX2 but no AVX-512 and no integrated graphics), 16 GB
of DDR4 and the GeForce GTX 1070 Ti that section 3 passes to this VM, which
is also the card the host boots on. Its memory sets this VM's, below, and
its lack of integrated graphics sets how the card is handed over (section
3).

The gateway's `scripts/proxmox-vm.sh` creates the VM on the Proxmox host
with these settings and installs Debian on it (the gateway's
docs/08-proxmox.md, section 10). The web UI shows them under the VM's
**Hardware** and **Options**. With `--data-disk` and `--gpu` it attaches the
library disk and the card as well, and setup's `storage` and `gpu` steps make
each ready in the VM (sections 2 and 3). The gateway's `make proxmox-vm` runs
the script from the Pi, handing the card over first, then installs the VM as
docs/02-install.md does. It asks first for what only the operator knows,
Mullvad's account number among it, or for a VM made before whether the
account has changed.

| Setting | Value | Why |
|---|---|---|
| Machine | `q35`, BIOS `OVMF (UEFI)`, with an EFI disk on `local-lvm` holding Secure Boot's keys, or none with the card, which leaves Secure Boot off | PCIe passthrough, section 3, needs both. Secure Boot would refuse NVIDIA's driver until its key was enrolled at the VM's console by hand (docs/decisions.md) |
| CPU | type `host`, 4 cores | FlareSolverr's Chromium and the transcoders use instructions the default `x86-64-v2-AES` model hides, AVX2 among them. 4 + 2 + 2 + 1 for the four LAN VMs, with the DMZ's, fit the host's 12 threads |
| Memory | 6 GiB, all of it pinned once the card is passed through (section 3) | below |
| OS disk | Debian 13's cloud image, grown to 64 GiB, SCSI controller VirtIO SCSI single, Discard, IO thread and SSD emulation on, on SSD storage | images (about 15 GB), `CONFIG_ROOT` and Jellyfin's metadata. The databases want low latency |
| Network | VirtIO on `vmbr0`, the LAN bridge, VLAN Tag `1`, *Firewall* ticked | Proxmox filters the VM from outside it once section 6 gives it rules. Until then the tick passes everything. With no tag the VM's port joins every VLAN the bridge carries, the DMZ's included, and Proxmox's firewall checks a tagged frame's source MAC alone (the gateway's docs/08-proxmox.md, section 5) |
| Options | Qemu Agent on. **Start at boot** left off by the script, and set once section 3's passthrough is proven (the host back from a reboot with the card on `vfio-pci`, `nvidia-smi` naming it in the VM and `make transcode` passing), or at once with no card. The gateway's `make proxmox-vm` sets it so. By hand, it is in the VM's Options, or `qm set <vmid> --onboot 1`. **Use tablet for pointer** off, which the script sets | clean shutdowns from the host, and the VM's address shown in the web UI. No USB pointer for the host to keep up while the VM idles (the estate's docs/decisions.md, The LAN VMs made by script). This VM takes the card the host boots on: started by hand, a passthrough that misbehaves fails one start you are watching, not every boot of a host whose screen is dark |

**Memory.** This VM gets 6 GiB, and once the card is passed through all of
it is pinned for the card's use, so none of it goes back to the host while
the VM idles (section 3). On this host's 16 GB, a little under 16 GiB as
Linux sees it, the guests share:

| Guest | Memory |
|---|---|
| Proxmox itself | about 2 GiB, the minimum Proxmox states for itself, with its root on `ext4` and the guests' disks on LVM-thin, `local-lvm` (the gateway's docs/08-proxmox.md, section 3): not ZFS, whose cache would take memory the guests need |
| this VM | 6 GiB, pinned |
| the personal VM | 3 GiB, ballooning down to 2 GiB (its own docs/01-proxmox.md) |
| the apps VM | 2 GiB, ballooning down to 1 GiB. 3 GiB, down to 2 GiB, with its `convert` profile |
| the Renovate VM | 1.5 GiB, ballooning down to 512 MiB (its own docs/01-proxmox.md) |
| the DMZ's VMs | what remains, about 1 GiB each |

That is 14.5 GiB before the DMZ's VMs, 15.5 with `convert` and 16.5 or 17.5
with the DMZ's two: ballooning and KSM, which Proxmox runs by itself
(`ksmtuned`), take back what the other guests are not using. The core and
the default profiles should idle well under 6 GiB, since Jellyfin transcodes
on the card rather than in memory. That is reckoned, not yet measured on the
VM (docs/gaps.md, item 38). Tdarr, Dispatcharr and transcoding on the CPU
need more than a 16 GB host can give beside the other guests: turn on the
`tdarr` or `iptv` profile only once the host has more memory. The core
alone, with no profile on, runs in 4 GiB. The `logs` profile's agent and its
socket proxy took 16 and 18 MiB, measured.

The cheapest change in the whole system is the host's memory. 32 GB of DDR4,
two 16 GB modules or two more 8 GB ones where the board has free slots,
gives this VM 8 GiB and the personal VM 4 GiB, with room to spare.

From the admin machine's checkout, in `gateway/`, once the host's `--check`
passes with the card handed over (section 3), and with the library disk's
name found (section 2):

```bash
ssh root@<the Proxmox host> bash -s -- media 192.168.0.22 <you> --dns 192.168.0.2 \
  --gpu auto --data-disk /dev/disk/by-id/ata-<model>_<serial> < scripts/proxmox-vm.sh
```

Without `--gpu` the VM has no card, Jellyfin transcodes on the CPU, and
`ollama` leaves its profiles (section 3).
Without `--data-disk` the library and the archives stay on the VM's own
disk. Either is added later by hand (sections 2 and 3). The script attaches
both once Debian's first boot is done, then starts the VM. Should it not
start with the card, Debian is made all the same, and the script names the
host's log that says why and the command that starts the VM without it.

`<you>` is your own account, the operator. The script gives it your SSH keys
and a password for sudo, and gives root a password that opens the VM's
console alone, the way back in should sudo or SSH ever fail (section 5).
It prints both once: keep them in your password manager. It also installs
`qemu-guest-agent`, `sudo`, `git`, `make` and `ca-certificates`, enough to
clone the repository and run `make setup`, whose first step installs the
rest, Podman included (docs/02-install.md, section 1).

The VM's fixed address is `VM_MEDIA_HOST`, `192.168.0.22` in the examples.
The gateway expects it there (its `.env` carries the same value), and the
router reserves it outside its DHCP pool, as the gateway's docs/08-proxmox.md
section 1 and docs/05-router.md section 1 set out. The script sets it in the
VM itself as well, rather than leaving a lease to be renewed: Proxmox's
firewall passes no DHCP (section 6), so a lease would lapse, and `make smoke`
fails one. On Proxmox the virtio NIC is `ens18`. That is `LAN_IF`.

`--dns` is the VM's resolver, the one the containers use, `DNS_SERVERS`: the
Pi's AdGuard at `192.168.0.2`, or the gateway's `DNS_VIP` with its failover
on. Proxmox's firewall around the VM admits DNS to those addresses and to no
other at home. `ip addr show ens18` lists the address without the `dynamic`
that marks a lease.

## 2. Storage for DATA_ROOT

Everything under `DATA_ROOT` must be **one filesystem**. Sonarr and Radarr
import a finished download by hardlinking it into the library, which costs
no space and no time, and `link()` refuses to cross filesystems: across two,
every import silently becomes a full copy. `host-prep.sh` refuses a split
tree and proves a hardlink works before the stack starts.

This host has three disks:

| Disk | Holds | Set up in |
|---|---|---|
| the 250 GB SSD | Proxmox VE, and every VM's OS disk (`local-lvm`) | the gateway's docs/08-proxmox.md |
| one HDD | this VM's library, `DATA_ROOT`, and on a partition of its own the nightly archives, `BACKUP_DEST` | option a, below |
| the other HDD | nothing of this stack's: the thin pool `hdd`, which holds the apps and personal VMs' data disks | the gateway's docs/08-proxmox.md, section 10 |

The archives sit on the HDD rather than beside `CONFIG_ROOT` on the SSD, so
that either disk's loss is recovered from the other:

- **The SSD:** reinstall, rebuild this VM and restore its newest archive
  from the HDD (section 4).
- **The HDD:** the library and the archives go. The configuration lives on,
  on the SSD, and Sonarr's and Radarr's databases list everything the library
  held, to search for again.

Three ways to give the VM that filesystem, in order of preference:

**a. Pass a whole disk through.** The simplest and the fastest. The VM owns
the disk outright. The host stops using it. On this host, it is the HDD you
give the library. The other stays yours.

**1. Find the disk, and what it holds.** On the node, **Disks** lists each
disk with its model, serial, size, usage and S.M.A.R.T. health. The disk for
the VM must show no usage by the host: no LVM, no ZFS and no directory storage
on it. Then, in the node's Shell, get its stable name and its contents:

```bash
ls -l /dev/disk/by-id/ | grep -v part   # ata-<model>_<serial> -> ../../sdb
lsblk -f /dev/sdb                       # the name above. FSTYPE and LABEL: empty, or an old library?
```

**2. Pass it to the VM.** A new VM takes it with `--data-disk` and that name
(section 1). The script takes a disk by its name under `/dev/disk/by-id`,
never by `/dev/sdX`, which can change at boot. It refuses a partition, a disk
the host has mounted, holds open or takes up at boot as an LVM, ZFS, RAID or
swap member, and a disk another VM has. Once Debian's first boot is done it
attaches the disk as `scsi1`, with an IO thread and `backup=0`, which keeps
the multi-terabyte disk out of the host's weekly dump of the VM, as that
copies its OS disk alone (section 4). An SSD gets `discard=on` and SSD
emulation as well. An HDD has no TRIM, so neither buys anything there.

An existing VM takes the disk by a command in the host's Shell, as the web UI
has no field for a whole disk:

```bash
qm set <vmid> --scsi1 /dev/disk/by-id/ata-<model>_<serial>,backup=0,iothread=1
```

**3. In the VM, setup's `storage` step**, or `make storage` on its own,
partitions and mounts it. `MEDIA_DISK` in `.env` names the disk. Left empty,
it is the one `--data-disk` attached. A blank disk gets two ext4 partitions:
`backup`, a fifth of the disk up to 200 GiB, for the nightly archives, and
`media`, the rest, for the library. The library's filesystem has an inode
per MiB rather than per 16 KiB, with none of it reserved for root, which
leaves tens of GiB of a multi-terabyte disk to the library. Each is mounted
by its label from `/etc/fstab`:

```
LABEL=media   /srv/media/data ext4 defaults,noatime,nofail 0 2
LABEL=backup  /srv/backup ext4 defaults,noatime,nofail 0 2
```

`DATA_ROOT=/srv/media/data` and `BACKUP_DEST=/srv/backup/media`, the
defaults, are then both on the HDD, and the `host` step makes the trees on
them. The step never mounts over files on the VM's own disk, which the mount
would hide. With no disk attached and `MEDIA_DISK` empty, it says that both
stay on the VM's own disk.

`nofail` lets the VM boot without the disk, should it fail or come loose,
and stay reachable over SSH. Every container that binds `DATA_ROOT` then
waits for its mount, and the backup and the drill refuse to run. The health
timer reports the missing mount within five minutes (docs/decisions.md).
Once the disk is back, `make storage` mounts it, and `make up` starts what
waited.

They are two filesystems on purpose. The \*arrs mount `DATA_ROOT` whole, and
an archive holds every app's keys, so the archives stay outside it. 200 GiB
leaves room for `BACKUP_KEEP`'s fourteen archives as Jellyfin's metadata
grows. `df -h /srv/backup` shows how much is left.

A disk that already holds a library worth keeping, on ext4 or XFS, needs no
formatting. Label its filesystem `media` (`e2label`, or `xfs_admin -L`), and
the step mounts it as it is, with a filesystem labelled `backup` beside it
if the disk has one. Without one, `BACKUP_DEST` stays on the VM's own disk.
Then, with `sudo`, move what it holds into the folders the `host` step makes
under `media/`: `DATA_ROOT` is root's, so nothing else can take an entry out
of it (docs/decisions.md). Any other disk that is not blank is refused
untouched, with a list of what it holds. On NTFS or exFAT a library cannot
serve: copy it off, start the disk blank and copy it back. Starting it blank
erases it: `wipefs -a` on each of its partitions, then on the disk.

The host still sees the physical disk, so it goes on watching its
S.M.A.R.T. health in the same **Disks** list. Its notifications report a
failing disk (the gateway's docs/08-proxmox.md, section 9). Inside the VM the
disk is virtual, and reports no health of its own.

**b. virtiofs**, when the host must keep the filesystem: a ZFS dataset, or a
disk another guest also reads. Proxmox VE 8.4 and later configure it in the
web UI: Datacenter, Directory Mappings, add the host path. Then the VM's
Hardware, Add, Virtiofs, choose the mapping.

```bash
# in the VM, with the mapping's tag
echo 'media /srv/media/data virtiofs defaults,nofail 0 0' >> /etc/fstab
mount /srv/media/data
```

Hardlinks work within one virtiofs share. Keep `torrents/` and `media/` in the
same mapping: two mappings are two filesystems again.

**c. NFS from a NAS.** Not with section 6's firewall, which this VM is meant
to have: Proxmox then refuses the VM every address at home but
`DNS_SERVERS` and the Pi, the NAS's included, and the mount stops working
the moment that file is written. With it, use a or b. Without it, mount the
share on the VM, never inside a container, and export the whole tree as one
share, NFS v4.1 or later with `hard` mounts. The kernel does the mounting, so
no container needs a path to the NAS, and the firewall's rule that
containers never reach the LAN costs nothing. The account's IDs, `PUID` and
`PGID`, must mean the same on the NAS.

## 3. GPU passthrough

Optional. Without a GPU, Jellyfin and Tdarr transcode on the CPU, which is
fine for direct play and one or two software transcodes. With one, the
firmware's settings are made by hand, and three scripts do the rest: the
host's hands the card to `vfio-pci`, the VM builder attaches it to the VM
and setup's `gpu` step installs its driver there. Each changes only what
differs from what it leaves, and each refuses, with nothing changed, what
would leave the card half given.

**1. The host's firmware**, in its setup screen as the PC starts (Del or F2
on most boards). The names vary by board and firmware version. These are the
usual ones on an AMD board such as this host's:

- **SVM Mode** on: any VM needs it.
- **IOMMU** set to Enabled, not Auto, under AMD CBS > NBIO Common Options on
  many boards.
- **Above 4G Decoding** on: the card's memory is mapped there.
- **CSM** off, so the host boots by UEFI alone and the card starts through
  its UEFI GOP.
- **Restore on AC Power Loss** set to Power On, so the host comes back after
  a power cut.
- The card in the top x16 slot, the one wired to the CPU, where it normally
  gets an IOMMU group of its own.

**2. The host.** From the Pi's `gateway/`, hand the card over:

```bash
make proxmox-host ARGS='--gpu auto'
#   --gpu auto: the card at 0000:01:00, 10de:1b82.
#   Restart it now, and check it once it is back? [Y/n]
```

The card goes to `vfio-pci` from the host's next boot, so the run offers the
restart. It then waits for the host to answer on a new boot, and checks it
(the gateway's docs/08-proxmox.md, section 6). From another machine's
checkout, in `gateway/`, the same by hand waits for the host before its
check:

```bash
ssh root@<the Proxmox host> bash -s -- --gpu auto < scripts/proxmox-host.sh
ssh root@<the Proxmox host> reboot
#   once the host answers again, after a minute or more:
ssh root@<the Proxmox host> bash -s -- --check < scripts/proxmox-host.sh
```

`--gpu auto` finds the card itself: on this host, with no integrated
graphics, the only display card there is. Beside an iGPU the host boots on
it takes the other, and with more cards than that it names them and stops.
`--gpu` also takes an address, the one lspci prints at the start of the
card's line, without its `.0`, for all of the card's functions: `01:00`
here, though on this host's AMD board it may well be another. This lists
the cards and their addresses:

```bash
ssh root@<the Proxmox host> lspci -nn | grep -iE 'vga|3d|display'
#   01:00.0 VGA compatible controller [0300]: ... GP104 [GeForce GTX 1070 Ti] [10de:1b82]
```

`--gpu` hands each function, the GPU and its HDMI audio, to `vfio-pci` at
every boot from the next, so that no host driver claims either. It writes
their IDs to `/etc/modprobe.d/selfhost-vfio.conf`, ahead of each driver that
would take one, with `nouveau` blacklisted for NVIDIA's card. It loads
vfio's modules from `/etc/modules-load.d/selfhost-vfio.conf` and puts the
IOMMU in passthrough mode, `iommu=pt`. With GRUB, which this host boots with
as its root is `ext4`, the kernel's options go in
`/etc/default/grub.d/selfhost-passthrough.cfg`. With systemd-boot they go in
`/etc/kernel/cmdline`. It refuses while the IOMMU is off, and it refuses a
card that shares its IOMMU group with another device, as Proxmox passes a
group whole: move the card to another slot rather than pass that device too.
After the reboot, `--check` says whether each function is `vfio-pci`'s and
whether the kernel started with each option. A later run without `--gpu`
leaves the card as it was handed over.

**This host boots on the card.** The Ryzen 5 2600 has no integrated graphics,
so the GTX 1070 Ti is the host's own display as well. The firmware's
framebuffer on it keeps part of the card's memory, and the host's `dmesg` then
shows `BAR 1: can't reserve` when the VM starts, and the card fails in the
VM. So the kernel must leave that framebuffer alone, and `--gpu` adds
`initcall_blacklist=sysfb_init` to the kernel's options whenever the host
booted on the card it is given. From then on the host's screen goes dark as
its kernel starts, and stays dark while the card is `vfio-pci`'s: the host is
reached through its web UI and SSH, from `ADMIN_SUBNET` (the gateway's
docs/08-proxmox.md, section 8). If neither answers, bring the screen back
for one boot by hand. The firmware still drives the card until the kernel
starts, so the GRUB menu shows (Esc as the host starts, if it does not):
press `e` on the first entry, delete `initcall_blacklist=sysfb_init` from the
line that begins `linux`, and press Ctrl-X. That boot has a console and no
working passthrough. Mend what kept the network away, then reboot as normal.
This is why the VM's **Start at boot** stays off until passthrough is proven
(section 1).

**3. The VM.** `scripts/proxmox-vm.sh media ... --gpu auto` (section 1)
makes the VM with the card, the one display card `vfio-pci` holds. It
refuses the card while any of its functions is not yet `vfio-pci`'s, or
while another VM has it. Debian's first boot runs without the card and
blacklists `nouveau`, the kernel's own driver for NVIDIA's cards, so that it
never takes the card ahead of NVIDIA's driver. The script then attaches the
card as `hostpci0`, with all its functions and PCI-Express, and starts the
VM. Ballooning is off for this VM, card or none: passthrough pins all of the
VM's memory for the card's DMA, so a balloon could never give any back, and
the host needs the VM's whole memory free to start it. Primary GPU stays
off: the card transcodes, and the VM keeps its own console.

With the card, the VM is made with Secure Boot off, as its EFI disk holds no
keys. With Secure Boot on, the kernel would refuse NVIDIA's module until the
key DKMS signs it with was enrolled at the VM's console by hand
(docs/decisions.md).

An existing VM takes the card by hand once the host's `--check` passes: the
VM's **Hardware > Add > PCI Device**, *Raw Device* `0000:01:00.0`, the GP104
[GeForce GTX 1070 Ti], with **All Functions** ticked and **Primary GPU** left
unticked, and under *Advanced*, **PCI-Express**. Then **Hardware > Memory**:
under *Advanced*, untick **Ballooning Device**. And **Options > Start at
boot** off, which a VM made without the card has on, until `make transcode`
has passed with the card (section 1). The same in the host's Shell:

```bash
qm set <vmid> --hostpci0 0000:01:00,pcie=1 --balloon 0 --onboot 0
```

With an NVIDIA card, put `ollama` back into `COMPOSE_PROFILES` in the VM's
`.env` and into the gateway's `MEDIA_PROFILES`, then `make reload` in the VM
and on the Pi. The VM's runs its `gpu` step, below, and pulls the model.

**4. In the VM, setup's `gpu` step**, or `make gpu` on its own. `GPU` in
`.env` names the card's maker: `nvidia`, `intel`, `amd` or `none`. Left
empty, as `.env.example` leaves it, the step takes the maker of the card it
finds on the VM's bus and writes it there. Once the card is proven, it names
the maker's file in `COMPOSE_FILE`, `compose.gpu-nvidia.yaml` or
`compose.gpu-intel.yaml`, and not before, because a `devices:` entry for an
absent device stops the container starting at all. With no card it says that
Jellyfin transcodes on the CPU, and takes any GPU file out. `GPU=none` leaves
a card unused. `make smoke` runs the step's own check daily.

Ollama serves on an NVIDIA card alone. Where the VM has none, or one of
Intel's or AMD's, take `ollama` out of `COMPOSE_PROFILES` here and of the
gateway's `MEDIA_PROFILES`, or its step and `make smoke` fail. The gateway's
`make proxmox-vm` does so for a VM it makes without one. Inbox Zero on the
personal VM then needs another `INBOX_ZERO_LLM_PROVIDER` than `ollama` (its
docs/02-install.md, section 7).

### Intel iGPU (Quick Sync)

Pass the whole iGPU to the VM, `--gpu 00:02` to both scripts. The host then
has no console on it. In the VM the `gpu` step adds `non-free-firmware` to
Debian's sources and installs `firmware-intel-graphics`, the GPU firmware for
low-power encoding, then looks for the render node, `/dev/dri/renderD128`.
The kernel loads the firmware at boot, so a first run may ask for a reboot
and `make gpu` again. The containers carry their own media drivers. An AMD
card takes the same path, with `firmware-amd-graphics` and the same file,
`compose.gpu-intel.yaml`, which hands the containers the render node.

Sharing the iGPU between host and guests instead, through SR-IOV virtual
functions on 12th-generation and later parts, needs an out-of-tree kernel
module on both sides. It works, and it is a maintenance commitment every
kernel update renews. Whole-device passthrough has none.

### NVIDIA: the GeForce GTX 1070 Ti

Written for the GTX 1070 Ti, a Pascal (GP104) card. Another NVIDIA card
differs in its PCI IDs, its driver branch and the codecs it does, and the
steps are otherwise the same.

**The driver.** Debian 13 packages NVIDIA's 550 driver, which supports
Pascal, and the `gpu` step takes it from Debian and from nowhere else. The
580 branch is the last to support Pascal, and NVIDIA's own CUDA repository
for Debian 13 carries only 590 and later: its driver would not know the
card, and one has been reported to leave a GTX 1070 Ti's machine unable to
boot. The VM stays on trixie's own kernel as well, since DKMS must build the
module for every kernel installed, and the 550 module does not build against
the newer kernels in trixie-backports.

The step adds `contrib`, `non-free` and `non-free-firmware` to Debian's
sources for trixie, keeping each file it changes in
`/var/backups/selfhost-apt` first. Debian's cloud image, which the VM runs,
names the archive in mirror lists under `/etc/apt/mirrors`, and a source
whose list names only Debian's archive counts as Debian's. It installs the
kernel's headers and the driver without a desktop's packages:
`nvidia-kernel-dkms`, `nvidia-smi`, `libcuda1`, `libnvcuvid1`,
`libnvidia-encode1`, `nvidia-vulkan-icd`, `libegl-nvidia0` and
`nvidia-persistenced`. From their libraries the container toolkit hands
Jellyfin CUDA, NVDEC and NVENC, and Ollama Vulkan. DKMS builds the module for
each kernel installed, and the step loads it and has `nvidia-smi` name the
card:

```bash
nvidia-smi --query-gpu=name,driver_version --format=csv,noheader
# NVIDIA GeForce GTX 1070 Ti, 550.163.01
```

It then starts `nvidia-persistenced`, which keeps the card set up between
transcodes. Its package starts it before the module is built, when it cannot
reach the card, so a first install would leave it stopped until a reboot.

On a VM given the card by hand, `nouveau` may hold it already. The driver's
package keeps `nouveau` off from the next boot, so the step says to reboot
the VM and run `make gpu` again.

**Secure Boot.** A VM made with the card has it off. On one with it on, the
kernel refuses a module it cannot verify. DKMS signs the module with a key of
its own, `/var/lib/dkms/mok.pub`, and the firmware must be told to trust that
key. The step queues it with `mokutil`, prints a one-time password and stops.
Open the VM's **Console** in Proxmox and reboot the VM from there. At the
blue MOK management screen: Enroll MOK, Continue, Yes, the password, then
Reboot. Then `make gpu` again.

**The container toolkit**, from NVIDIA's repository for it, which carries the
toolkit and no drivers. The step writes that repository's source with the key
the estate keeps, `tools/apt-keys/nvidia.asc`, installs
`nvidia-container-toolkit-base` at `tools/host-packages.txt`'s pin and holds
it there. Renovate proposes each newer release of it. Podman reaches the card
through CDI, so `nvidia-ctk runtime configure`, which is for Docker's engine,
is not run. The toolkit's own `nvidia-cdi-refresh` writes the card's spec,
`/var/run/cdi/nvidia.yaml`, at each boot and after each driver upgrade. The
step enables it and runs it once. Jellyfin's unit names the device from that
spec, `nvidia.com/gpu=all`, and starts after it is written.

**Jellyfin.** Once the step has named `compose.gpu-nvidia.yaml` in
`COMPOSE_FILE`, these two lists in `.env` are what the GTX 1070 Ti does, and
`.env.example` ships them:

```
JELLYFIN_HW_DECODE=h264,hevc,hevc-10bit,mpeg2video,mpeg4,vc1,vp8,vp9,vp9-10bit
JELLYFIN_HW_ENCODE=h264,hevc
```

Setup's `transcode` step, or `make transcode` later, proves each one on the
card before Jellyfin is told of it. It runs Jellyfin's own FFmpeg inside its
container, as its account, the way Jellyfin 12.4 does. A codec passes only if
its frames reach GPU memory, and HDR10 must be decoded, tone-mapped and
encoded on the card. VC-1 alone is taken on trust, as FFmpeg has no encoder to
make a sample of it, and the step and `make smoke` say so. Any other codec it
cannot make a sample of fails. The step then sets Jellyfin's Dashboard,
Playback, Transcoding page to NVENC with exactly those codecs, and trickplay
to decode on the card from key frames alone (docs/decisions.md). It names
anything the card cannot do and sets nothing until the list is corrected,
because Jellyfin fails every stream in a codec it believes the card decodes
when the card cannot. `make smoke` repeats the proof daily, so a kernel or
driver update that takes the card away is reported before a film fails to
play.

| Codec | The GTX 1070 Ti decodes | and encodes |
|---|---|---|
| H.264 | yes | yes |
| HEVC, 8- and 10-bit | yes | yes |
| HEVC range extensions, 4:2:2 and 4:4:4 | no | - |
| VP9, 8- and 10-bit, VP8, MPEG-2 and VC-1 | yes | no |
| MPEG-4 Part 2 (DivX, Xvid) | yes, up to 2048x1024 | no |
| AV1 | no | no |

What the card does not decode, the CPU does, and the card still encodes the
result. On this host that is AV1 above all: this VM's four threads of a Zen+
CPU decode it in software, and a 4K AV1 stream may be more than they decode as
fast as it plays. Direct play, to a client that decodes AV1 itself, needs no
decoding here at all.

The same file gives Tdarr and Dispatcharr the card. Each uses it as its own
settings say: a Tdarr flow that encodes with `hevc_nvenc`, on a node given
GPU workers. A Dispatcharr stream profile whose FFmpeg arguments use
`h264_nvenc`.

| What you see | What it means |
|---|---|
| host `dmesg`: `BAR 1: can't reserve` | the host booted on the card without `initcall_blacklist=sysfb_init`: the host's `--check` says so, and `--gpu` adds it |
| `proxmox-vm.sh`: `did not start with the card` | the host's `journalctl -k -b \| grep -i vfio` says why. `qm set <vmid> --delete hostpci0` starts the VM without it meanwhile |
| `qm start`: `failed to reset PCI device`, then the VM runs | harmless: the kernel has no reset for the card alone, and Proxmox starts no VM whose card does not answer. `make transcode` proves the card |
| `nvidia-smi` in the VM: `couldn't communicate with the NVIDIA driver` | the module is not loaded: `make gpu` says why, from Secure Boot's key to a module built for another kernel |
| Jellyfin's unit fails: `setting up CDI devices: unresolvable CDI devices nvidia.com/gpu=all` | `/var/run/cdi/nvidia.yaml` is missing: `make gpu` runs `nvidia-cdi-refresh` again, and `journalctl -u nvidia-cdi-refresh` says why it failed |
| Ollama's unit fails at once: ``error executing hook `/usr/bin/nvidia-cdi-hook` `` | one of the toolkit's hooks writes in a folder of the container's read-only root that has no tmpfs. `make validate` names one taken out of `compose.gpu-nvidia.yaml`, and `../tests/media-vm.sh` finds one a new release of the toolkit needs (docs/decisions.md, Ollama's read-only root with the card) |
| `make transcode`: `nvidia-smi is not in the container` | Jellyfin's unit was rendered without the card: `make up` renders it from `COMPOSE_FILE` again and restarts it |
| `make transcode`: `Cannot load libnvidia-encode.so.1`, or `libnvcuvid.so.1` | the VM lacks that library: `make gpu` installs it |
| `make transcode`: `the card refused it` | the card cannot decode that codec: take it out of `JELLYFIN_HW_DECODE` |
| `make transcode`: `NVDEC was not tried on` | FFmpeg could not make that codec's sample, so the card was never asked: run it again, and if it still fails, take the codec out of `JELLYFIN_HW_DECODE` for the CPU to decode |

## 4. Backups, and rebuilding the VM

Inside the VM, `backup.sh` writes a consistent copy of `CONFIG_ROOT` every
night to `BACKUP_DEST`, on the HDD (docs/05-operations.md). That archive and
this directory are everything the VM needs to be rebuilt.

**The host's weekly dump holds this VM's OS disk**, as the gateway's
docs/08-proxmox.md, section 12, sets it up for every LAN VM: to storage off
the SSD, never `local`, which is on it, with the HDD left out by its
`backup=0`. The dump is QEMU's own copy of the running VM, which neither the
card nor the passed-through disk stops, though that disk does stop a Proxmox
snapshot, taken only when every disk can be. The library needs no dump: it
is on the disk that outlives the SSD.

**Keep `.env` where a lost SSD cannot take it with it:** in your password
manager, or with `BACKUP_AGE_RECIPIENT` set, so that each archive carries it
encrypted (docs/05-operations.md). It is the Pi's own, the public half of
the backups' key pair, which the gateway's setup makes or takes from you
(its docs/01-install.md, "The backups' key pair") and `make env-import`
brings here.

**Copy the archives off the host.** The HDD is in the same machine, so the
archives on it outlive a mistake made in an app, not the host. With
`BACKUP_OFFBOX_REMOTE` naming an rclone remote in root's `rclone.conf` and
`BACKUP_AGE_RECIPIENT` set, `schedule.sh` installs
`media-backup-push.timer`, and each night's archive is encrypted to that
recipient and copied off the VM at about 04:15, after the personal VM's push
(`make backup-push` runs it now). `media-offbox-verify.timer` reads the
newest copy back on the 1st and the 15th, every byte, and fails unless it is
the size and SHA-256 that left (`make backup-verify` runs it now). Give
rclone a key that can write, list and read but not delete: the push writes a
probe each run, tries to delete it and fails if it can, since root on a
compromised VM reads the same `rclone.conf`. The key each provider needs, as
the gateway's docs/01-install.md, "Copying it off the device", argues
permission by permission:

- **Backblaze B2:** an application key restricted to the bucket, with
  `listBuckets`, `listFiles`, `readFiles` and `writeFiles`, and none of
  `deleteFiles`, `writeBuckets` or the file-lock capabilities.
  `writeBuckets` could set a lifecycle rule that deletes on its behalf.
- **S3:** versioning on, and a policy for the VM's user allowing
  `s3:ListBucket` on the bucket, `s3:PutObject`, `s3:GetObject`,
  `s3:GetObjectVersion` and `s3:AbortMultipartUpload` on its objects, as
  well as `s3:PutObjectAcl` on them only where `s3:x-amz-acl` is
  `bucket-owner-full-control`, the one ACL the push sets, and nothing else:
  in particular not `s3:DeleteObject`, `s3:DeleteObjectVersion`,
  `s3:PutLifecycleConfiguration`, `s3:PutBucketVersioning` or
  `s3:BypassGovernanceRetention`. The gateway's page gives it as JSON, with
  the reason for each.

The estate's docs/backups.md, section 3, makes a B2 bucket, its lifecycle
rules and a key for each host held to that host's prefix.

Each push leaves its probe, `.media-delete-probe-<time>`. Retention is the
provider's, set with another credential as lifecycle rules that expire old
versions and the probes, since the push only ever adds. The read-back
cannot show that a copy decrypts, since the private key is never on the
VM. To prove one restores, fetch it and decrypt it where the key is, then
drill it on the VM, which holds the same archives in the clear:

```bash
rclone copyto <remote>/media-<stamp>.tar.gz.age ./media-<stamp>.tar.gz.age
age -d -i <private-key> -o media-<stamp>.tar.gz media-<stamp>.tar.gz.age
sudo ./scripts/restore.sh --drill ./media-<stamp>.tar.gz
```

**After a lost SSD**, with a dump of this VM on the host's backup storage,
restore the VM rather than rebuild it: the gateway's docs/08-proxmox.md,
section 12, "After a lost SSD", then the newest archive over it, as step 4
below restores it, for the nights since the dump. Without a dump:

1. Reinstall Proxmox VE on the new SSD (the gateway's docs/08-proxmox.md).
2. Create this VM again (section 1), giving it the HDD with `--data-disk`.
   Setup's `storage` step, in step 3, finds its filesystems labelled `media`
   and `backup` and mounts them as they are: it partitions a blank disk
   alone, so neither the archives nor the library is erased.
3. Install the stack with a copy of your saved `.env`, the archive's
   `env.age` decrypted or your own (docs/02-install.md, section 3). The
   empty Jellyfin, autobrr and Homarr refuse the keys it holds, so the
   install writes new ones into the copy. If it stops at a step that needs
   what the restore brings back, go on to step 4 from there.
4. Put the saved `.env` back over the copy, then restore the newest archive
   from before the rebuild, since the install's last step made one of the
   empty apps: `make restore ARCHIVE=/srv/backup/media/media-<stamp>.tar.gz`.
   The restored apps know every key the saved `.env` holds.
5. Finish the install against the restored apps:
   `./scripts/setup.sh --from stack`. It runs every step from the stack on,
   among them `schedule`, which installs the heal, backup, drill and smoke
   timers that the restore does not. Then `sudo make smoke`, and again
   after anything it fails on is fixed.

## 5. The way back in

The VM firewall admits SSH from the Pi and from `ADMIN_SUBNET` only. If that
is wrong, `firewall.sh` reverts it after 120 seconds unless you typed
`keep`. If you did, the Proxmox console (the VM's Console tab) needs no
network at all:

```bash
nft delete table inet media      # netavark's table is untouched
```

Then correct `.env` and run `sudo ./scripts/firewall.sh` again.

If Proxmox's firewall shuts SSH out instead, the console still works, and on
the host the VM's **Firewall > Options > Firewall: No** lifts that layer at
once while table inet media stays in force. Then print and write the file
again, as section 6 says.

Every console here is the web UI's. The host's own screen is dark once the
card is the VM's (section 3), so the VM's Console tab, in the host's web UI
from `ADMIN_SUBNET`, is the way in. If the host's web UI is out of reach as
well, section 3's GRUB edit gives the host its screen back for one boot.

## 6. Proxmox's firewall around the VM

table inet media is written by root on this VM, so whoever takes root here
can rewrite it, and netavark's with it. Proxmox can hold a second
firewall at the VM's network device, outside the VM, where nothing the VM
runs reaches. `make proxmox-firewall` prints it from `.env`:

- **In**: `ADMIN_SUBNET`'s SSH and ping, and the Pi, which carries Traefik,
  Uptime Kuma, Dozzle and its SSH. No other LAN host reaches the VM at all.
- **Out**: `DNS_SERVERS` on 53, the Pi's 443 for Authentik and its 3128 for
  Squid, which refuses every destination at home, and the public IPv4
  internet, listed range by range. Every other address in the house,
  broadcast, multicast and all of IPv6 are dropped.
- **As itself**: only from `VM_MEDIA_HOST` and the VM's own MAC, and no DHCP,
  since the address is fixed (section 1).

A compromised Jellyfin that escaped its container and took root here would
then reach about what a DMZ host reaches: the internet and the Pi's DNS,
HTTPS and Squid. `validate.sh` walks the file over some 3,500 flows, from
and to every address a rule names, each in its own family. The rules end in
a drop each way and both policies drop as well. The internet is listed
rather than granted as "everything but home", so a line Proxmox could not
parse, rule or option, would take reach away, never grant it.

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
   ssh <media-vm> 'cd /opt/selfhost/media && make -s proxmox-firewall' > <vmid>.fw &&
     grep -qx 'enable: 1' <vmid>.fw && tail -n 1 <vmid>.fw | grep -q '^OUT DROP ' &&
     ssh root@<proxmox> 'cat > /etc/pve/firewall/<vmid>.fw' < <vmid>.fw
   ```

   Then, in the host's Shell,
   `grep -x 'enable: 1' /etc/pve/firewall/<vmid>.fw` must print that line,
   and `pve-firewall compile >/dev/null` must print nothing about
   `<vmid>.fw`. Proxmox skips a line it cannot parse and names it there
   alone. Its daemon logs nothing of the kind.
4. **Tick the device.** The VM's **Hardware > Network Device (net0) >
   Edit**: **Firewall** ticked and VLAN Tag `1`. Section 1 creates the VM
   with both. Set either that is missing here. If Hardware shows the change
   pending, in orange, shut the VM down and start it from Proxmox. A reboot
   from inside the VM does not apply it. In the host's Shell,
   `bridge -c vlan show | grep -A1 fwpr<vmid>p0` must then list VLAN 1
   alone. `2-4094` beneath it is the VM still without its tag.
5. **Prove it** on the VM: `sudo make smoke`. Its Proxmox block must pass:
   the Pi's 443 answers, the Pi's 80, which the Pi answers every LAN host,
   does not, and no IPv6 neighbour answers. From a LAN machine outside
   `ADMIN_SUBNET`, the VM no longer answers ping (docs/04-security.md).

Proxmox does not read `.env`. When `VM_MEDIA_HOST`, `PI_LAN_IP`,
`ADMIN_SUBNET` or `DNS_SERVERS` changes, print and write the file again. What
the VM sends and Proxmox drops is logged in the VM's **Firewall > Log**: a
burst there names what something on the VM tried to reach.
