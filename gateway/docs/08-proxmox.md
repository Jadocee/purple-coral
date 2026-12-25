# The Proxmox VE host

The Proxmox host runs the media, apps, personal and Renovate VMs as well as the
DMZ's hosts. Like the router (docs/05-router.md), it holds configuration this
repository cannot render or validate:

- its address and its default route.
- its resolver.
- the bridge that carries VLAN `${DMZ_VLAN_ID}`.
- who may reach its web UI.

This page sets each one, with the example values `.env.example`'s comments give.
The host is optional, and the Pi is whole without it. What the Pi leaves out
until the host is there, and how to add it later, are in §13. §14 cuts what
it draws, and can have it sleep through the night.

Only the installer runs on the machine's own screen and keyboard. Everything
after it is done over SSH from a machine in `${ADMIN_SUBNET}`, as `root`, the
host's one account. The scripts of §6 and §10 travel that way from the checkout,
and every other step is a command. The node's **Shell** in the web UI (the node,
then Shell) is the same root terminal in the browser, for before SSH holds your
key and should the key be lost. The web UI is needed for the first login and the
second factor alone (§4 and §7), and shows what each command set.

It is written against Proxmox VE 9.2, on Debian 13. Menu labels move between
releases, so each step says what it must achieve.

```mermaid
flowchart LR
  RTR["ER7206, ${ROUTER_IP}<br/>the default gateway"]
  PI["Pi, ${PI_LAN_IP}<br/>DNS, Traefik, WireGuard"]
  SW["the switch, or the ER7206's own LAN ports"]
  subgraph PVE["Proxmox host"]
    NIC["nic0"] --- BR["vmbr0, VLAN-aware<br/>the host's only address, ${PROXMOX_HOST}"]
    BR --- APPS["apps VM, ${VM_APPS_HOST}"]
    BR --- MEDIA["media VM, ${VM_MEDIA_HOST}"]
    BR --- PERSONAL["personal VM, ${VM_PERSONAL_HOST}"]
    BR --- RENOVATE["Renovate VM, ${VM_RENOVATE_HOST}"]
    BR ---|"tag ${DMZ_VLAN_ID}"| DMZ["DMZ VMs, ${DMZ_WEB_HOST} and ${DMZ_API_HOST}"]
  end
  RTR --- SW
  PI --- SW
  SW ---|"the LAN untagged,<br/>VLAN ${DMZ_VLAN_ID} tagged, PVID 1"| NIC
```

## The order, in short

Each step is a section below, and each ends in a state the next one needs.

1. Note every address the host and its guests take (§1). Each is a value in
   `.env` already.
2. Set the firmware, cable the port, keep the addresses out of the router's
   pool, and check and write the ISO (§2).
3. Install, at the machine's own screen (§3).
4. From a machine in `${ADMIN_SUBNET}`, log in at `https://${PROXMOX_HOST}:8006`
   (§4).
5. Set the time zone and the router's reservation (§5). The resolvers and
   the bridge's VLAN awareness come with step 6.
6. Set `PROXMOX_HOST` in the Pi's `.env`. From its `gateway/`,
   `ssh-copy-id root@${PROXMOX_HOST}`, then `make proxmox-host`. The gateway's
   setup asks for the address and offers both, as its last step. Upgrade and
   reboot (§6).
7. TOTP for `root@pam` (§7).
8. The firewall, which step 6 turns on from the Pi's `.env`: prove that the
   web UI and SSH answer `${ADMIN_SUBNET}` and the Pi alone (§8).
9. Notifications, which step 6 has already set from `.env`'s `ALERT_URL`
   (§9), and the disks' warnings, which step 6 has set as well (§15).
10. The LAN VMs, made and installed by `make proxmox-vm` from the Pi, which
    the gateway's setup offers after the host's own step (§10). The second
    HDD's pool comes first, by `--hdd` (§6), so the apps and personal VMs have
    their data disks on it. The DMZ's VMs are made from their own docs.
11. Verify (§11), then whole-VM backups (§12).
12. Optionally, the quiet hours, in which the host sleeps while its guests are
    idle (§14).

When a step does not go as written, [failure-modes.md](failure-modes.md#the-proxmox-host)
lists what each symptom means.

## 1. The address plan

Every address the host and its guests use is already a value in this
repository's `.env`.

| Variable | Example | Held by | How |
|---|---|---|---|
| `${ROUTER_IP}` | `192.168.0.1` | the ER7206 | the LAN's default gateway |
| `${PI_LAN_IP}` | `192.168.0.2` | the Pi | static. The LAN's resolver |
| `${PROXMOX_HOST}` | `192.168.0.10` | the Proxmox host, on `vmbr0` | static, set in the installer |
| `${VM_APPS_HOST}` | `192.168.0.21` | the apps VM | static in the guest, and reserved on the router (apps/docs/01-proxmox.md) |
| `${VM_MEDIA_HOST}` | `192.168.0.22` | the media VM | static in the guest, and reserved on the router (media/docs/01-proxmox.md) |
| `${VM_PERSONAL_HOST}` | `192.168.0.23` | the personal VM | static in the guest, and reserved on the router (personal/docs/01-proxmox.md) |
| `${VM_RENOVATE_HOST}` | `192.168.0.24` | the Renovate VM | static in the guest, and reserved on the router (renovate/docs/01-proxmox.md) |
| `${ADMIN_SUBNET}` | `192.168.0.224/28` | the machines you administer from | reserved into it (docs/05-router.md §1) |
| `${DMZ_SUBNET}` | `10.20.0.0/24` on VLAN `${DMZ_VLAN_ID}` | the DMZ's VMs | static, with `${DMZ_PI_IP}` as gateway (docs/05-router.md §4) |

Keep every one of these outside the router's DHCP pool. A pool of
`192.168.0.100` to `192.168.0.199` does that. Also reserve each server's
address to its MAC on the router: that records the address in the router's UI,
and stops it being handed to anything else. With DNS failover on,
`${STANDBY_LAN_IP}` and `${DNS_VIP}` join the plan (docs/07-standby.md).

A VM's address is set in the guest as well as reserved, never left to a lease.
Each VM's Proxmox firewall passes no DHCP, so a lease taken at install is never
renewed once that firewall is in force. Each VM's `make smoke` fails an address
held by lease. `scripts/proxmox-vm.sh` (§10) writes it into the guest's
`/etc/netplan/50-cloud-init.yaml` on the first boot, and cloud-init is off for
good after it. To move a VM, edit that file and run `sudo netplan apply` from
its Console. For the apps VM, the script hands cloud-init this:

```yaml
network:
  version: 2
  ethernets:
    lan:
      match:
        macaddress: 'bc:24:11:xx:xx:xx'
      set-name: ens18
      addresses: [192.168.0.21/24]
      routes:
        - to: default
          via: 192.168.0.1
      nameservers:
        addresses: [192.168.0.2]
      dhcp4: false
      dhcp6: false
      accept-ra: false
```

Its resolver is the same as the VM's own `DNS_SERVERS`: `${PI_LAN_IP}`, or
`${DNS_VIP}` with failover on, which the script takes as `--dns`.
systemd-resolved holds it, and `resolvectl dns ens18` shows it. Proxmox's
firewall around the VM admits DNS to those and to no other address at home.

## 2. Before installing

**The machine.** A desktop PC: an AMD Ryzen 5 2600 (six cores, twelve threads),
16 GB of DDR4 and a GTX 1070 Ti, which goes to the media VM. The Ryzen 5 2600
has no integrated graphics, so that card is also the only display the host has.
The firmware, the boot menu and the installer draw on it. Once the media VM
holds it, the host's own screen stays dark from the moment the kernel starts.
From then on the web UI, and SSH from `${ADMIN_SUBNET}`, are the host's console.
`scripts/proxmox-host.sh --gpu` sets this up (§6), and the media VM's
docs/01-proxmox.md §3 says how to get the screen back for one boot. Every guest
fits into the 16 GB as §10 sets out.

**The host's firmware (BIOS or UEFI setup).** The names below are AMD's on
AM4 boards. Where each sits, and its exact label, varies by maker:

- **SVM Mode on** (AMD-V): every VM needs it. Without it the kernel makes no
  `/dev/kvm`. `proxmox-host.sh --check` then fails, and `make proxmox-vm`
  stops before it asks anything (§6 and §10).
- **IOMMU: Enabled**, not Auto, which some boards read as off. Often under
  *AMD CBS > NBIO Common Options*. Passing the GTX 1070 Ti through needs it.
- **Above 4G Decoding on**, where offered: a passed-through card's memory is
  mapped there.
- **The card in the top full-length slot**, the one wired to the CPU, where it
  normally has an IOMMU group of its own, which `scripts/proxmox-host.sh
  --gpu` checks (§6).
- **Restore on AC Power Loss: Power On.** The host then comes back after a
  power cut by itself, and so does every VM set to start at boot.
- **Wake on LAN on, and ErP off**, for the quiet hours alone (§14). Wake on
  LAN is often *Power On By PCI-E* or *Resume By PCI-E Device*, under *APM
  Configuration*. ErP, or *Deep Sleep*, cuts the network port's power while
  the machine is off, so no magic packet reaches it, and on many boards it
  ignores the clock's wake alarm too.
- **Onboard Wi-Fi and Bluetooth off**, where the board has them, often among
  its onboard devices. The host reaches the LAN by its cable alone. Off here,
  the radios draw nothing and no kernel sees them. `scripts/proxmox-host.sh`
  keeps them off either way (§6).
- **UEFI boot, with CSM off.** The host then boots the way
  media/docs/01-proxmox.md §3 expects, on the card's UEFI firmware. Secure Boot
  may stay on: Proxmox VE's boot chain is signed.

**Cabling.** Connect the host's network port to a switch port, or an ER7206
LAN port, that carries:

- the LAN untagged.
- VLAN `${DMZ_VLAN_ID}` tagged.
- PVID 1.

docs/05-router.md §4 sets this out. Without VLAN `${DMZ_VLAN_ID}` the LAN
still works, but the DMZ's VMs have nowhere to go.

**The router.** `${PROXMOX_HOST}` must be outside the DHCP pool before the
installer takes it. The reservation can wait until the host's MAC is known (§5).

**Disks.** Disconnect both HDDs, or at least never select either. The one that
holds the media library goes to the media VM whole (media/docs/01-proxmox.md
§2). The other becomes the pool of the apps and personal VMs' data disks (§10).
The installer erases whatever disk it is pointed at.

**The ISO.** Download the current Proxmox VE ISO from
`https://www.proxmox.com/en/downloads`. Its SHA-256 is published beside it.
Work it out on the machine that downloaded it, and compare the two:

```bash
sha256sum proxmox-ve_9.*.iso                            # Linux
shasum -a 256 proxmox-ve_9.*.iso                        # macOS
Get-FileHash .\proxmox-ve_9.*.iso -Algorithm SHA256     # Windows, in PowerShell
```

A difference is a broken or altered download: fetch it again, never install
it. Then write it to a USB stick of at least 2 GB, which it erases whole:

- **balenaEtcher**, on any of the three.
- **Rufus**, on Windows: choose **DD Image** mode when it asks. Its ISO mode
  makes a stick that does not boot the installer.
- **`dd`**, on Linux. `lsblk` before and after plugging the stick in names
  it, `sdb` say. Write to the whole device, never a partition such as `sdb1`:

  ```bash
  sudo dd if=proxmox-ve_9.2-1.iso of=/dev/sdb bs=4M conv=fsync status=progress
  ```

## 3. The installer, on the machine's own screen

Boot the stick and choose **Install Proxmox VE (Graphical)**.

| Screen | Set | Why |
|---|---|---|
| Target Harddisk | the OS SSD. **Options**: `ext4` | the VMs' OS disks live here, thin on `local-lvm`. Why not ZFS is below the tables |
| Location and Time Zone | Country `Australia`, Time zone `${TZ}` (`Australia/Sydney`), Keyboard `U.S. English` | the country only narrows the list of time zones, since the installer leaves the host on Debian's CDN, `deb.debian.org`, rather than picking a mirror. The time zone stamps every log and backup |
| Administration Password and Email | a long password for `root`, kept in your password manager, and your own email address | `root@pam` is the web UI's first account. The address receives Proxmox's mail |
| Management Network Configuration | the table below | |
| Summary | tick *Automatically reboot after successful installation*, then *Install* | |

| Field | Value | Why |
|---|---|---|
| Management Interface | the port cabled in §2 | the bridge, and with it the host's address, is built on it |
| Pin network interface names | leave it ticked | the port is then `nic0`, tied to its MAC, so a BIOS update or another card cannot rename the port `vmbr0` is built on |
| Hostname (FQDN) | `pve.home.arpa` | below |
| IP Address (CIDR) | `${PROXMOX_HOST}/24`, `192.168.0.10/24` | the address that the gateway's `pve` route, Uptime Kuma and Homepage all name |
| Gateway | `${ROUTER_IP}`, `192.168.0.1` | **the router, never the Pi**. The Pi's forward chain drops LAN-to-LAN traffic, so a default route through the Pi is no route at all (docs/04-services.md) |
| DNS Server | `${PI_LAN_IP}`, `192.168.0.2`. `${DNS_VIP}` once failover is on | AdGuard, with a fallback added in §5 |

The installer pre-fills these fields from DHCP. Overwrite every one.

**The hostname is not `pve.${DOMAIN}`.** That name is the gateway's route: every
LAN client resolves it to `${PI_LAN_IP}`, Traefik's address, while the host
would resolve it to itself. One name for two machines works until someone types
`ssh pve.${DOMAIN}` and reaches the Pi. `home.arpa` is the zone RFC 8375
reserves for home networks, so nothing else uses it. The node's name, `pve`, is
what the web UI shows. Choose it now: renaming a node later means editing
several files by hand.

**Why `ext4`, not ZFS.** ZFS's mirror of two identical disks would survive a
dead one. But the installer gives ZFS's cache up to a tenth of the host's
memory, some 1.6 GiB of 16, which §10 has already given to the guests. With
32 GB, `zfs (RAID1)` on two disks is the better choice.

After the reboot, the console shows the address to open,
`https://192.168.0.10:8006/`. Nothing more is done at the machine.

**Whether the firmware's settings took**, over SSH or in the node's **Shell**
once §4 is done. The card's settings matter only for the media VM, but they are
cheapest to correct now, before any guest depends on the host:

```bash
ls /dev/kvm                             # present: SVM is on. Missing, every VM refuses to start
dmesg | grep -i -e 'AMD-Vi' -e iommu    # lines from AMD-Vi: the IOMMU is on
ls /sys/kernel/iommu_groups | wc -l     # above 0, for the same reason
lspci -nn | grep -i -e vga -e audio     # the card's address, 01:00.0 and its audio 01:00.1, say
for d in /sys/kernel/iommu_groups/*/devices/*; do
  g="${d%/devices/*}"; printf 'group %s  %s\n' "${g##*/}" "$(lspci -s "${d##*/}")"
done | sort -V                          # the card's functions alone in their group
```

A group that holds the card beside anything but its own functions cannot be
passed through: move the card to the slot wired to the CPU (§2).
`scripts/proxmox-host.sh --gpu` checks the same and refuses (§6).

## 4. First login, in the browser

From a machine in `${ADMIN_SUBNET}`, open `https://${PROXMOX_HOST}:8006`.

- **The certificate warning** is expected on this direct address: the host
  made its certificate for itself.
- **Log in** as `root`, realm **Linux PAM standard authentication**, with the
  installer's password.
- **The *No valid subscription* notice** is only information. A Community
  subscription removes it and funds the project.

**Through the gateway**, the same UI is at `https://pve.${DOMAIN}`:

- Authentik asks first, with its second factor, then Proxmox's own login, all
  under the gateway's certificate.
- It answers `${ADMIN_SUBNET}`, and over WireGuard `WG_ADMIN_SUBNET` alone
  (`chain-admin`). It needs the gateway installed.
- Large uploads, such as an ISO, go through the direct address, or by storage
  **local**'s **ISO Images > Download from URL**, which the host fetches
  itself. Traefik cuts off a request that takes more than an hour to arrive
  ([failure-modes.md](failure-modes.md#traefik-and-the-routes)).

## 5. The host's own settings

Over SSH, `ssh root@${PROXMOX_HOST}` with the installer's password until §6
puts your key there. The node's **System** pages show the same settings.

**Time.** `timedatectl set-timezone ${TZ}`. Chrony already keeps the clock.

**DNS.** `make proxmox-host` sets these from the Pi's `.env` before it fetches
anything (§6):

| Field | Value |
|---|---|
| Search domain | `home.arpa` |
| DNS server 1 | `${PI_LAN_IP}`, or `${DNS_VIP}` with failover on |
| DNS server 2 | `1.1.1.1` |
| DNS server 3 | empty |

A run of the script without the Pi's `.env` sets them with `--dns`, or by hand:

```bash
pvesh set /nodes/$(hostname)/dns --search home.arpa --dns1 ${PI_LAN_IP} --dns2 1.1.1.1
```

The second server breaks the rule docs/05-router.md §2 sets for the LAN. The
difference is the reason:

- **That rule is for DHCP clients.** They pick freely among the resolvers they
  are given, so a secondary takes about half their lookups past AdGuard.
- **This host asks in order.** Its Debian resolver moves to the second server
  only when the first does not answer, or answers with a server failure or a
  refusal. AdGuard answers a name it blocks with `0.0.0.0` or `::`, its
  default, not with a refusal.
- **So:** AdGuard answers everything while it is up. While the Pi is down, the
  hypervisor can still update and download.
- **It needs one name in `${DOMAIN}`**, `wake.${DOMAIN}`, and only for the
  quiet hours (§14). The public resolver would not know it, and while the Pi
  is down the host stays up.

If the router ever denies outbound DNS to everything but the Pi
(docs/05-router.md §2), the fallback goes with it, and nothing else changes.

**Hosts.** `/etc/hosts` holds `${PROXMOX_HOST} pve.home.arpa pve`, and
`getent ahostsv4 pve` prints `${PROXMOX_HOST}` first. If it prints `127.0.1.1`,
correct the file: the web UI's services look up the node's name there, and
`proxmox-host.sh --check` (§6) fails it.

**Network.** `vmbr0` must be VLAN-aware. `proxmox-host.sh` makes it so (§6),
as the web UI's **VLAN aware** tick does. Its stanza in
`/etc/network/interfaces` keeps the installer's address, gateway and port, and
gains the last two lines:

```text
auto vmbr0
iface vmbr0 inet static
	address 192.168.0.10/24
	gateway 192.168.0.1
	bridge-ports nic0
	bridge-stp off
	bridge-fd 0
	bridge-vlan-aware yes
	bridge-vids 2-4094
```

`ifreload -a` applies it, as **Apply Configuration** does, and the host keeps
its address throughout. The script refuses while the web UI holds network
changes not yet applied, and puts the file back if the reload fails. Keep the
host's own screen within reach all the same: a mistake in the file can take
the address away, and with it the session.

The VLAN-aware bridge carries VLAN `${DMZ_VLAN_ID}` to the DMZ's VMs. Each of
them takes VLAN Tag `${DMZ_VLAN_ID}` on its network device (docs/05-router.md
§4, step 6), and every other guest, VM or container, takes **VLAN Tag 1**.

On this bridge, no tag is not VLAN 1 alone. Proxmox then makes the guest's port
a member of every VLAN from 2 to 4094 as well. Root in the guest could then open
a sub-interface on VLAN `${DMZ_VLAN_ID}` and stand among the DMZ's hosts, where
the Pi never sees what it sends them. Proxmox's firewall does not stop it
either: of a tagged frame it checks the source MAC alone. Tag 1 leaves the port
in VLAN 1 alone, untagged, which changes nothing the guest sends or receives. It
belongs on this VLAN-aware bridge only. On one that is not, Proxmox puts the
guest on `vmbr0v1` over `nic0.1`, so its traffic leaves tagged, the replies
arrive untagged on `vmbr0`, and the guest reaches nothing. `proxmox-vm.sh`
makes no VM there (§10).

The host takes no address in VLAN `${DMZ_VLAN_ID}`, so there is no
`vmbr0.${DMZ_VLAN_ID}`. An address there would let the DMZ reach the host
without passing the Pi.

**The reservation.** Now reserve `${PROXMOX_HOST}` on the router, to the MAC
the router shows for that address. That is `vmbr0`'s MAC:
`ip -br link show vmbr0` prints it.

## 6. Packages and SSH

`scripts/proxmox-host.sh` sets up what the host itself needs, as no checkout
runs there. The Pi runs it, as its `.env` names the host and holds the
gateway's `ALERT_URL`. Put the key of your account on the Pi on the host
first: `ssh-copy-id root@${PROXMOX_HOST}`. Then, from the Pi's `gateway/`:

```bash
make proxmox-host
```

The gateway's setup does both as its last step, `proxmox`, which it offers on
a terminal while `PROXMOX_HOST` is set ([01-install.md](01-install.md)).
`make proxmox-host` sends the script to root over SSH, with `ALERT_URL` ahead of
it on the same stdin, so neither machine's process list shows the URL. The host
then sends its notifications where the gateway's alerts go (§9). Once the run
passes, your account's ssh takes the host's post-quantum host key and no other
([decisions.md](decisions.md#the-pis-account-takes-the-proxmox-hosts-post-quantum-host-key-alone-2026-12-24)):

- The key the run printed goes into `known_hosts` where it is missing, hashed
  as Debian's ssh hashes it.
- `~/.ssh/config.d/selfhost-proxmox.conf` names that key alone for the host,
  and the first line of `~/.ssh/config` includes the file.
- A fresh login on that key alone must pass, or the file is put back as it
  was.

The run then copies the host's own CA, the public half, from
`/etc/pve/pve-root-ca.pem` into `.env` as `PROXMOX_CA`. It does so only while
the web UI shows a certificate that CA signed for `${PROXMOX_HOST}`. From the
next `make reload`, Traefik takes no other's certificate as the host's
([decisions.md](decisions.md#traefik-holds-the-proxmox-host-to-its-own-ca-2026-12-25)).
A certificate of your own on the web UI is not that CA's. With one, leave
`PROXMOX_CA` empty, and Traefik takes any.

`make proxmox-host CHECK=1` compares alone, exiting 1 on any difference, and
notes whether your account is held. `ARGS` passes the script's options, as in
`make proxmox-host ARGS='--gpu auto'`. A run that needs the host restarted, as
`--gpu` does, says a restart is due. `make proxmox-host` then names the guests
running and asks on a terminal whether to restart the host now.
`PROXMOX_RESTART=yes` in its environment restarts it without asking, and `no`
passes over it. `make proxmox-host REBOOT=1` restarts the host at any time.
After a restart, it waits up to 15 minutes for the host to answer on a new
boot, then checks it as `CHECK=1` does. A restart by `ssh root@ reboot`
returns at once, and a check run then is cut off as the host shuts down.

Unless `ARGS` names its own, the run takes the host's resolvers and firewall
from `.env`:

- `--dns` the gateway's address, `${PI_LAN_IP}`, or `${DNS_VIP}` with failover
  on (§5).
- `--firewall ${ADMIN_SUBNET},${PI_LAN_IP}` (§8).
- Run over SSH from a LAN address outside `${ADMIN_SUBNET}`, it names that
  machine, which the firewall would refuse, and asks first on a terminal.
  Without one, it leaves the firewall as it is.

When ssh fails before the script runs, `make proxmox-host` says why: a host
that does not answer, one whose key your account refuses, or one that refuses
your key ([failure-modes.md](failure-modes.md#the-proxmox-host)). A machine
without the gateway's `.env` runs the script itself, with `bash -s -- --check`
to compare:

```bash
ssh root@${PROXMOX_HOST} bash -s < scripts/proxmox-host.sh
```

That run sends no `ALERT_URL`, so it keeps the target an earlier run wrote.
Each run changes only what differs. It:

1. Turns Proxmox's enterprise repositories off (`Enabled: no`), which refuse
   a host without a subscription, and its no-subscription repository on, as
   **Updates > Repositories** would.
2. Adds Debian's backports, pinned to OpenSSH alone, and installs OpenSSH 10.6
   or later from there, as `../tools/host-packages.sh` does on every other
   host ([../../docs/decisions.md](../../docs/decisions.md#openssh-from-debians-backports-pinned-to-it-alone-2026-12-07)).
3. Installs unattended-upgrades for Debian's security suite, its point
   releases and the backports' OpenSSH. Proxmox's repository is not among
   them. An upgrade of `pve-manager`, QEMU or the kernel stays the upgrade
   below, done by hand when the guests can stop. So does every reboot, which
   stops all of them.
4. Has the daily update job tell of pending updates, as §9 sets out, and
   with `ALERT_URL` sends every notification there.
5. Makes the post-quantum host key and writes the estate's SSH policy
   ([03-security.md](03-security.md#ssh-on-every-host)) as
   `/etc/ssh/sshd_config.d/00-selfhost.conf`, with `PermitRootLogin
   prohibit-password` rather than the other hosts' `no`, because root is the
   host's only account and the VMs' pages copy their firewall files with
   `ssh root@`. It writes the policy only while root's `authorized_keys`
   holds a key the policy takes beside the host's own, which Proxmox adds
   there for itself and which logs in from the host alone. It takes the
   policy back if `sshd -t` refuses it.
   Forwarding is left as Debian has it and no group is named.
6. Writes the estate's kernel settings, `../tools/kernel-hardening.conf`, as
   `/etc/sysctl.d/zz-selfhost-hardening.conf` and applies them at once, as
   every other host's baseline does
   ([03-security.md](03-security.md#the-kernel-on-every-host)). QEMU runs as
   root, so none of them stands in a guest's way.
7. With `--gpu <address>`, the card's address as `lspci` prints it (`01:00`
   for all of its functions), or `--gpu auto`, which takes the one display
   card of NVIDIA, Intel or AMD it finds, or of several the one the host
   does not boot on, and refuses to choose among more, hands the media VM's
   card to `vfio-pci` from the next boot: its IDs ahead of each host driver,
   vfio's modules and `iommu=pt` on the kernel's command line, with
   `initcall_blacklist=sysfb_init` beside it when the host boots on the
   card. It refuses, with nothing changed, while the IOMMU is off or another
   device shares the card's IOMMU group. A run without `--gpu` leaves a card
   handed over before as it is (media/docs/01-proxmox.md §3).
8. With `--firewall`, turns the host's firewall on (§8). With
   `--dns <address>`, sets the host's resolvers as §5 gives them, before
   anything else and through Proxmox's own API. It refuses, with nothing
   changed, anything but an IPv4 address other than the host's own. A run
   without either option leaves what it sets as it is.
9. Puts every core on the `schedutil` governor in place of Proxmox's
   `performance` (§14).
10. With `--quiet-hours <DOMAIN>`, has the host sleep through the quiet hours
    the Pi names (§14). A run without it leaves them as they are.
11. Keeps Wi-Fi and Bluetooth off. `/etc/modprobe.d/selfhost-radios.conf`
    refuses `cfg80211` and `bluetooth`, which every Wi-Fi and every Bluetooth
    driver in Proxmox's kernel needs, so none loads from the next boot, and
    rfkill blocks each radio at once. It refuses, with nothing changed, while
    Wi-Fi is up, as the host would lose that network. `--radios on` leaves
    them on, for a radio the host itself uses, and a run without `--radios`
    keeps the choice made before. A card or adapter passed through to a guest
    is the guest's kernel's to drive, so the guest keeps it.
12. With `--hdd /dev/disk/by-id/<disk>`, or `--hdd auto`, which takes the one
    disk that is blank, built in and in no VM's configuration, and refuses to
    choose among more, makes the second HDD an LVM thin pool across the whole
    disk, storage `hdd`, for the apps and personal VMs' data disks (§10). The
    volume group, the pool and the storage are each named `hdd`, and the pool
    is sized as Proxmox's **Disks > LVM-Thin > Create** sizes it, so a pool
    made there by that name is adopted, not made again. An empty partition
    table, as **Initialize Disk with GPT** leaves, counts as blank. It
    refuses, with nothing changed, a disk that holds a partition, a
    filesystem or any other signature. Run it once the media VM has its
    library disk, which `--hdd auto` then passes over. A run without `--hdd`
    leaves the pool as it is.
13. Watches the disks (§15): smartd with a file of its own, a short self-test
    daily and a long one monthly, `bsd-mailx` for its warnings where
    `/usr/bin/mail` is missing, and `selfhost-disks`, which tells hourly of a
    thin pool or a filesystem that is filling.
14. Makes `vmbr0` VLAN-aware where it is not (§5): `bridge-vlan-aware yes`
    and `bridge-vids 2-4094` in its stanza, then `ifreload -a`. It refuses,
    with nothing changed, while `/etc/network/interfaces.new` holds the web
    UI's changes not yet applied, or where no stanza names `vmbr0`. A reload
    that fails, or leaves the bridge as it was, puts the file back.

When apt cannot fetch a source, a run with OpenSSH or unattended-upgrades to
install stops before installing anything. It names each archive the host
could not look up and the resolvers it asked, which §5 sets. A run with
nothing to install reports the failure and goes on.

It ends by printing the host keys as a `known_hosts` file takes them.
`make proxmox-host` ends with a fresh login of its own. After a run by hand,
log in afresh from another terminal before closing this one, as a reload
spares the session it runs in. The machine's console and the web UI's
**Shell** stay the way in if the key is lost. `tests/proxmox-host.sh` runs the
script in a container dressed as a fresh Proxmox VE 9 host, and
`make proxmox-host` there as an account of the Pi's (records.md).

`--check` fails a host without `/dev/kvm`, which can start no VM. It names the
firmware's setting that is off (§2), and a run ends by saying the same. It
fails `vmbr0` not VLAN-aware, now or in `/etc/network/interfaces`, as each LAN
VM's VLAN tag 1 then cuts it off (§5).
`--check` also notes, without failing, the upgrades that wait and a kernel
installed but not yet booted. With a card handed over, it fails one whose
functions are not yet `vfio-pci`'s, or a kernel started without the options
`--gpu` wrote, until the host restarts. With the radios off,
it fails one that rfkill does not block. It fails a thin pool, `local-lvm` on
the SSD or `hdd`, that is missing, or 90% full of data or of metadata, as a
full pool fails every write of every guest disk on it, and notes one whose
guests' disks add up to more than it holds. It notes a host without storage
`hdd`. It fails smartd stopped or not on its file, `/usr/bin/mail` missing,
root's mail kept from the notifications, `selfhost-disks` off or past a limit
and a disk whose own health check fails, and notes one asleep (§15).

Then upgrade, as **Updates > Upgrade** would. `-t` gives the upgrade a
terminal, for a question about a changed configuration file:

```bash
ssh -t root@${PROXMOX_HOST} 'apt-get update && apt-get dist-upgrade'
```

`dist-upgrade`, never `upgrade`, which holds back a package a new release of
Proxmox depends on. If it installed a new kernel, `--check` notes it: reboot,
`ssh root@${PROXMOX_HOST} reboot`.

**Optional: cache downloads through the Pi.** Set **Datacenter > Options >
HTTP proxy** to `http://${PI_LAN_IP}:3128`. The host's downloads then go
through the gateway's Squid, which caches Debian's and Proxmox's packages
(docs/02-networking.md). The cost: while the Pi is down, the host downloads
nothing.

## 7. Accounts and the second factor

**Datacenter > Permissions > Two Factor > Add > TOTP** for `root@pam`. Scan
the code with your authenticator app. Then **Add > Recovery Keys** as well,
and store them with the password.

- The web UI then asks for the code at every login, on the direct address and
  on `pve.${DOMAIN}` alike.
- TOTP rather than WebAuthn, because WebAuthn binds to one origin and this UI
  has two.
- The machine's own console and SSH still use the Linux password and keys,
  untouched by the second factor.

`make proxmox-host CHECK=1` (§6) notes, without failing, a `root@pam` that
lacks a second factor or recovery keys.

**Optional: an account of your own for day-to-day work.**

1. Make it, in realm *Proxmox VE authentication server*, with the role
   `Administrator` on `/`. `pveum passwd` asks for the password, so the
   session needs `ssh -t`:

   ```bash
   pveum user add <you>@pve
   pveum passwd <you>@pve
   pveum acl modify / --users <you>@pve --roles Administrator
   ```

2. Give it a TOTP of its own, as above.

`root@pam` then stays for the console and for recovery.

## 8. The firewall: the web UI and SSH for the admin range and the Pi only

The gateway's `chain-admin` restricts the route `pve.${DOMAIN}`. A LAN device
connecting to `${PROXMOX_HOST}:8006` directly, though, is switched traffic the
Pi never sees (docs/06-segments.md §2.1), and only this host can refuse it.

Proxmox's firewall admits the web UI (8006), SSH (22) and the consoles from
its `management` set. It also adds the whole local network to that set,
unless an alias named `local_network` says otherwise. So:

1. **Prepare.** Work from a machine in `${ADMIN_SUBNET}`. Keep the host's own
   screen and keyboard within reach until step 3 passes.
2. **Turn it on.** `make proxmox-host` does, from the Pi's `.env` (§6). From
   a machine without that `.env`, in the checkout's `gateway/`:

   ```bash
   ssh root@${PROXMOX_HOST} bash -s -- --firewall ${ADMIN_SUBNET},${PI_LAN_IP} < scripts/proxmox-host.sh
   ```

   Either writes `/etc/pve/firewall/cluster.fw`, keeping whatever else the file
   holds, and `pve-firewall` applies it within 10 seconds:
   - **The alias** `local_network` is `${PROXMOX_HOST}/32`, the host alone.
     This replaces the LAN-wide value Proxmox computes, as its documentation
     recommends for a single host on a public network, which is what a LAN
     shared with the household's devices is to this host.
   - **The set** `management` holds the two entries. `${PI_LAN_IP}` is the
     address as which Traefik, Uptime Kuma and the admin dashboard's status
     arrive, and with them every request through `pve.${DOMAIN}`. A WireGuard
     peer is dropped on the Pi before it reaches the host
     (docs/02-networking.md).
   - **The firewall** is on, its input policy DROP, set back where the file
     says ACCEPT. The node's own Firewall option is Yes unless
     `/etc/pve/local/host.fw` turns it off, which the script names. The VMs are unaffected: each VM's
     firewall is a separate switch, off until its guest asks for one. Each VM
     asks once it runs: its `make proxmox-firewall` prints the file
     (docs/01-proxmox.md §6 in media/, apps/ and personal/, §5 in renovate/).

   It refuses, with nothing changed, an entry that holds the host's own
   address, which makes it the LAN, and a session that comes from an address
   neither entry holds, as the firewall would refuse your next login. A later
   run without `--firewall` leaves the firewall as it is. `--check` notes a
   firewall that is off and fails one on whose alias is missing or wider than
   the host, and `--check --firewall` compares it to the entries.
   **Datacenter > Firewall** shows the alias, the set and the option.

   Either also names each guest whose port on `vmbr0` has no VLAN tag. On a
   VLAN-aware bridge such a port carries every VLAN, the DMZ's among them, so
   root in that guest reaches the DMZ past the Pi. A guest that belongs on the
   LAN takes tag 1.
3. **Prove it:**
   - over SSH, `pve-firewall localnet` reports `local_network` as user
     defined.
   - the UI keeps working from the admin machine, and so does
     `https://pve.${DOMAIN}`.
   - a new SSH login from the admin machine succeeds.
   - Uptime Kuma's *Proxmox VE* monitor stays up.
   - from a phone on the household Wi-Fi, outside `${ADMIN_SUBNET}`,
     `https://${PROXMOX_HOST}:8006` no longer loads.

If the UI or SSH stops answering you, recover at the host's own console:
`pve-firewall stop`, correct the alias or the set, then `pve-firewall start`.
Once the media VM holds the GTX 1070 Ti, that screen is dark from the moment the
kernel starts (§2). A mistake made then, at a re-check after an upgrade (§11)
say, has no console. Bring the screen back for one boot with the media VM's GRUB
edit (media/docs/01-proxmox.md §3), and correct the firewall there.

## 9. Notifications

Proxmox reports failed backups, available updates and the system's own mail,
the disk monitors' included (§15), through its notification system. By default
that is mail to the installer's address, which a home connection usually
cannot deliver.

**Pending updates.** The daily update job, `pveupdate`, tells of new pending
updates only from a host with a subscription unless `datacenter.cfg` says
otherwise. `scripts/proxmox-host.sh` sets `notify: package-updates=always`
there, so this host tells of each new update once, Proxmox's own among them,
and `--check` fails while it is not set.

**Where they go.** Given the gateway's `ALERT_URL` (§6), the script adds a
webhook target, `selfhost-alert`, that posts each notification there as plain
text with its title in a `Title` header, as the gateway's alerts are sent. The
URL's host stays in the target. Its path, the topic or token, is a secret,
which Proxmox keeps in `/etc/pve/priv/notifications.cfg` where root alone reads
it. A matcher with no rules, `selfhost-alert-every`, sends every notification
to the target, beside `default-matcher`, which the script leaves alone. Proxmox
then sends a test notification. A run without the URL keeps a target written
before, and a run with a new one replaces the secret.

**Datacenter > Notifications** shows both. Change them through the script, as
its next run given the URL puts back what it writes. To send a test again:
`pvesh create /cluster/notifications/targets/selfhost-alert/test`.

## 10. Then the guests

**Capacity.** What each LAN VM is given, as its own docs/01-proxmox.md §1 sets
it for this host's 16 GB. The DMZ's VMs are sized by what they run, which
nothing here decides: add theirs.

| Guest | Cores | Memory, and its ballooning minimum | Disk on `local-lvm` | Data disk on `hdd` |
|---|---|---|---|---|
| media VM | 4 | 6 GiB, all of it pinned by the passed-through card (its §3), so no minimum | 64 GiB. Its library is a disk of its own (its §2) | none |
| apps VM | 2 | 2 GiB, minimum 1 GiB. 3 GiB, minimum 2 GiB, with its `convert` profile. 2 GiB more of each with its `omada` profile | 32 GiB | 64 GiB, for its images and archives |
| personal VM | 2 | 3 GiB, minimum 2 GiB | 32 GiB | 64 GiB, for its images and archives |
| Renovate VM | 1 | 1.5 GiB, minimum 512 MiB, reckoned rather than measured (renovate/docs/gaps.md, item 2) | 16 GiB, for its weekly scan of the estate's images | none |
| **The four LAN VMs** | **9** | **12.5 GiB, minimum 9.5 GiB. 13.5 GiB, minimum 10.5 GiB, with `convert`. 2 GiB more of each with `omada`** | **144 GiB** | **128 GiB** |

Proxmox itself needs about 2 GiB, the minimum it states for itself, and `ext4`
(§3) adds no ZFS cache to that. So Proxmox and the four LAN VMs take 14.5 GiB at
most (15.5 with `convert`) and 11.5 GiB at least (12.5). That leaves the DMZ's
VMs about 1 GiB each only while the balloons have been drawn down, and less
while every LAN VM is at its most. The Omada controller's 2 GiB more of each
leaves the DMZ's VMs 2.5 GiB in all at best, and 1.5 GiB with `convert` as well:
with both profiles on, keep the DMZ's VMs small or give the host more memory.
The maxima add up to more than the host has, and that is the design:

- **Ballooning.** A VM with *Ballooning Device* ticked and a *Minimum
  memory* below its *Memory* starts with its most. When the host's memory
  use passes 80% (the default), Proxmox's status daemon, `pvestatd`, takes
  memory back from such guests, never below each one's minimum, and returns
  it as use falls.
- **KSM.** Proxmox merges the guests' identical pages, all running the same
  Debian, once free memory falls under a fifth, or the guests' memory comes
  within a fifth of the host's.
- **The media VM takes part in neither.** A passed-through card reads and writes
  the guest's memory directly, so every page of it is pinned: its 6 GiB is taken
  whole when it starts and never handed back. That is why it is held to 6 GiB,
  the least the media stack runs well in: the Tdarr and IPTV profiles need more
  (media/docs/01-proxmox.md §1).

Cores may add up past the host's twelve threads, since an idle guest leaves its
share. Disk may not. Every OS disk is thin on `local-lvm`, so the disks may add
up past the pool. The only warning is LVM's, in the log of the task that made
the disk, and a full pool fails every guest's writes at once. Before creating
the apps VM, the personal VM or the Renovate VM, run in the Shell:

```bash
free -g    # total: 15 here, the 16 GB less what the firmware and kernel keep. Every guest's minimum in the table, the new one's included, and 2 GiB more must fit in it
lvs        # pve/data, the thin pool: LSize holds every guest's disk, and Data% is how full it is now
```

Judge memory by the table, not by `free`'s *available*: a guest's memory is
taken as it is touched, so a VM that has run only briefly looks small. On the
250 GB SSD the installer's defaults leave the pool about 137 GiB, worked out
from those defaults and not seen on this host. The four LAN VMs' 144 GiB then
pass the pool by some 7 GiB before the DMZ's are counted. Their disks rest on
thin provisioning alone, which holds while what every guest writes fits the
pool. The Renovate VM writes some 5 GB of its 16 GiB, and 3.5 GiB more while
its weekly scan runs, which fstrim hands back when the scan ends
(renovate/docs/01-proxmox.md §2).

**The second HDD's pool.** The SSD keeps what is read and written often: each
VM's system, the media VM's databases and the apps and personal VMs'
`CONFIG_ROOT`, whose databases want its latency. The apps and personal VMs'
images and containers, some 10 GB and 5 GB of them, and their nightly archives
go on a data disk instead, a thin volume of storage `hdd`, which
`proxmox-host.sh --hdd` makes across the second HDD (§6). In the VM, its
setup's `storage` step formats the disk, mounts it at the stack account's home
and at `BACKUP_DEST`'s parent directory, each with `nofail`, and moves what
each held there onto it (`../tools/data-disk.sh`). The archives then outlive
the SSD, the disk they would otherwise share with what they protect. The data
disks are marked `backup=0`: the images come back with a pull, and the
archives have their own copy off the host (§12).

`proxmox-vm.sh` gives a new apps or personal VM a data disk of 64 GiB wherever
the host has storage `hdd`. A VM made before the pool gets one by hand, and
its storage step then moves the images and archives onto it. The step stops
the stack account's processes while its home moves, so the stack is down for
as long as the copy takes:

```bash
qm set <vmid> --scsi1 hdd:64,backup=0,iothread=1,discard=on   # on the host
sudo make storage                                             # then in the VM
```

A data disk that fills is grown on the host. The same step then grows its
`podman` partition, the last on the disk, and the filesystem on it into the
room, while mounted and with the stack up. `make reload` runs the step too, and
`make smoke` notes the room until it has:

```bash
qm resize <vmid> scsi1 +32G   # on the host
sudo make storage             # then in the VM
```

**The cheapest fix is memory.** 32 GB of DDR4 is the least costly change to the
whole system: two 16 GB modules, or two more 8 GB ones where the board has free
slots. It gives the media VM back the 8 GiB its Tdarr and IPTV profiles want,
gives the personal VM 4 GiB and leaves room for ZFS's mirror (§3).

**Making and installing the LAN VMs from the Pi.** Once `make proxmox-host`
passes (§6), from the Pi's `gateway/`:

```bash
make proxmox-vm                     # each VM not installed yet
make proxmox-vm VM='apps personal'  # these alone, made before or not
```

The gateway's setup offers the first as its `vms` step, after the host's own
(docs/01-install.md). Each runs `scripts/vm-install.sh`, which:

1. Surveys the host by `proxmox-vm.sh --survey`, below: whether it can start a
   VM and whether `vmbr0` carries one, the VMs it holds and which are builds
   that did not finish, its display cards and their drivers, its whole disks
   with what each holds and its storage `hdd`. A host that can start no VM, or
   has no `vmbr0`, stops the run here, before any question. So does another run
   already under way on this Pi, the setup's `vms` step among them.
2. Asks for everything before it changes anything: the VMs, the operator's
   account on them and each VM's address, §1's plan by default. A VM whose build
   did not finish is offered afresh, removed first. A VM on the host and in
   `.env` is offered again while its install has not finished: the host holds no
   firewall file the Pi wrote for it, or its guest agent tells that its smoke
   test's timer is not yet enabled. So is one installed whose last run from here
   left something or was cut short, with a line for each thing left: the run
   marks each VM it takes, `.vm-left-<vm>` beside `.env`, until all of it is in
   place. With its firewall file there, one that is off, or whose agent does not
   answer, is offered for that mark alone, and is otherwise named and left to
   `make proxmox-vm VM=<vm>`. Each VM taken that is off is then started, as the
   media VM is after each restart of its host until step 10 has proved its card.
   One that does not start, or whose agent does not answer within five minutes,
   is left out, and the others go on. With the personal VM chosen, and no
   `BACKUP_AGE_RECIPIENT` in this `.env` or that VM's, `make age-key`'s question
   comes first ([01-install.md](01-install.md#the-backups-key-pair)), after the
   `packages` step on a Pi with no `age-keygen` yet, and without an answer that
   VM is left out. One here that `make validate` refuses is asked about
   whichever VM is chosen, and stops the run if it stays. Then the media VM's
   card and library disk, and a disk for storage `hdd` where the host has none
   and the apps or personal VM is to be made. Each disk offered shows what it
   holds. The library takes a blank disk or one with a filesystem labelled
   `media`, and storage `hdd` a blank disk or one with an empty partition table.
   A disk that holds anything else is taken only once the operator types `wipe`,
   and Enter chooses again. Then Mullvad's account number, SearXNG's contact for
   the apps VM, the Renovate VM's GitHub token and, with `omada` in
   `APPS_PROFILES`, the Omada devices.
   The number and the token are not shown as they are typed, and are kept
   nowhere on the Pi. For a media VM made before whose `.env` holds Mullvad's
   key, and a Renovate VM made before whose `.env` holds a well-formed token, as
   the guest agent finds them, it asks instead whether the account or the token
   has changed, no by default, and asks for the new one only then. Enter there
   keeps what the VM holds. Then the operator's password on each VM made before,
   and on the media VM where its dashboard is to link one taken. Last, where
   this Pi's own sudo wants a password, it asks for that, and keeps the login
   fresh until the run ends.

   Where storage `hdd` holds the data disk of an apps or personal VM now gone,
   as a lost SSD leaves each, it asks whether the VM of that name takes it, no
   by default. The disk goes with its VM's ID and the archives on it, which that
   VM's `make restore` reads (§12). A disk made before each carried its VM's
   name is offered to both in turn.

   It says the plan back, and asks to go ahead. New addresses have the Pi's own
   firewall ask for `y` and `keep` once the VMs are made, which the plan says.
   The run ends with its SSH session, so outside tmux or screen it says how to
   run it in tmux.
3. Removes each build that did not finish by `proxmox-vm.sh --remove`, and
   wipes each disk chosen for wiping by `proxmox-vm.sh --wipe`, below. Then,
   in one run of `make proxmox-host` (§6), makes `vmbr0` VLAN-aware where it
   is not and storage `hdd` on the disk chosen. Then hands a card still on its
   own driver to `vfio-pci`, restarting the host for it, unless the media VM
   has stopped already. `vmbr0` still not VLAN-aware stops every build, as
   each VM would reach nothing. Storage `hdd` chosen but not made stops the
   apps and personal VMs, rather than make them without their data disks.
4. Makes each VM the host does not hold by `proxmox-vm.sh`, below. A VM the
   host holds already is taken as it is. A first boot that finds the LAN out
   of reach, the build's exit 3, stops each build after it, as each would
   meet the same fault.
5. Holds this account's ssh to each VM's post-quantum host key, as
   `make proxmox-host` holds it to the host's. It takes the key from the
   build, or from the guest agent for a VM made before.
6. Sets each VM's address in `.env`, with the Renovate VM's keys
   (renovate/docs/02-install.md §5) and the media VM's Dozzle agent where
   `MEDIA_PROFILES` has `logs`. For a media VM it made without an NVIDIA card,
   it takes `ollama` out of `MEDIA_PROFILES`, which that VM is then given
   (media/docs/01-proxmox.md §3). Then `make reload`, so the Pi routes and
   answers the VMs before they install.
7. Clones the repository into each VM's `/opt/selfhost`, its directory and
   `tools/` alone, on the Pi's branch. A checkout behind the Pi's is
   fast-forwarded to its revision, so a fix pulled on the Pi reaches a VM made
   before. One ahead of the Pi's, or one git cannot fast-forward, is left as it
   is, and the run names both revisions. Then pipes `make vm-env` into its
   `make env-import`, and writes the operator's values into its `.env`.
8. Runs its `make setup` over SSH. For a media VM whose Mullvad account has
   changed, it runs `./scripts/mullvad.sh --replace` first, which registers a
   new key on that account and removes the old key's device where the account
   lists it. It answers sudo with the build's password, on a prompt of its
   own, and Mullvad's question with the number. The terminal shows a line in
   that prompt's place. It answers the firewall's `keep` and the question after
   it only once a fresh login passes. sudo refusing the password leaves it to
   the operator to type, at a prompt that names the account and the VM. A step
   that fails stops the VM there, but for a `stack` step with only some services
   not up, and for the late steps its services run without, such as the media
   VM's `sso`. Its setup goes on past those, and so does this run
   ([../../docs/decisions.md](../../docs/decisions.md#one-service-that-cannot-start-costs-itself-alone-2026-12-25)).
9. Writes Proxmox's firewall around it to `/etc/pve/firewall/<vmid>.fw`,
   printed on the Pi by the VM directory's own `proxmox-firewall.sh`, never by
   the VM (decisions.md). It keeps the file once a fresh login passes through
   it, and puts back what was there otherwise, a run that ends before that login
   among them. With that, the VM is installed.
10. For the media VM with its card, runs `make transcode`, and sets **Start at
    boot** once it passes. One with no card has nothing to prove, so **Start at
    boot** is set at once. Then, for each VM, runs its `make smoke`.

A media VM made before and not taken in the run is given the apps and personal
VMs just installed, for its dashboard to link, and reloaded. One whose own setup
has not finished is left to that, which gives it the same, and so is one that is
off, with a line at the end. Once every VM taken is installed, the Pi's
`make smoke` runs. With the Renovate VM installed, the dashboard's summary of
the pins runs first, a few minutes, since its last run asked the VM before it
held the Pi's key. Then, whether or not a VM stopped, Uptime Kuma asks again
each of the VMs' monitors that is not up, within a minute, and the run says how
many are up and which are not.

However the run went, it ends with a line for each VM taken. One installed has
its address and MAC, for the router's reservation, the one step of its install
left by hand (docs/05-router.md §1), and where its first run is described. One
that stopped has the step it stopped at, the command that goes on and, where its
own scripts name one, how to reach it to run that. Under either is each thing
that failed without stopping the VM, a line each with what tries it again: a
late step of its setup, `make transcode` and **Start at boot**, or its smoke
test. The passwords each build showed come after. The run exits 1 where a VM
taken is not installed. It exits 3 where each one is, and something is left for
one of them, a VM was left out, as the personal VM is for want of a recipient,
or the Pi's own `make smoke` failed, as it does until what 01-install.md's
Post-install leaves to you is done. The setup's `vms` step then passes, and the
setup ends pointing back at those lines. A later `make proxmox-vm` runs the Pi's
smoke test again only after a VM it takes, so once what failed it is put right,
`sudo make smoke` on the Pi is what proves it. A step that fails stops its VM
alone, but for those step 3 and step 4 name. A reload of this Pi's that failed
stops each, and the next run repeats it. `make proxmox-vm VM=<vm>` takes each
step again, every one safe to repeat, and asks for the operator's password on a
VM made before. `tests/vm-install.sh` runs it against a stand-in host and four
stand-in VMs (records.md).

Ctrl-C ends the whole run, whatever it is at, and so does a session that drops,
such as the SSH login `make proxmox-vm` was typed in. The same lines then say
where each VM stands, the passwords of each build after them, and the next
`make proxmox-vm` offers each VM taken again. A clone or a checkout cut off
leaves nothing at work on the VM. Inside a VM's own setup it reaches that setup
as well, which its `make proxmox-vm VM=<vm>` takes again from the start. A
command there that goes on past it is answered no more, and after 15 seconds its
session is closed, which ends it.

**Making a LAN VM.** `scripts/proxmox-vm.sh` makes each of the four LAN VMs
from nothing, and `make proxmox-vm` runs it for each VM it makes. Like
`proxmox-host.sh` (§6) it travels over SSH from the admin machine's checkout
and runs on the host as root. By hand, from the checkout's `gateway/`, for the
apps VM:

```bash
ssh root@${PROXMOX_HOST} bash -s -- apps ${VM_APPS_HOST} <you> --dns ${PI_LAN_IP} < scripts/proxmox-vm.sh
```

The first argument names the VM, `media`, `apps`, `personal` or `renovate`,
and so its size in the table above. The second is its address from §1, with
a prefix such as `/24` or without one. Without one, the VM takes the prefix
of `vmbr0`'s own address on the network that holds the VM's, or of the
kernel's route there. A `/31` or `/32` on `vmbr0` holds no LAN, so it is
passed over. The third is the operator's account, any name but `root` and
`debian`. The options:

- `--dns <ip>` is the VM's `DNS_SERVERS`: `${PI_LAN_IP}`, or `${DNS_VIP}` with
  failover on. Without it, the host's own first resolver.
- `--gateway <ip>` is its default route, the host's own by default.
- `--key '<public key>'`, once per key, gives the operator's SSH keys. Without
  it, root's `authorized_keys` on the host less the host's own keys. RSA keys
  under 3072 bits are refused.
- `--vmid <n>` and `--storage <id>` set what is otherwise the next free ID and
  `local-lvm`.
- `--convert` gives the apps VM its `convert` profile's memory, and `--omada`
  its `omada` profile's.
- `--gpu <address>` gives the media VM the card `proxmox-host.sh --gpu` handed
  to `vfio-pci` (§6), and `--gpu auto` the one display card `vfio-pci` holds.
  It refuses the card while any of its functions is not yet `vfio-pci`'s, or
  while another VM has it.
- `--data-disk /dev/disk/by-id/<disk>` gives the media VM its library disk,
  whole, by a name that stays the same from boot to boot. It refuses a
  partition, a disk the host has mounted, holds open or takes up at boot as
  an LVM, ZFS, RAID or swap member, and a disk another VM has. Given a name
  no disk has, it lists the host's whole disks by their names there, with
  each one's size and model, and marks those the host holds itself.
- `--hdd <GiB>` sizes the apps or personal VM's data disk on storage `hdd`,
  64 GiB by default wherever the host has the storage, and `--hdd 0` gives
  none. It refuses a size where the host has no storage `hdd`, and a new
  disk where the storage still holds one an earlier VM of the same ID left.
  `--hdd keep`, with that ID as `--vmid`, attaches the kept disk as it is,
  the archives on it, to a VM made again without a dump (§12).
- `--survey`, alone, prints what `make proxmox-vm` asks about and changes
  nothing: whether the host can start a VM, whether `vmbr0` is VLAN-aware and
  whether the host has storage `hdd`, each VM's ID, name, state and MAC and
  whether its build did not finish, each display card's maker, driver and
  boot flag and each whole disk with what holds it. For a disk nothing holds,
  it adds what the disk holds: nothing, an empty partition table, a
  filesystem labelled `media`, or anything else, named. Last, each data disk
  on storage `hdd` whose VM is gone, with the VM it was made for and its size.
- `--wipe /dev/disk/by-id/<disk>`, alone, erases every signature on a whole
  disk neither the host nor a VM holds, its partitions' first and then its
  own, so that storage `hdd` or the media VM's setup takes it as blank. It
  refuses a disk the host has mounted or holds open, one a VM's or a
  container's settings name, by any of its names or by a partition, and one the
  device mapper or a RAID holds. What it erases is beyond saving,
  so `make proxmox-vm` runs it only once the operator types `wipe`.
- `--remove <vmid>`, alone, removes a VM whose build did not finish, with its
  snippets. Such a VM's cloud-init settings still name the script's snippets,
  which the build clears once the first boot has passed and the VM's passwords
  are shown. It refuses any other VM.
  It also refuses one holding a volume on storage `hdd`, which `qm destroy`
  would free with it
  ([decisions.md](decisions.md#only-a-vm-whose-build-did-not-finish-is-removed-2026-12-24)).

A VM that exists already is not made again over. `qm destroy <vmid> --purge`
deletes every disk its settings name, the data disk on storage `hdd` with the
archives on it too. So take that disk's line, `scsi1`, out of
`/etc/pve/qemu-server/<vmid>.conf` first, then destroy the VM and make it again
with `--vmid <vmid> --hdd keep`.

It:

1. Refuses a host without `/dev/kvm`, which can start no VM, naming the
   firmware's setting (§2), and one whose `vmbr0` is not VLAN-aware, where the
   VM would reach nothing (§5). Refuses a name Proxmox already holds and an
   address that answers ping, so that a second run never makes a second VM.
2. Downloads Debian 13's generic cloud image, pinned by URL and checked by its
   SHA-512, into `/var/lib/vz/import`, and removes one it pinned before. It
   gives storage `local` the snippets content type if it lacks it.
3. Creates the VM with its own docs/01-proxmox.md §1 settings: that image as
   its OS disk, grown to its size, an EFI disk with Microsoft's keys enrolled,
   so that Secure Boot is on as the wizard would set it, and a cloud-init
   drive. With `--gpu` the EFI disk holds no keys, and Secure Boot is off, as
   it would refuse NVIDIA's driver until its key was enrolled at the VM's
   console by hand (media/docs/decisions.md).
4. Writes cloud-init's files as snippets: the address (§1), the host's name and
   time zone, the operator in group `sudo` with the keys, a random password
   for the operator and another for root, no password logins over SSH, an
   upgrade of everything with OpenSSH from trixie-backports, pinned as
   `../tools/host-packages.sh` pins it, and what `make setup` needs to start:
   `qemu-guest-agent`, `sudo`, `git`, `make` and `ca-certificates`. With
   `--gpu`, the first boot also keeps `nouveau` off the card from the next.
   Where the guest agent did not install, a probe then writes to the
   console what the VM reached: its address, its gateway's and resolver's
   answers to ARP, the resolver's answer for Debian's mirror, and a
   connection to the mirror, or to apt's proxy where it has one.
5. Starts the VM and waits up to 20 minutes for that first boot, reading
   cloud-init's status through the guest agent. The VM has a serial port for
   this boot alone, which Debian's cloud image writes its console to, and the
   host copies it to `/var/log/estate-<vm>-first-boot.log`. A VM that does
   not start at all is removed with its snippets, as nothing is on it yet.
6. Checks the guest through the agent: the operator in `sudo`, each package
   installed, OpenSSH at 10.6 or later, and the address and route on `ens18`.
   Then prints the VM's host keys as `known_hosts` takes them and two
   passwords: the operator's, which sudo asks for, and root's, which opens the
   VM's Console alone, the way back in should sudo or SSH ever fail. They are
   shown this once, though `make proxmox-vm` shows them again as it ends, so
   keep both in the password manager. Up to here the VM is a build that did not
   finish, so one whose run was cut off sooner is made afresh, never left with
   passwords nobody saw.
7. Turns cloud-init off for good, shuts the VM down, removes the cloud-init
   drive, the serial port, the snippets and the console's copy, sets
   **Start at boot**, attaches the media VM's
   library disk, or the apps or personal VM's data disk, as `scsi1` and the
   media VM's card as `hostpci0`, and starts the VM
   again. Should it not start with the card, Debian is made all the same,
   and the script names the host's log that says why and the command that
   starts the VM without it.
8. Waits up to 5 minutes for the guest agent to find sshd listening again,
   since the Pi logs in next. A VM that is not back by then is made all the
   same, and the script says whether its agent answered or it stopped.

A VM whose restart fails at step 7 or 8 is made all the same, and the script
exits 1. `make proxmox-vm VM=<vm>` then installs it, as above. By hand instead,
log in as the operator, clone the repository and follow the VM's
docs/02-install.md. Once it runs, its `make proxmox-firewall` prints Proxmox's
firewall around it, for `/etc/pve/firewall/<vmid>.fw`, which needs §8 here. What
the gateway expects of each VM is in docs/04-services.md.

**The media VM** is made with `--gpu` and `--data-disk` once
`proxmox-host.sh --check` passes with the card handed over (§6), and its
setup's `storage` and `gpu` steps make the disk and the card ready inside it
(media/docs/01-proxmox.md §2 and §3). `proxmox-vm.sh` leaves **Start at
boot** off for this VM alone, and `make proxmox-vm` sets it once
`make transcode` passes there, or at once where the VM has no card. By hand, it
is **Options > Start at boot**, or `qm set <vmid> --onboot 1`. Set it only once
the host has come back from a reboot with the card on `vfio-pci`, `nvidia-smi`
names the card in the VM and `make transcode` passes there. Set to start sooner,
a VM that hangs the host as it takes the card hangs it at every boot.

**When the first boot fails**, the script stops and leaves the VM as it is,
its console in `/var/log/estate-<vm>-first-boot.log` on the host. A first
boot that cannot install and start the guest agent powers itself off, and
the script says why from the probe's lines: no address taken, a gateway or
resolver that does not answer ARP, a resolver that does not look the mirror
up, or a mirror or proxy that refuses a connection. Each is a fault the next
VM would meet too, so the script exits 3. Otherwise it shows apt's errors and
exits 1. Put the fault right, then `make proxmox-vm VM=<vm>` offers to remove
the VM and make it afresh. By hand, from the checkout's `gateway/`, remove
it, then run the script again:

```bash
ssh root@${PROXMOX_HOST} bash -s -- --remove <vmid> < scripts/proxmox-vm.sh
```

`tests/proxmox-vm.sh` boots the script's own files on the pinned image under
QEMU, on Proxmox's machine type with a stand-in for `qm`, and logs in over SSH
by the post-quantum host key (records.md).

**The DMZ's VMs** are on `vmbr0` with VLAN Tag `${DMZ_VLAN_ID}`, addressed as
docs/05-router.md §4, step 6, says. Nothing here makes them.

## 11. Verify

`proxmox-host.sh --check` (§6) checks most of what follows. Over SSH:

```bash
hostname -f                          # pve.home.arpa
ip -br addr show vmbr0               # UP, 192.168.0.10/24
ip route show default                # default via 192.168.0.1: the router, not the Pi
grep nameserver /etc/resolv.conf     # 192.168.0.2, then 1.1.1.1
bridge -c vlan show dev nic0         # 1 PVID Egress Untagged, and 2-4094: the bridge is VLAN-aware
bridge -c vlan show | grep -A1 -E '^(tap|fwpr)'   # each guest: VLAN 1, or ${DMZ_VLAN_ID}, and 2-4094 beneath one is a guest with no tag
pve-firewall status                  # Status: enabled/running, once §8 is done
sshd -T | grep -E '^(passwordauthentication|kbdinteractiveauthentication|permitrootlogin|kexalgorithms|ciphers) '
                                     # no, no, without-password (prohibit-password's other name),
                                     # then ML-KEM and sntrup761 alone, and AES-GCM alone
systemctl is-enabled apt-daily-upgrade.timer   # enabled
grep '^notify:' /etc/pve/datacenter.cfg        # notify: package-updates=always
sysctl kernel.kptr_restrict kernel.yama.ptrace_scope kernel.kexec_load_disabled
                                     # 2, 1 and 1: the estate's kernel settings in force
```

From the admin machine:

- `https://${PROXMOX_HOST}:8006` reaches the login.
- `https://pve.${DOMAIN}` reaches it too, after Authentik.

On the gateway, Uptime Kuma's *Proxmox VE* monitor is up. With `ALERT_URL`
given, the test of §9 arrives there.

Re-check §5 and §8 after a reinstall or a major upgrade:

- the bridge's VLAN awareness, and every guest's VLAN tag, a new one's
  included.
- the resolvers.
- the `local_network` alias, which is the part that silently readmits the
  whole LAN if it goes missing. `--check` fails it missing or wider than the
  host.

## 12. Whole-VM backups

Each service VM archives its own application data nightly, and those archives go
off the host (each directory's backup page). What none of them holds is the VM
itself. After the SSD fails, each VM is reinstalled from its pages before its
archive can be restored, which takes hours for each. A weekly `vzdump` of each
VM's system disk makes that a restore instead.

**The storage has to be off the SSD.** `local` is on the disk these would
protect. One HDD is passed whole to the media VM, and the other's pool holds the
guests' data disks alone, so neither takes a file the host writes. Use a NAS
share or a USB disk of the host's own, over SSH:

- **A NAS** share over NFS, exported to `${PROXMOX_HOST}` alone:

  ```bash
  pvesm add nfs vmbackup --server <nas> --export <the share's path> --content backup
  ```

  An SMB/CIFS share takes a password, which belongs on no command line: add
  it under **Datacenter > Storage > Add > SMB/CIFS**, ID `vmbackup`, Content
  `Backup`.
- **A USB disk**, formatted `ext4` with the label `vmbackup` and mounted at
  `/mnt/vmbackup` with `nofail`, so that the host boots without it.
  `--is_mountpoint yes` then fails the job while the disk is missing, rather
  than filling the SSD:

  ```bash
  mkdir -p /mnt/vmbackup
  echo 'LABEL=vmbackup /mnt/vmbackup ext4 defaults,nofail 0 2' >> /etc/fstab
  systemctl daemon-reload && mount /mnt/vmbackup
  pvesm add dir vmbackup --path /mnt/vmbackup --content backup --is_mountpoint yes
  ```

**The job**, given the VMs' IDs, which `qm list` prints. **Datacenter >
Backup** shows it:

```bash
pvesh create /cluster/backup --id selfhost-weekly --storage vmbackup --schedule 'sat 23:30' \
  --vmid <the IDs, separated by commas> --mode snapshot --compress zstd \
  --prune-backups keep-last=2,keep-weekly=4,keep-monthly=3 --notification-mode notification-system
```

| Setting | Value |
|---|---|
| Storage | `vmbackup` |
| Schedule | `sat 23:30`, clear of every VM's nightly backup and push (02:00 to 04:35) |
| VMs | the media and apps VMs, and the DMZ's. The personal VM too, but only to the USB disk, never a NAS share |
| Mode | Snapshot: the VM keeps running, and QEMU copies its disk as it stood |
| Compression | ZSTD |
| Retention | Keep Last 2, Keep Weekly 4, Keep Monthly 3 |
| Notification | the notification system, so a failure reaches §9's target |

A dump is the VM's disk as it stands, unencrypted. The personal VM's holds the
couple's finances and its `.env` in the clear, and that VM's data leaves it
encrypted or not at all (personal/AGENTS.md §1). On the host's own USB disk it
is no more exposed than the VM's disk already is to the host's root. On a NAS
share it would sit on another machine, so with a NAS the personal VM stays out
of the job, and its recovery is the rebuild of its own page. The Renovate VM
stays out too: it holds nothing to keep (renovate/docs/01-proxmox.md §3).

A disk marked `backup=0` is left out of the dump: the media VM's library HDD is
(media/docs/01-proxmox.md §2), so are the apps and personal VMs' data disks
(§10), and so must be any other passed-through disk.
`qm config <vmid> | grep -E '^(scsi|sata|virtio)'` shows each disk and its
flags. Run the job's dumps once now, by hand:

```bash
vzdump <the IDs, separated by spaces> --storage vmbackup --mode snapshot --compress zstd
```

Then check that each VM's dump is there and its size is the system disk's, not
the library's or a data disk's: the log names `exclude disk 'scsi1'` for each
VM that has one. Snapshot
mode is QEMU's own copy of a running VM, which neither the passed-through card
nor that disk stops.

**Restore one each quarter, to a scratch ID.** A dump that has never been
restored is not yet a backup. The copy must never meet the LAN: it carries
the original's address, and the media VM's copy its GPU.

```bash
# in the host's Shell, where 9<vmid> is a scratch ID nothing else uses
pvesm list vmbackup --content backup | grep "vzdump-qemu-<vmid>-"   # the newest is last
qmrestore vmbackup:backup/vzdump-qemu-<vmid>-<stamp>.vma.zst 9<vmid> \
  --storage local-lvm --unique 1
qm set 9<vmid> --onboot 0 --net0 "$(qm config 9<vmid> | sed -n 's/^net0: //p'),link_down=1"
qm set 9<vmid> --delete hostpci0     # the media VM's copy alone: its card is in use
time qm start 9<vmid>                # then its console: a login
qm stop 9<vmid> && qm destroy 9<vmid> --purge
```

The volume ID serves both kinds of storage, where a path would not: Proxmox
mounts a NAS share at `/mnt/pve/vmbackup`, not `/mnt/vmbackup`. A restore keeps
the original's **Start at boot**, which `--onboot 0` turns off, so a reboot
before the destroy cannot start the copy beside the original. A restore writes a
`backup=0` disk's line back commented out (`restore_update_config_line` in
qemu-server's `QemuServer.pm`), so the media VM's copy never meets the library
HDD, nor an apps or personal VM's copy its data disk. Each VM's `fstab` mounts
its disk's two filesystems with `nofail`, so the copy comes to a login without
them, and what needs them stays down (media/docs/decisions.md, and the estate's
[docs/decisions.md](../../docs/decisions.md)). Its firewall file comes back with
the copy and goes with `qm destroy`.

Write down how long the restore and the boot took, with the date, in the
VM's `docs/records.md`: that is the number a lost SSD will cost.

**After a lost SSD.** What the dumps are for:

1. Install the host again, §2 to §9, the firewall's `local_network` alias and
   `management` set among them.
2. Add the `vmbackup` storage again, as above: the same NAS share, or the
   same USB disk, with `--is_mountpoint yes`.
3. Before the media VM, hand the card to `vfio-pci` again:
   `make proxmox-host ARGS='--gpu auto'` (§6), with the restart it offers.
   Its dump keeps `hostpci0`, which would fail on a host that does not yet
   give the card up.
4. Restore each VM to its own ID, from its newest dump:

   ```bash
   qmrestore vmbackup:backup/vzdump-qemu-<vmid>-<stamp>.vma.zst <vmid> --storage local-lvm
   ```

   Without `--unique` each keeps its MAC, which the router's reservation
   names, and its firewall file comes back with it.
5. The media VM's library: its `scsi1` line came back commented out, so pass
   the HDD to it again with `qm set <vmid> --scsi1
   /dev/disk/by-id/<disk>,backup=0,iothread=1` (media/docs/01-proxmox.md
   §2a, step 2), then start it. Its `fstab` already mounts both of the
   disk's filesystems by label.
6. The apps and personal VMs' data disks are on the second HDD's pool, which
   the lost SSD leaves as it was. `proxmox-host.sh --hdd auto` (§6) adds
   storage `hdd` again, adopting the pool, and `pvesm list hdd` names each
   VM's volume. Each `scsi1` line came back commented out, so attach the
   volume again before starting the VM:
   `qm set <vmid> --scsi1 hdd:vm-<vmid>-disk-0,backup=0,iothread=1,discard=on`.
   A VM with no dump is made again under its old ID by
   `proxmox-vm.sh --vmid <vmid> --hdd keep`, which attaches its kept volume
   the same way. `proxmox-host.sh --check` notes each volume no guest
   claims.
7. Start the others. On each VM, restore its newest nightly archive over the
   dump, for the nights since it was taken, then run `sudo make smoke`. Each
   VM's docs/01-proxmox.md says where its archive is and how to restore it (§4
   in media/ and apps/, §3 and §4 in personal/).

A Proxmox Backup Server would add deduplication, verification and a restore of
single files, at the cost of one more machine to keep. Weekly dumps of a few
system disks need neither. How the dumps count against the 3-2-1 rule, and how
two encrypted USB disks in rotation take them out of the house, is in the
estate's [docs/backups.md](../../docs/backups.md) §4.

## 13. Without the host, and adding it later

The Pi needs nothing of this host. The host's address, each VM's and each DMZ
host's are optional in the gateway's `.env`, and `.env.example` ships them
empty. A Pi installed first is whole by itself: routes, sign-in, DNS, WireGuard,
the logs, the monitors and the dashboard all work. Nothing names a guest that
does not exist yet.

While an address is empty, the gateway leaves out everything that names it:

- **its routes**, the files under `config/templates/traefik/dynamic/` whose
  first line requires that address: `proxmox.yaml.tmpl`, `media.yaml.tmpl`,
  `apps.yaml.tmpl`, `personal.yaml.tmpl` with `personal-polled.yaml.tmpl`,
  `dmz-web.yaml.tmpl` and `dmz-api.yaml.tmpl`. The Renovate VM has none.
- **its monitors and tiles**: its Uptime Kuma group and monitors, and its
  dashboard tiles under Servers and Updates. Each sits in a block `render.sh`
  keeps only while the address is set, and the Updates group counts none of its
  pins.
- **its place in the firewall and the recovery refusal**: `gateway.nft`'s
  `vm_hosts` set, which drops the VMs from sshd and wg-easy's API and lets
  Dozzle dial their agents, and `recovery-refused`, which refuses them the
  recovery tools. With no VM, the set is empty and that router absent.
- **the comparison with its directory**: `make validate` holds a VM's directory
  to the gateway (AGENTS.md invariant 16) only once its address is set.

Authentik is the exception. Every route's provider and every OpenID client
stays declared, with the secrets the setup generated, so a guest added
later needs nothing changed there: its routes find their providers waiting.

**Adding the host later**, once §1 to §12 have it running:

1. Set `PROXMOX_HOST` in the gateway's `.env`, if §6 has not.
2. `make proxmox-vm` (§10). It makes and installs the LAN VMs, sets each one's
   address in `.env` with what goes with it, and runs `make reload` and
   `make smoke` itself. Each VM's profiles are this `.env`'s `MEDIA_PROFILES`,
   `APPS_PROFILES` and `PERSONAL_PROFILES`.
3. For a VM installed by hand instead, once its own `docs/02-install.md` has
   it running, set its address, `VM_MEDIA_HOST`, `VM_APPS_HOST` or
   `VM_PERSONAL_HOST`, as its own `.env` has it. Copy its `COMPOSE_PROFILES`
   as `MEDIA_PROFILES`, `APPS_PROFILES` or `PERSONAL_PROFILES`. The media VM's
   Dozzle agent, under its `logs` profile, is named in `DOZZLE_REMOTE_AGENTS`
   too (docs/03-security.md, "Dozzle's agents"). For the Renovate VM, set
   `VM_RENOVATE_HOST`, and for its dashboard tiles its host key and this Pi's
   key (renovate/docs/02-install.md §5).
4. For each of the DMZ's hosts, once it runs on VLAN `${DMZ_VLAN_ID}`, set
   `DMZ_WEB_HOST` or `DMZ_API_HOST`. Each serves plain HTTP on port 8080, and
   answers 200 with no sign-in at the path the gateway asks for its health,
   the web host at `/` and the API at `/healthz`. While it does not, its route
   answers 503 and its monitor alerts.
5. After step 3 or 4, `make validate`, which now compares each VM's
   directory, then `make reload`. Its firewall step loads the new `vm_hosts`
   and asks for `keep` within 120 seconds. Its stack step renders the new
   routes, which Traefik reads at once, and recreates Homepage for its new
   tiles. Its monitors step adds the new groups and monitors.
6. `make smoke`.

Each address can be set alone and in any order, a VM at a time. Emptied
again, what names it goes at the next `make reload`, its monitors removed
from Uptime Kuma with it. `tests/validate.sh gateway-pi` checks the gateway
with them all empty, as CI does on each release candidate that reaches it, so
a change that makes the Pi need the host fails there.

## 14. Power: the cores' governor and the quiet hours

The host idles through most nights with every guest running. Two settings cut
what it draws: the cores' governor, always, and the quiet hours, which are
optional.

**The cores' governor.** Proxmox's kernel starts every core on `performance`,
which holds it at its highest frequency, busy or idle: its build makes that the
default over `ondemand` and `schedutil` (`debian/rules.d/config-common.opts` in
Proxmox's kernel source). `scripts/proxmox-host.sh` (§6) writes
`/etc/tmpfiles.d/selfhost-cpufreq.conf`, which puts every core on `schedutil`
at each boot, and sets it at once. `schedutil` follows the scheduler's own
measure of each core's load, so an idle core drops to its lowest frequency and
a busy one climbs within milliseconds. The GTX 1070 Ti keeps its own clocks,
so the media VM's transcoding is untouched. `--check` fails while a core runs
another governor.

**The quiet hours.** Within hours the Pi names, the host sleeps once its guests
are idle, and wakes at the hours' end. A request for a guest wakes it sooner.

1. **The Pi names the hours.** `PROXMOX_QUIET_HOURS` in the gateway's `.env`,
   as `HH:MM-HH:MM` in `TZ`'s zone, such as `00:30-06:30`. Empty, as shipped,
   the host never sleeps.
2. **The host decides.** `selfhost-quiet.timer` runs `selfhost-quiet` every
   five minutes. Within the hours, it asks
   `https://wake.${DOMAIN}/cgi-bin/quiet`, which Traefik serves to the host's
   own address alone, for the hours and the time a guest last had a request.
   The host sleeps only when all of these hold:
   - the Pi answered, with that time.
   - no guest has had a request for 30 minutes.
   - the guests' network ports have moved no more than 64 KiB/s since the
     last run, so a stream, a download or a seeding torrent keeps it up.
   - it has been up for at least 30 minutes since it last woke.
   - nobody is logged in, and no client but the Pi is connected to the
     host's web UI or SPICE proxy, so a session at the host's own address
     keeps it up as a request through Traefik does. An SSH session keeps it up
     from the Pi too, as `make proxmox-host` or `make proxmox-vm` is at work.
   - no Proxmox task runs, such as a backup, a console or a migration, no
     apt, dpkg or unattended-upgrades runs, and no guest is locked.
   - no disk runs a self-test (§15), which a sleep would end unfinished.
   - no systemd inhibitor blocks the sleep.
   - `/run/selfhost-quiet.hold` does not exist. `touch` it to keep the host up
     until its next boot. `make proxmox-vm` holds the host up by it while the
     VMs install, and removes its own at the end.
3. **It sleeps until the hours end.** It sets the clock's wake alarm to the
   hours' end, arms Wake-on-LAN and notes the guests it stops. If systemd
   refuses the sleep, it clears the alarm, starts those guests again and asks
   again at its next run. At each boot and resume, `selfhost-wake.service`
   clears the alarm, arms Wake-on-LAN again and starts those guests.
4. **A request wakes it.** The `wake` middleware, the last on every guest's
   route, answers a 502, 503 or 504 with the Pi's waking page, which tries
   again every 20 seconds. Each time it is served, at most once in 10
   seconds, `gateway-wake.path` runs `scripts/wake.sh`, which sends the magic
   packet for `PROXMOX_MAC` to the LAN's broadcast address unless the host's
   port 8006 answers. This needs `PROXMOX_MAC` alone, so it also wakes a host
   shut down by hand, once Wake-on-LAN is armed. `make wake` sends the same
   packet from the Pi.
5. **Uptime Kuma looks away.** `make reload` declares a maintenance window,
   "Proxmox quiet hours", over the host's group and every guest's. None of
   their monitors is checked within the hours, so a host asleep alerts nobody.
   A guest that fails within the hours is first noticed at their end.

**What counts as a request.** Any request Traefik passes to a guest's service,
the Proxmox web UI's included, answered or not. Traefik counts each service's
requests with no path and no client, and the waker sums the guests', the
services the guests' route files define. So the routes that keep no access log
count as well, and the waker reads no log. A request the route's chain refuses
never reaches the service and counts nothing. Neither do Traefik's health
checks, Uptime Kuma's, which ask the guests at their own addresses, or the
host's own question. The waker notices a sum that moved when the host next
asks, so a request counts up to five minutes late, which only keeps the host up
longer. A client that polls a guest through Traefik all night, such as a phone
app syncing, keeps the host up, and `selfhost-quiet --dry-run` names it as a
recent request. The routes in `personal-polled.yaml.tmpl`, which devices ask in
the background with nobody waiting, the bills' calendar and what a phone sends
Dawarich, are not a guest's: they count nothing and wake nothing, and answer 503
while the host sleeps (docs/decisions.md, A route devices poll wakes nothing).

**Poweroff or suspend.** `--sleep poweroff`, the default, shuts the host down
with every guest, and it boots at the hours' end by the clock's alarm. It draws
the least, and waking takes a boot and the guests' start, a few minutes.
`--sleep suspend` suspends it to RAM, which resumes in seconds with the guests
as they were. A passed-through device does not live through the host's
suspend, so a VM holding one, the media VM with its card, shuts down first and
starts again after the resume. That step is the less proven of the two on a
desktop board, so poweroff is the default (docs/decisions.md). Test suspend by
hand, as step 4 below shows, before choosing it.

**What the hours leave out.** A job due while the host sleeps waits:

- every guest's timers are `Persistent=true`, so a nightly backup or push the
  hours passed over runs once its VM starts again.
- §12's weekly backup holds the host up while it runs. Keep its schedule clear
  of the hours, or it may start after the host is asleep.
- the dashboard's Updates group shows the Renovate VM "Not read" until its
  next six-hourly read after the hours.

**Setting it up.** Once §1 to §13 have the host and its guests running:

1. The firmware's Wake on LAN on and ErP off (§2).
2. From the checkout's `gateway/`, with the Pi's `DOMAIN`:

   ```bash
   ssh root@${PROXMOX_HOST} bash -s -- --quiet-hours <DOMAIN> < scripts/proxmox-host.sh
   ```

   It prints the address of the bridge's physical port, the Pi's
   `PROXMOX_MAC`. `--sleep suspend` chooses suspend, and `--quiet-hours off`
   removes it all. A run without `--quiet-hours` leaves it as it is.
3. In the Pi's `.env`, set `PROXMOX_QUIET_HOURS` and `PROXMOX_MAC`, then
   `make reload`. It routes the host's question, starts the waker, declares
   Uptime Kuma's window and installs `gateway-wake.path`.
4. Test the alarm from power-off once, before the first night. The host
   should boot by itself within five minutes:

   ```bash
   ssh root@${PROXMOX_HOST} 'rtcwake -m no -s 300 && systemctl poweroff'
   ```

   Then shut it down again and, from the Pi's `gateway/`, `make wake`. It
   should boot within a minute. For suspend, shut the media VM down first, then
   `rtcwake -m mem -s 120` suspends the host for two minutes. Start the VM
   after, and play something Jellyfin transcodes.
5. `ssh root@${PROXMOX_HOST} selfhost-quiet --dry-run` says what it would do
   now: outside the hours, why it stays up within them, or until when it
   would sleep. `--check` runs it too.

## 15. Disk health

`scripts/proxmox-host.sh` (§6) watches the host's disks in two ways. Each
mails root, and Proxmox hands root's mail to its notifications (§9), so with
`ALERT_URL` a warning reaches the Pi's ntfy like every other alert.

**smartd.** Proxmox runs smartd, which reads each disk's own health check, its
attributes and its error and self-test logs, and mails root when one fails or
worsens. The script starts it on `/etc/smartmontools/selfhost.conf`, through a
drop-in, `/etc/systemd/system/smartmontools.service.d/selfhost.conf`, so
`/etc/smartd.conf` stays Proxmox's and an upgrade asks nothing about it. The
file keeps Proxmox's directives and adds a short self-test of every disk each
day at 13:00, a long one on each month's first Sunday at 13:00, and a warning
repeated daily while it lasts. A disk asleep is left asleep for a day at most,
and a test that it or the host slept through runs once it wakes. The media VM's
library disk is watched too, as the host still sees it. The quiet hours wait
for a self-test that runs (§14), so a long test of a large HDD may keep the
host up into the night once a month.

**Its mail.** smartd's warning leaves the host by `/usr/bin/mail`, which
nothing in Proxmox VE 9 installs. Without it the warning stops in the journal,
as `Your system does not have /usr/bin/mail`. The script installs `bsd-mailx`
where it is missing. Root's mail then reaches the notifications through
`/root/.forward`, which `proxmox-mail-forward` writes.

**selfhost-disks.** Every hour, by `selfhost-disks.timer`, it mails root when a
thin pool a storage names is missing, or has 90% of its data or metadata in use,
or a local filesystem has 85% of its space or inodes used. It tells at once when
what it finds changes and again daily while it lasts, then once more when all is
well. A full thin pool fails every write of every guest disk on it, and a full
root filesystem stops Proxmox's own files.

**Test it.** The first run mails root a test, titled with the host's name and
`its disks' warnings come here`. It should arrive where the notifications go.
Send another by hand, and ask what `selfhost-disks` finds now, without mailing:

```bash
ssh root@${PROXMOX_HOST} 'echo "A test of root mail" | mail -s "A test" root'
ssh root@${PROXMOX_HOST} selfhost-disks --dry-run
```

`--check` runs `selfhost-disks --dry-run` too, and asks each disk for its own
health check, passing over one asleep.

**What it cannot see.** A disk that dies at once, as an SSD may, warns nobody
first: the backups (§12) are the answer to that. Each VM's filesystems are
inside its own disks, and its own `host-health` timer watches them.
