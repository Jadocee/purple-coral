# The Proxmox VM

Renovate runs in a VM of its own on the Proxmox host, not in a container on
it and not on another guest. The VM has its own kernel, so its nftables
table and its containers are its own, and the token it holds sits beside
nothing else the household runs (docs/decisions.md, "A VM of its own on
the Proxmox host").

The host itself is set up in the gateway's docs/08-proxmox.md: installing
it, its address, the VLAN-aware bridge and who may reach its web UI.
Everything here is done in that web UI, as for the other three VMs, whose
pages this one follows. Where a setting is theirs, the apps VM's
docs/01-proxmox.md gives the longer reason.

## 1. Create the VM

Debian 13 (trixie) is what the scripts are written for, and what the
estate runs on every host
([../../docs/decisions.md](../../docs/decisions.md) says why).

The gateway's `scripts/proxmox-vm.sh` creates the VM on the Proxmox host
with these settings and installs Debian on it (the gateway's
docs/08-proxmox.md, section 10). The web UI shows them under the VM's
**Hardware** and **Options**. The gateway's `make proxmox-vm` runs the
script from the Pi, then installs the VM as docs/02-install.md does, asking
first for what only the operator knows.

| Setting | Value | Why |
|---|---|---|
| Machine | `q35`, BIOS `OVMF (UEFI)`, with an EFI disk on `local-lvm` holding Secure Boot's keys | the other VMs', so the host has one kind of guest and one procedure |
| CPU | type `host`, 1 core | Renovate waits on GitHub and the registries far more than it computes, and runs a few minutes a week |
| Memory | 1.5 GiB (1536 MiB), *Ballooning Device* ticked, *Minimum memory* 512 MiB | lookups of the whole repository peaked at up to 732 MiB in Renovate's container, and Debian and Podman take some 300 MiB more. Idle, it needs a fraction of that, and the balloon gives the rest back when the host runs short. Section 2 |
| OS disk | Debian 13's cloud image, grown to 16 GiB, SCSI controller VirtIO SCSI single, Discard, IO thread and SSD emulation on, on `local-lvm` | Debian, Podman, the two pinned images and Renovate's cache, and for each weekly scan Trivy's databases. Discard hands their blocks back when the scan ends. Section 2 |
| Network | VirtIO on `vmbr0`, the LAN bridge, VLAN Tag `1`, *Firewall* ticked | as the other VMs: Proxmox filters it from outside once section 5 gives it rules, and an untagged port would join every VLAN the bridge carries |
| Options | Qemu Agent on. **Start at boot** yes, which the script sets once the first boot has passed its checks. **Use tablet for pointer** off, which the script sets | clean shutdowns from the host and the VM's address in the web UI. A VM that stays off misses its Monday. No USB pointer for the host to keep up while the VM idles (the estate's docs/decisions.md, The LAN VMs made by script) |

From the admin machine's checkout, in `gateway/`:

```bash
ssh root@<the Proxmox host> bash -s -- renovate 192.168.0.24 <you> --dns 192.168.0.2 < scripts/proxmox-vm.sh
```

`<you>` is your own account, the operator. The script gives it your SSH keys
and a password for sudo, and gives root a password that opens the VM's
console alone, the way back in should sudo or SSH ever fail (section 4).
It prints both once: keep them in your password manager. It also installs
`qemu-guest-agent`, `sudo`, `git`, `make` and `ca-certificates`, enough to
clone the repository and run `make setup`, whose first step installs the
rest, Podman included (docs/02-install.md, section 1).

The VM's fixed address is `VM_RENOVATE_HOST`, `192.168.0.24` in the
examples, outside the router's DHCP pool. The script sets it in the VM
itself, because section 5's firewall passes no DHCP. The gateway's `.env`
names the same address as
`VM_RENOVATE_HOST`, for its monitor, its dashboard's Updates group and its
firewall. Reserve it on the router too (the gateway's docs/05-router.md,
section 1), so that nothing else is given it. On Proxmox the virtio NIC is
`ens18`. That is `LAN_IF`.

`--dns` is the VM's resolver, the one the containers use, `DNS_SERVERS`: the
Pi's AdGuard at `192.168.0.2`, or the gateway's `DNS_VIP` with its failover
on. Proxmox's firewall around the VM admits DNS to those addresses and to no
other at home. `ip addr show ens18` lists the address without the `dynamic`
that marks a lease.

## 2. Memory and disk

What was measured, on a test host (docs/records.md): Renovate's lookups of
the whole repository peaked at up to 732 MiB in its container, and its image
takes 1.30 GB under Podman. A run that clones the repository, makes branches
and runs `tools/estate.py` after each move has not been measured, and may
need more (section 7, item 2). Read the first one's peak where it shows
whole: the VM's **Summary** in the web UI, its memory graph over the hour of
the run. Renovate runs in a cgroup of the account's own session, not the
unit's, so the unit's own count of its memory leaves the run out.

This VM's 1.5 GiB passes the host's 16 GB by more than the other guests'
maxima already did, and ballooning carries it (the gateway's
docs/08-proxmox.md, section 10, has the whole budget): it holds 512 MiB when
the host is short, and its run is at 04:47 on a Monday, when the household
is asleep and the other guests idle. The scan an hour later took 511 MiB at
most for one image.

The disk is 16 GiB for the weekly scan. Its databases peak at 3.5 GiB, and
it starts only with 4.5 GiB to spare under `HEALTH_DISK_PCT`, 85% by
default. Root is the disk after its first 128 MiB, which hold the EFI
partition, about 15.9 GiB of 16, so a scan may start with up to about
7.9 GiB already used, where the VM holds some 5 GB. Of 12 GiB, root would
leave about 4.8 GiB, too little to count on (docs/records.md and
docs/decisions.md). `make smoke` checks the room daily.

The disk is thin on `local-lvm`, like every guest's: what it takes from the
pool is what it writes. That is some 5 GB, and 3.5 GiB more while a scan
runs, which fstrim hands back when it ends.

## 3. Nothing to back up, and rebuilding the VM

Nothing here needs keeping (docs/decisions.md): the repository is on
GitHub, Renovate's cache is rebuilt by its next run, and the token is
re-issued in GitHub. The scan's record of what it has reported starts again
with the next scan, which reports nothing. `.env` holds the addresses and
the token. Keep it in your password manager as every host's is kept, and
never copy it off the VM anywhere else.

**After a lost VM**: create it again (section 1), install it with that
`.env` (docs/02-install.md) and start a run with `make run`. A token that
may have been on a disk that left the house is revoked in GitHub and made
again first.

## 4. The way back in

The VM firewall admits SSH from the Pi and from `ADMIN_SUBNET` only. If that
is wrong, `firewall.sh` reverts it after 120 seconds unless you typed `keep`.
If you did, the Proxmox console (the VM's Console tab) needs no network at
all:

```bash
nft delete table inet renovate      # netavark's rules, in the account's namespace, are untouched
```

Then correct `.env` and run `sudo ./scripts/firewall.sh` again.

If Proxmox's firewall shuts SSH out instead, the console still works. On the
host, the VM's **Firewall > Options > Firewall: No** lifts that layer at
once while `table inet renovate` stays in force. Then print and write the
file again, as section 5 says.

## 5. Proxmox's firewall around the VM

`table inet renovate` is written by root on this VM, so whoever takes root
here can rewrite it, and the account's namespace with it. Proxmox holds a
second firewall at the VM's network device, outside the VM.
`make proxmox-firewall` prints it from `.env`:

- **In**: SSH from the Pi and from `ADMIN_SUBNET`, and the admin range's
  ping. Nothing here answers the Pi's Traefik or its Uptime Kuma, so the Pi
  is let in for SSH alone.
- **Out**: `DNS_SERVERS` on 53, the Pi's 443 and its 3128 for Squid, and
  the public IPv4 internet, listed range by range. Every other address in
  the house, broadcast, multicast and all of IPv6 are dropped. The Pi's 443
  is the control `make smoke` opens beside its canary, the Pi's 80.
- **As itself**: only from `VM_RENOVATE_HOST` and the VM's own MAC, and no
  DHCP, since the address is fixed (section 1).

It is the other VMs' file with this VM's values, so the host's view of each
is the same. To install it, on the host's **Shell**, with `<vmid>` this VM's
ID:

```bash
nano /etc/pve/firewall/<vmid>.fw    # paste what make proxmox-firewall printed
```

Then tick **Firewall** on the VM's network device if it is not, and run
`sudo make smoke` on the VM: it fails while the VM can still open the Pi's
80, or a host of the LAN answers it over IPv6.
