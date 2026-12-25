# 5. Decisions already made: do not silently revert

Each section is a decision in force on the media VM: what it is, why it
stands and what a naive change would break. The estate's own decisions are
in [../../docs/decisions.md](../../docs/decisions.md), and the gateway's in
[its docs/decisions.md](../../gateway/docs/decisions.md). The apps and
personal VMs are modelled on this one, and their pages cite it.

A change to behaviour a section describes updates that section in the same
commit. A decision that is reversed is replaced, with the reason, so the
page holds only what is in force. Section numbers are AGENTS.md's: section 5
is this page, section 7 docs/gaps.md and section 8 docs/records.md.

## The VM and its host

### A VM, not an LXC container or the Proxmox host (2026-10-08)

**Why.** The VM's kernel owns its nftables table and its containers, so
neither can touch the hypervisor or another guest, and "an ordinary LAN host
that answers the Pi" is literally true.

**What a naive change would break.** Containers in an LXC share the host's
kernel and nftables. On the host itself, a firewall mistake reaches every
guest.

### Proxmox's firewall around the VM (2026-10-08)

`make proxmox-firewall` prints the VM's firewall from `.env`, and the
operator writes it to `/etc/pve/firewall/<vmid>.fw` on the host by hand. In,
it admits SSH and ping from the Pi and `ADMIN_SUBNET`. Out, it admits the
public IPv4 internet as listed ranges, `DNS_SERVERS`' 53 and the Pi's 443
and 3128. It allows no IPv6 or DHCP, and no address or MAC but the VM's own.
Both policies drop, and each way ends in a drop of its own.

**Why.** Root on the VM can rewrite table inet media and netavark's, and
nothing else stood between it and the LAN. Proxmox enforces this firewall at
the VM's network device, out of its reach, so a compromised Jellyfin or
Seerr that escapes its container lands with about a DMZ host's reach. It was
chosen over moving the VM onto the DMZ's VLAN, which would route every
download through the Pi's one port, need VLAN tagging on Proxmox and the
switch and re-address the VM.

pve-firewall, run on the file (section 8), skips a rule line it cannot parse
and reads an option line it cannot parse as the default, which for
`policy_out` is ACCEPT. Its daemon logs neither, and `pve-firewall compile`
names both. So the internet is listed, not granted as "everything but home",
and a lost rule takes reach away and never grants it. The closing drops
decide every flow the rules above leave, so a lost policy changes nothing.
Nothing here writes the file to the host: a VM that could write the host's
configuration could unwrite it.

`validate.sh` walks the printed file over some 3,500 flows. It visits every
address an IN rule names, at its edges, as a sender and as where it sends.
It visits every IPv6 block a rule names too, each in its own family. An
accept keyed on one LAN host, one host inside `ADMIN_SUBNET`, the LAN's
broadcast, an IPv6 host or 192.168.0.50 written as `::c0a8:32` fails it.

**What a naive change would break.** A drop of the private ranges ahead of
an accept-all hands the LAN back the moment Proxmox skips the drop.
`policy_out: ACCEPT` passes IPv6 link-local to every device in the house,
and without the closing drops so does `policy_out: ACCPT`, which opened 472
flows in Proxmox's own simulator. DHCP on lets a root VM starve the router's
pool. Another grant to the Pi opens that service to a root VM. A value typed
on the host rather than printed from `.env` drifts unseen.

### The VM's network device carries VLAN Tag 1 (2026-10-08)

**Why.** Proxmox's firewall judges what the VM sends untagged. On the
gateway's VLAN-aware `vmbr0` a device with no tag is a trunk for VLANs
2-4094 as well as 1 (pve-common `src/PVE/Network.pm`), so root on the VM
could open a sub-interface on the DMZ's VLAN and reach its hosts at layer 2.
The firewall would not stand in the way: its ebtables chain for the port
checks a tagged frame's source MAC and then accepts it, and its iptables
rules never see one (pve-firewall `src/PVE/Firewall.pm`, read, not run). Tag
1 confines the port to VLAN 1, untagged, with nothing the VM sends or
receives changed (section 8). The gateway's docs/decisions.md has the whole
derivation.

**What a naive change would break.** Clearing the tag hands a compromised VM
the DMZ's VLAN past both Proxmox's firewall and the Pi, and nothing on the
VM sees it: the host's `bridge -c vlan show` is the only check
(docs/01-proxmox.md, section 6). On a bridge that is not VLAN-aware a tag
sends the VM's traffic tagged instead, so it belongs on the gateway's
`vmbr0` alone.

### The media VM has 6 GiB, pinned (2026-10-11)

The host has 16 GB, a little under 16 GiB as Linux sees it. Proxmox takes
about 2 GiB. The personal VM has 3 GiB, the apps VM 2 GiB and the Renovate
VM 1.5 GiB, each ballooning. The DMZ's VMs have about 1 GiB each
(docs/01-proxmox.md, section 1).

**Why.** The host is a desktop PC with an AMD Ryzen 5 2600 (Zen+, 6 cores
and 12 threads, AVX2, no AVX-512, no integrated graphics), the GTX 1070 Ti
and 16 GB of DDR4. Passthrough pins this VM's memory, so it cannot balloon,
while the others may. The guests come to 14.5 GiB before the DMZ's VMs and
15.5 with the apps VM's `convert`, and ballooning and KSM (`ksmtuned`) take
back what the others leave unused as the DMZ's two bring it to 16.5 or 17.5.
The core and the default profiles should idle well under 6 GiB, since
Jellyfin transcodes on the card, not in memory: reckoned, not measured
(section 7, item 38). 8 GiB was an allowance for Tdarr, Dispatcharr and
transcoding on the CPU, which a 16 GB host cannot give, so `tdarr` and
`iptv` wait for more memory (`.env.example` says so).

The cheapest change in the whole system is 32 GB of DDR4, two 16 GB modules
or two more 8 GB ones where the board has free slots, which gives this VM
its 8 GiB back and the personal VM its 4 GiB, with room to spare. With
`ext4` and LVM-thin, as the gateway's docs/08-proxmox.md section 3 sets up
one disk, no ZFS cache competes for the rest.

**What a naive change would break.** 8 GiB again on this host: the guests'
maxima pass its memory, and a pinned VM gives none back, so a start fails or
the host's OOM killer chooses a guest. `tdarr` or `iptv` on 6 GiB: the VM's
own OOM killer chooses a container.

### This host boots on the GTX 1070 Ti (2026-10-11)

`initcall_blacklist=sysfb_init` sits beside `iommu=pt` on the host's kernel
command line, written by `gateway/scripts/proxmox-host.sh --gpu` whenever
the host booted on the card, with GRUB's editor the way back for one boot.
The VM's **Start at boot** stays off until passthrough is proven, and the
docs give the AMD firmware's settings by their usual names
(docs/01-proxmox.md, sections 1, 3 and 5).

**Why.** The Ryzen 5 2600 has no integrated graphics, so the card the VM
takes is the host's only display, and the firmware's framebuffer on it keeps
part of the card's memory (`BAR 1: can't reserve`) unless the kernel leaves
it alone: docs/01-proxmox.md section 3's path for such a host is this
host's. Its screen goes dark as the kernel starts, and its web UI and SSH,
from `ADMIN_SUBNET`, are the way in. With both out of reach, the firmware
still drives the card until the kernel starts, so `e` at the GRUB menu takes
the parameter out for one boot, with a console and no passthrough. The boot
loader is GRUB, since the root is `ext4`, not ZFS.

Started by hand, a passthrough that misbehaves fails one start someone is
watching, not every boot of a host whose screen is dark. Proven means the
host back from a reboot with the card on `vfio-pci`, `nvidia-smi` naming it
in the VM and `make transcode` passing, as the gateway's docs/08-proxmox.md
section 10 also asks.

The firmware's names vary by board, and the docs say so:

- SVM Mode on
- IOMMU Enabled rather than Auto (AMD CBS > NBIO Common Options on many
  boards)
- Above 4G Decoding on
- CSM off, so the card starts through its UEFI GOP
- Restore on AC Power Loss: Power On
- the card in the top, CPU-attached x16 slot, where it normally has an IOMMU
  group of its own.

On an AMD board its PCI address may not be the docs' `01:00`. The card
decodes no AV1, which falls to this VM's four Zen+ threads, and a 4K stream
may outrun them. Direct play avoids it.

**What a naive change would break.** **Start at boot** on before passthrough
is proven: a failing passthrough at every boot, with no screen to show it.
`initcall_blacklist=sysfb_init` left out: the card fails in the VM.

### The card is handed over by script, from the host to the guest (2026-12-10)

`gateway/scripts/proxmox-host.sh --gpu` hands the card to `vfio-pci` on the
host, `gateway/scripts/proxmox-vm.sh --gpu` attaches it to this VM and
setup's `gpu` step installs its driver here (docs/01-proxmox.md, section 3).
Only the firmware's settings stay by hand. Each script changes only what
differs, refuses with nothing changed what would leave the card half given,
and has a `--check`, which `make smoke` runs on the VM.

**Why.** The steps were a page of commands across two machines, any of which
typed wrong left a host whose screen is dark or a VM whose card fails, with
nothing to say which. The host's script reads the card's functions, its
IOMMU group and whether the host boots on it from sysfs, so the IDs, the
driver ordering and the framebuffer option are written from what is there,
not copied. A group shared with another device, or the IOMMU off, is refused
before anything is written. The VM's script refuses a card not yet
`vfio-pci`'s, so no VM is made that the host cannot start. `GPU` in `.env`
names the card's maker, taken from the card found when left empty, and
`COMPOSE_FILE` gains the maker's file only once the card is proven.

**What a naive change would break.** The GPU file in `COMPOSE_FILE` before
the step proves the card: a `devices:` entry for an absent device stops
Jellyfin's container starting at all. The card given to the VM before the
host gives it up: the VM fails to start, or a host driver holds the card.

### Secure Boot is off on a VM made with the card (2026-12-10)

`proxmox-vm.sh --gpu` makes the VM's EFI disk with no keys enrolled
(`pre-enrolled-keys=0`), so Secure Boot is off. On a VM given the card by
hand with Secure Boot on, the `gpu` step queues DKMS's key with `mokutil`,
prints a one-time password for the VM's console and stops.

**Why.** NVIDIA's module is built on the VM by DKMS and signed with a key
made there, which the firmware trusts only once someone enrols it at the
VM's console, a screen no script reaches. With keys enrolled, every new VM
and every rebuild would stop at that console. Secure Boot's check of the
boot chain is weighed against a driver the card needs and a step by hand at
every rebuild. The other VMs keep Secure Boot on, as they load no module
built locally.

**What a naive change would break.** Keys enrolled on a VM with the card:
the kernel refuses NVIDIA's module until the key is enrolled by hand, and
`make gpu` stops for the console.

### The card and the library disk are attached after Debian's first boot (2026-12-10)

`proxmox-vm.sh` attaches the library disk as `scsi1` and the card as
`hostpci0` once cloud-init's first boot is done and the VM is shut down.
With `--gpu`, that first boot blacklists `nouveau` and rebuilds the
initramfs.

**Why.** A first boot with the card would load `nouveau`, the kernel's own
driver, on it, which then holds the card from NVIDIA's driver until a
reboot. The blacklist must be in the initramfs before the next boot, and the
script waits for cloud-init to finish, the rebuild included, before it shuts
the VM down. Attached afterwards, a first boot that fails is removed and run
again with neither the card nor the disk in it, and a card that fails to
start leaves the VM made all the same, to start without it.

**What a naive change would break.** The card at the first boot: `nouveau`
takes it, and the `gpu` step must ask for a reboot. The blacklist without
the rebuild: the initramfs loads `nouveau` before the root filesystem's
blacklist is read.

## The tunnel

### One commercial tunnel, gluetun, as a namespace (2026-10-08)

**Why.** A member has no interface of its own, so no setting can route it
around the tunnel. This is the gateway's decision, kept.

**What a naive change would break.** A VPN client beside the containers, or
per-container proxies, each is a misconfiguration away from the home
address.

### A second kill switch in the VM firewall (2026-10-08)

`media-vpn` may send the tunnel's UDP to a public address and nothing else.

**Why.** gluetun's firewall lives in the container that holds `NET_ADMIN`. A
compromised or misconfigured gluetun could flush it. Tested with gluetun's
rules flushed and its tunnel rule deleted: nothing left the bridge (section
8). It filters `media-vpn` alone, so `validate.sh` refuses gluetun on any
network but `media_vpn` that is not internal.

**What a naive change would break.** Removing it leaves one layer, inside
the component with the most privilege. Widening it to "any UDP" lets DNS
out.

### `VPN_ENDPOINT_PORT` is a separate variable from `WIREGUARD_ENDPOINT_PORT` (2026-10-08)

**Why.** gluetun v3.41.3 refuses `WIREGUARD_ENDPOINT_PORT` for ProtonVPN,
NordVPN, Surfshark and FastestVPN (`wireguardselection.go`), yet the
firewall needs the port for every provider. `validate.sh` requires them
equal when both are set, and refuses 53 and 853, as `firewall.sh` does
before it renders the ruleset. It reads the provider's name in lower case,
as gluetun does (`settings/provider.go`), so `ProtonVPN` is refused the port
as `protonvpn` is.

**What a naive change would break.** One variable would either break those
providers or leave the firewall guessing.

### DNS through the tunnel (2026-10-08)

gluetun is given `DNS_SERVER: "on"` and `DNS_UPSTREAM_RESOLVER_TYPE: dot`.

**Why.** The gateway's decision says why: resolving at home while egressing
through the provider reconstructs what the tunnel hides. At v3.41.3 `DOT` is
only a retro alias for `DNS_SERVER` (`settings/dns.go`), and the upstream
type is its own switch.

**What a naive change would break.** Setting `DOT` works today and stops
working when the alias goes. `validate.sh` refuses it.

### No outbound exception for the Pi (2026-10-08)

**Why.** An exception for `PI_LAN_IP/32` out of the namespace would let
anything in it ask the Pi's AdGuard itself, a DNS path outside the tunnel,
the exact leak the gateway's DNS decision exists to prevent. No network here
has a resolver, but a query sent to the Pi needs none.

Nothing needs it: siblings are reached over the shared networks, by the
hosts lines at their fixed addresses, which gluetun admits by itself
(`firewall/enable.go`, `localNetworks`). The Pi reaches the namespace
through published ports, whose replies gluetun routes back out by source
(`routing/inbound.go`).

**What a naive change would break.** Re-adding it "so the UIs load" fixes
nothing (they load without it) and opens that DNS path.

### gluetun's control server on loopback, with a role file (2026-10-08)

**Why.** With no role file, v3.41.3 applies a built-in role with
`auth = "none"` to sixteen routes, `PUT /v1/vpn/status` among them, on
`:8000`: every container on `media_apps` could stop the tunnel or read its
exit address (`middlewares/auth/settings.go`). Defining any role removes
that default. `HTTP_CONTROL_SERVER_AUTH_DEFAULT_ROLE`, `{}` unless set,
would give a role of its own every route the file leaves out
(`SetDefaultRole`).

`validate.sh` requires:

- `HTTP_CONTROL_SERVER_ADDRESS` at `127.0.0.1:8000`
- `HTTP_CONTROL_SERVER_AUTH_CONFIG_FILEPATH` naming
  `/gluetun-auth/config.toml`, mounted read-only from
  `config/static/gluetun/auth.toml`
- one role in that file, `auth = "none"` for `GET /v1/version` alone
- no default role but `{}`.

**What a naive change would break.** Deleting `auth.toml` "because nothing
uses the control server" restores the anonymous role. Binding `:8000` again
exposes it. So does unsetting the file's path: gluetun then reads
`/gluetun/auth/config.toml`, in its own writable tree, and finding no file
there applies the anonymous role (`server.go`, `setupAuthMiddleware`). A
default role opens every route the file does not name.

### gluetun post-rules refuse 5432, 5656, 6379, 8001 and 8191 except on loopback (2026-10-08)

**Why.** gluetun admits its container networks on every port. Dispatcharr's
Postgres and Valkey listen on every interface of the namespace, as their
images set them, and so do its uWSGI and Daphne (`docker/uwsgi.modular.ini`
at v0.35.0), which nginx otherwise stands in front of. FlareSolverr is an
unauthenticated browser. Their only clients are on loopback.

**What a naive change would break.** Without them, any container on
`media_apps` could try Dispatcharr's database or borrow FlareSolverr to
fetch through the tunnel.

### gluetun's WireGuard key reaches it as root's file (2026-10-17)

`host-prep.sh` writes it from `.env` to
`/etc/selfhost-media/wireguard_private_key`, 0600, and gluetun binds it
read-only at `/run/secrets/wireguard_private_key` with
`create_host_path: false`, never through an environment.

**Why.** In gluetun's environment the key would be every inspect reader's,
the gateway's Dozzle through the agent among them, and it is the one secret
here that is an account elsewhere, the provider's. gluetun v3.41.3 reads
each setting from its secret files, then its config files, then its
environment, the first holding a value winning (`cmd/gluetun/main.go` and
`sources/secrets/reader.go`, gosettings' `internal/parse/get.go`).
`WIREGUARD_PRIVATE_KEY_SECRETFILE`, set to the image's own default, names
the file.

The image declares `WIREGUARD_PRIVATE_KEY` empty, so inspect always lists
the name. A value is what travels. Nothing sees a change in a file a
container binds, so `host-prep.sh` rewrites the file only when the key
differs, by a rename, and every `up` restarts gluetun when it started before
the file's date (`stack_stale`, tools/podman.sh), its members with it, as
their units require its.

`validate.sh` fails the key in any service's environment, under any name. It
also fails a bind of the file other than gluetun's read-only one, and
another service mounting it, a directory above it or gluetun's mounts.
`smoke.sh` checks the file's owner, mode and content against `.env` and
every container's environment, and that gluetun started after the file last
changed.

**What a naive change would break.** The key back in an environment is every
inspect reader's, the gateway's Dozzle's included. Without the restart, a
changed key reaches gluetun only when something else restarts it. `make up`,
`make update` and `make restart` skip the host step, so they refuse while
the file is missing, rather than let systemd stop gluetun and fail to start
it again.

### The provider's preshared key, where it gives one, mixed into gluetun's tunnel (2026-12-01)

`.env`'s `WIREGUARD_PRESHARED_KEY` is written by `host-prep.sh` to
`/etc/selfhost-media/wireguard_preshared_key`, root's and 0600 and empty
while `.env` has none, and bound read-only as
`WIREGUARD_PRESHARED_KEY_SECRETFILE`.

**Why.** WireGuard's handshake rests on Curve25519, which a quantum computer
would break, and a recording of today's tunnel would then be readable. A
preshared key mixed into every handshake (Noise IKpsk2) keeps it unreadable
while the key stays secret. AirVPN gives one with its configurations.
Mullvad and ProtonVPN give none, and Mullvad's own post-quantum tunnels need
its app, which gluetun cannot stand in for. The file is always there, so the
bind needs no condition, and `make smoke` notes a tunnel without one.

**What a naive change would break.** Passing it as `WIREGUARD_PRESHARED_KEY`
in gluetun's environment: container inspect hands it to whoever reads the
API. Removing the empty file: Podman refuses to create gluetun.

### Mullvad's device registered from the VM, by a key made there (2026-12-15)

With `VPN_SERVICE_PROVIDER=mullvad` and no `WIREGUARD_PRIVATE_KEY`, the
`vpn` step (`scripts/mullvad.sh`) makes an X25519 key with openssl and
registers its public half through Mullvad's API, `POST /auth/v1/token` then
`POST /accounts/v1/devices`, the calls Mullvad's own app makes (`mullvad-api`
in mullvadvpn-app). It writes the key with the device's IPv4 address to
`.env`. The account number comes from a terminal or `MULLVAD_ACCOUNT`, and is
kept nowhere. The step then holds `SERVER_COUNTRIES` and `SERVER_CITIES` to
the relay list gluetun's own updater reads, `/www/relays/all/`
(`provider/mullvad/updater/api.go` at v3.41.3), and `WIREGUARD_ENDPOINT_PORT`
to the WireGuard port ranges of `/app/v1/relays`.

**Why.** Copying a key and an address from Mullvad's configuration page was
the one part of the install done by hand, and that page makes the key in a
browser. Made here, the private key never leaves the VM, and the address is
the one Mullvad gave that key, which a hand copy can mismatch. The account
number signs in to the account and manages its devices, while gluetun needs
the key alone, so the number is not stored. A selection that matches no
relay leaves gluetun looking for a server without end, so the step names it
before the stack starts. Mullvad's lists are only noted when they do not
load, so a reload never stops on Mullvad's API alone. A device that cannot be
written to `.env` is removed again, rather than left holding a place in the
account's limit.

**What a naive change would break.** Storing the account number in `.env`:
any copy of `.env` would hand over the account. Registering again whenever
`.env` holds a key: the step cannot tell a key's device is gone without the
account, and each run would add a device. Passing the number or the key to
curl or openssl as an argument: every local account reads command lines in
`/proc`. Matching the selection against `/app/v1/relays`' location codes
rather than `/www/relays/all/`'s names: gluetun matches the names that list
gives, in any case (`storage/filter.go`).

### `VPN_ENDPOINT_PORT` held to the port gluetun dials (2026-12-15)

While `WIREGUARD_ENDPOINT_PORT` is empty, `validate.sh` fails a
`VPN_ENDPOINT_PORT` other than the port gluetun v3.41.3 dials for the
provider (`provider/*/connection.go`): 51820 for Mullvad, ProtonVPN, NordVPN,
Surfshark and FastestVPN, 1637 for AirVPN, 58237 for IVPN and 1194 for
Windscribe. It fails a provider gluetun takes no WireGuard from
(`settings/provider.go`), a key that is not 32 bytes of base64 and an IPv6
address in `WIREGUARD_ADDRESSES`, which gluetun refuses while `media_vpn`
has no IPv6 (`settings/wireguard.go`).

**Why.** The VM's firewall lets the VPN bridge send `VPN_ENDPOINT_PORT` and
nothing else. With any other, every handshake is dropped, and gluetun only
times out (docs/05-operations.md). Each of the rest stops gluetun at its
start, after the install has gone past the point of asking.

**What a naive change would break.** Moving gluetun's pin without reading
each `connection.go` again: a provider whose port moved would be held to the
old one, and the firewall would drop its tunnel.

### The tunnel leaves from Mullvad's own servers in Sweden (2026-12-15)

`.env.example` sets `SERVER_COUNTRIES=Sweden`, leaves `SERVER_CITIES` empty
and sets `OWNED_ONLY=on`, which gluetun v3.41.3 keeps for Mullvad alone
(`settings/serverselection.go`) and reads against each relay's `owned` field
(`storage/filter.go`). On 2026-12-15 Mullvad's relay list held 38 WireGuard
relays in Sweden, every one of them owned, with 31 active across Stockholm,
Malmö and Gothenburg. `validate.sh` fails `OWNED_ONLY=on` with another
provider, and the `vpn` step counts only owned relays while it is on.

**Why.** Mullvad VPN AB is Swedish, so Swedish law reaches the company
wherever its servers stand. A server in Sweden adds no second country's law
over the hardware, while one abroad adds that country's powers to seize it or
compel its host. Swedish police came to Mullvad with a warrant in April 2023
and left with nothing, as it keeps no record of use. An owned server is
Mullvad's own hardware, where a rented one is a hosting company's, whose
staff hold it. Every relay boots from RAM, so a seized one holds no disk to
read. Sweden's 31 active owned relays are the largest owned pool, against 14
in Germany, the next, so gluetun has servers to fail over to, and an empty
`SERVER_CITIES` gives it all three cities. The Netherlands, the earlier
choice, rented 5 of its 13. In Australia, where the household is, Mullvad
owns none of its 23, and the Assistance and Access Act 2018 can compel a host
there to help. The tunnel carries the download clients, the indexers and
Dispatcharr's sources, so the round trip to Europe slows downloads and the
start of a live channel, and touches nothing Jellyfin plays from the library.

**What a naive change would break.** Choosing a nearer country for speed with
`OWNED_ONLY` on: where Mullvad owns nothing, gluetun finds no server and
waits without end, which the `vpn` step fails first. Turning `OWNED_ONLY` off
there puts the tunnel on a host's hardware under that country's law. Naming
one city: gluetun has 15 relays or fewer to fall back on. Keeping
`OWNED_ONLY=on` with another provider: gluetun refuses to start. Moving
gluetun's pin without reading `storage/filter.go` again: a release that
renamed the field would drop the filter without a word.

## Networks and the firewall

### Five networks, four egress classes (2026-10-08)

**Why.** Each container gets the least that works: tunnel, internet-only,
none, internal. `media_ingress` exists because a container must sit on a
non-internal network to publish a port, and Jellystat and qui need to
publish and nothing more. Homarr publishes there too, and reaches nothing
but the Pi's 443, by the one exception its own section records.

**What a naive change would break.** Putting everything on one network gives
every container the egress of the most demanding one.

### Direct egress reaches no LAN address but `DNS_SERVERS` (2026-10-08)

**Why.** The most exposed services (Jellyfin, Seerr) then cannot reach the
NAS, the router, Proxmox or the Pi's recovery tools.

**What a naive change would break.** Allowing the LAN "for convenience"
makes a compromised Jellyfin a foothold on the whole house.

### `podman0` held to `media_direct`'s rule, and to no container (2026-11-27)

`podman0` may send DNS to `DNS_SERVERS` and anything to the public internet,
never to a private address. Nothing leaves it but out of `LAN_IF`.

**Why.** The bridge of the engine's own default network carries what is not
the stack's: an ad hoc run, for troubleshooting. Accepted whole both ways,
it would be the one way out of the VM that only Proxmox's firewall held: a
container on such a bridge opened the Pi's 22, 80, 443 and 3128, a
television's 8080 and Homarr's own address, where one on `media_direct`
opened none of them (section 8).

`iifname podman0 oifname LAN_IF` accepts DNS to `@resolvers`, drops
`@private` and accepts the rest, as `media_direct`'s rules do, with no
exception to the Pi's 443, since nothing there signs in. All else it sends
is dropped, so it reaches no container by address, and the undeclared-bridge
drop takes new connections into it. Its DNAT'd connections are the
published-port drop's. With the rule in place, such a container reached the
internet and the Pi's 53, and nothing else.

On apps/ and personal/, rootless, an ad hoc `podman run` as the account
leaves as the account's own sockets, which each VM's output chain holds to
DNS and the web. `validate.sh` holds this rule in place (section 3,
invariant 12).

**What a naive change would break.** Accepting `podman0` whole again hands a
container started by hand every host in the house, Proxmox's firewall the
one thing in its way. Dropping it whole leaves a troubleshooting container
no internet.

### Fixed addresses outside each network's dynamic range (2026-10-08)

**Why.** The firewall's two address-keyed exceptions (Jellyfin's
`172.30.1.96` on `media_direct` and Homarr's `172.30.2.75` on
`media_ingress`, each to the Pi's 443) must not fall to another container.
`--ip-range` keeps Podman's own assignments in the upper half. `validate.sh`
ties each fixed address to the firewall, as a whole address its template
names, and each address in `172.30.0.0/16` the firewall names to a service
that fixes it.

It reads the second from nft's own listing of the rendered file, loaded in a
scratch namespace, and takes what nft lists there as an address, a prefix or
a range: `172.30.1.53/32`, `2887647541` and `0xac1e0135` are all
`172.30.1.53`, and a prefix or a range counts address by address.

It does not read a raw payload match, such as `@nh,96,32 0xac1e0135`, which
nft lists as a bare integer. A span holding the whole of `172.30.0.0/16`, as
the private set's `172.16.0.0/12` does, singles out no container and is not
compared, so a rule that opened the Pi to every container that way would
pass it. Where nft cannot load the file there, it says the comparison was
not made.

**What a naive change would break.** A fixed address inside the range can be
handed to the first container that starts. An exception left behind by a
service that is gone passes to the next one fixed at its address.

### Bridges accepted by name (2026-10-08)

The forward chain accepts the stack's bridges by name and drops any other
bridge.

**Why.** The networks are declared with their bridge names pinned, so the
firewall can name each one.

**What a naive change would break.** A `br-*` wildcard trusts whatever the
engine creates next.

### Published ports admitted by `ct status dnat` from `@pi` (2026-10-08)

Published ports are admitted by `ct status dnat` from `@pi`, not by a port
list, and every other DNAT'd connection is dropped after the LAN's.

**Why.** Every published port is covered, including one added later, and
there is nothing to keep in step. A container that opens a port at
`VM_MEDIA_HOST` is DNAT'd too and forwarded from its own bridge to the
app's, and netavark drops nothing between networks (the estate's
docs/podman.md). Without the drop, Jellyfin's address opened Homarr's 7575,
and Homarr's opened Jellyfin's 8096 and Sonarr's 8989 through gluetun, round
the gateway's forward authentication (section 8).

So once the Pi's connections are accepted and the rest of the LAN's dropped,
`ct status dnat counter drop` takes what is left, `podman0`'s included.
Nothing here needs a published port from inside: every service is given
another's name on `media_apps`, or loopback in gluetun's namespace. The
stack files, the templates, `dashboard.yaml` and docs/02-install.md use
these throughout, and docs/03-services.md lists them whole.

The VM's own connections (`smoke.sh`, `homarr.sh`, `jellyfin-sso.sh`, the
health checks) never cross the forward chain. `firewall.sh` refuses to keep
a ruleset without the drop below the Pi's accept, unconditional, with
nothing but its counter before the verdict. `validate.sh` fails it:

- missing
- narrowed by an interface, a connection state or a source
- ahead of the Pi's accept, where it would take the Pi's connections too
- behind any accept but one of replies and the LAN's.

`smoke.sh` probes every published port from each network with a way out, and
from `podman0`.

**What a naive change would break.** A port list drifts, and the drift is a
port open to the LAN. Without the drop, a compromised container reaches
every other app without Authentik. A service given `VM_MEDIA_HOST` and a
port for another meets the drop, and is to be given the name.

### The gateway drops WireGuard peers to `VM_MEDIA_HOST`, SSH included (2026-10-08)

**Why.** The VM cannot tell a peer from Traefik, so only the Pi can make
peers go through `chain-admin`. Bazarr ships with no login, and Tdarr
shipped with its own off until 3.00.00. `ssh_from` admits `PI_LAN_IP`, so a
peer masqueraded to it would reach sshd with a key on a phone and no second
factor. The gateway drops peers to every private address and SSH with them
(the gateway's docs/decisions.md).

**What a naive change would break.** Without it, a peer reaches this VM's
sshd as the Pi, and anything whose login is off around Authentik.

### `firewall.sh --check` compares the live table and what the next boot loads (2026-10-08)

It loads the table from `.env` beside the live one in a scratch namespace
and compares the two. It also checks what the next boot loads:
`/etc/nftables.conf`, `nftables.service` enabled and its drop-in.

**Why.** Comparing files alone reports a table with a rule deleted as
correct, and a re-run then leaves the rule deleted. The live table and the
file alone pass a disabled unit and a missing drop-in, which only the end of
a kept apply writes, so an apply cut short after installing the file, or
`systemctl disable nftables`, would read as nothing to do until a reboot
loaded no table.

A run that finds only the unit or its drop-in missing writes them without
asking for `keep`: the table in force and `/etc/nftables.conf` are already
what `.env` renders. A stale `/etc/nftables.conf` beside a correct table is
applied and kept like any other change, prompt and all.

**What a naive change would break.** Reverting to a file comparison makes
the check unable to see live drift. Leaving the unit and the drop-in out of
it passes a VM whose next boot opens every published port to the LAN.

### Networks, accounts, devices and mounts live in `validate.sh`'s tables (2026-12-25)

`NETWORKS`, `AS_ROOT`, `WRITABLE`, `DEVICES`, `GPU`, `MOUNTS` and `NAMED` hold
what each service has today, and `validate.sh` fails a service that has more.
A service's own folder in `CONFIG_ROOT`, the data tree and `config/static`
read-only need no row.

**Why.** The apps VM's checks refused each of these and this VM's did not, so a
service moved onto `media_direct`, run as root or given another app's folder
passed. An exception is a row, made here alone.

**What a naive change would break.** An exception made by loosening the check
covers every service.

### `validate.sh` reads the firewall's shape, and holds the rendered file to its one table (2026-10-10)

**Why.** Judging only that the template parses, and reading only the
addresses exceptions are keyed to, would leave an edit that lets the LAN or
SSH in to meet Proxmox's firewall alone. 51 crafted templates, each a fresh
copy with one change, each fail it by their own line, among them the input
chain's policy accept, SSH from the whole LAN, the LAN's drop, the
published-port drop and every way-out drop removed, the default bridge
accepted whole, a second table and a `flush ruleset` (section 8).

It reads the table as nft lists it from a scratch load (section 3, invariant
12), each network held to its class in section 2. An exception to the Pi's
443 must name its sources as plain addresses, which the invariants tie to
the services that fix them. The rendered file is read statement by
statement, as nft's scanner reads it, since nft lists no trace of a flush or
a delete. The tables nft makes of it in an empty namespace are listed too.

A jump, a goto, a queue, a verdict map, a third chain or a named set of
interfaces fails rather than passing unread, and a network `MEDIA_NETWORKS`
adds fails until the check gives it a class.

**What a naive change would break.** Reading the syntax alone passes an edit
that opens the LAN or SSH. Reading only what nft lists passes a flush of
netavark's table.

### `nftables.service` stops by deleting this table only (2026-10-08)

**Why.** Debian's unit stops with `nft flush ruleset`, which also empties
netavark's table: `systemctl restart nftables` would cut every container off
until `podman network reload --all` wrote it again (observed on Podman
5.4.2).

**What a naive change would break.** Removing the drop-in turns a routine
restart into an outage.

## Containers and the stack

### `PUID` 2000, a service account, by default (2026-10-08)

**Why.** 1000 is usually the admin's own login, and every file the
containers write would be theirs. `host-prep.sh` creates the account with no
login and no home.

**What a naive change would break.** Using the admin's ID makes a container
compromise write as the admin.

### `host-prep.sh` walks the data tree by file descriptor, never through a link (2026-10-08)

**Why.** The stack's account writes in the folders the apps use, and owned
every directory under `DATA_ROOT` on a host installed before 2026-12-19, so
a container that mounts one can put a link in place of an entry there.
Root's `install -d`, `chown` and `chmod` by path would follow the link and
give its target the walk's owner and mode, writable by the stack's group, on
the next `make reload`. Each component is opened beneath the one before with
`O_NOFOLLOW`. A link or a file is passed by with nothing changed through it,
and the script fails, naming it, once the rest of the tree has its owners
(the section below).

A test with `-L` in front would lose the race to a container exchanging the
entry between the test and the change: with `renameat2(RENAME_EXCHANGE)` in
a loop, a root-owned directory was re-owned in 18 of 40 runs by path and in
none by descriptor.

**What a naive change would break.** Going back to changing the tree by
path, or guarding it with a test, turns a compromised container into
ownership of any directory on the VM.

### `CONFIG_ROOT` is root's above each app's folder (2026-12-19)

`CONFIG_ROOT` is root's, group `PGID`, at mode 750, as is each folder in it
above an app's folder: `decluttarr`, `janitorr`, `tdarr` and `rendered`.
Each folder a container mounts is the stack's account's, `rendered`'s five
at 700, `.empty` at 555 and the rest at 750. `host-prep.sh` makes the tree
and gives each folder its owner by file descriptor, as it does the data
tree's (the section above), so a host installed before takes this at its
next `make reload`. `restore.sh` makes `CONFIG_ROOT` root's before it
unpacks a backup into it.

**Why.** Podman follows a link at a bind mount's source, so whoever can
write the folder that holds a service's source can send that service any
folder on the VM at its next start. A container run as `PUID` renamed a
folder another bound and put a link to a host folder in its place, and the
other then read the host folder's file (docs/records.md, under the config
tree's owners). `config-render` mounts `rendered` and writes as `PUID`, so
it could have put any folder, `/etc` among them, where Unpackerr,
Decluttarr, Janitorr, slskd or soularr read their configuration. The stack's
account owned `CONFIG_ROOT` and the four folders, and `host-prep.sh` gave
them their owners by path, so a link put there by a process running as that
account would have handed its target to the account at the next
`make reload`. With them root's, neither `config-render` nor that account
can put a link there. Group `PGID` lets what reads the tree as `PUID` still
read it, as Homarr's step does to learn where its onboarding stands.

Each folder is opened beneath the one before with `O_NOFOLLOW`. A link or a
file in a folder's place is passed by with nothing changed through it, and
the walk goes on, so every other folder still gets its owner before
`host-prep.sh` fails, naming each. Stopping at the first would leave each
folder after it the account's on a host installed before, open to the next
link.

`validate.sh` fails a service that mounts `CONFIG_ROOT` or a folder above an
app's, but `config-render`'s `rendered`, or a folder whose parent the
stack's account owns. It fails `RENDER_TREES` unless it names the folders
`media_dirs` makes in `rendered`, as `config-render` can make none.
`make smoke` fails while `CONFIG_ROOT` or a folder above an app's is not
root's at 750, or an app's folder is a link.

**What a naive change would break.** Giving `CONFIG_ROOT` or a folder above
an app's back to the account, or mounting one into a service, lets the
account or that service send another service any folder on the VM. Giving
the tree its owners by path again hands that folder to the account at the
next `make reload`. A new rendered tree without its folder in `media_dirs`
stops `config-render` with "Permission denied", and `validate.sh` before it.
A folder nested deeper in `media_dirs` takes root's folders above it from
the walk alone.

### `DATA_ROOT` is root's down to each folder a service mounts (2026-12-19)

`DATA_ROOT` is root's, group `PGID`, at mode 2755. Each folder below it
that holds another `media_dirs` names is root's at 3775, setgid and
sticky: `media`, `torrents`, `usenet`, `usenet/complete` and `soulseek`.
Each folder below those that holds none, such as `torrents/aurral` or
`media/music`, is root's at 2775. `transcode` and `recordings` are
`PUID`'s at 2775. `host-prep.sh` gives each its owner by file descriptor,
as it does the config tree's (the section above), so a host installed
before takes this at its next `make reload`. Sonarr, Radarr, Lidarr,
Bookshelf and Janitorr mount `DATA_ROOT` whole, and each has
`CONFIG_ROOT/.empty` bound read-only over `transcode`.

**Why.** Podman follows a link at a bind mount's source (the section
above). The stack's account owned all of `DATA_ROOT`, and those five write
in it as that account. One could rename `transcode` and put a link in its
place. Tdarr's start owns all of `/temp` as root
(`/etc/cont-init.d/01-setup-perms` at 3.14.00), so at its next start it
gave the link's target, and all in it, to the account: a root-owned folder
went to `PUID` in a test (docs/records.md, under the data tree's owners).
With `/etc` there, the account would own the VM. With `DATA_ROOT` closed
to the group, nothing but root can rename an entry in it. The sticky bit
lets the apps make and remove their own entries in a folder that holds
others, such as an uncategorised torrent, a SABnzbd job or Janitorr's
`leaving-soon`, but not rename root's folders there. Root's folders below
those are writable by the group, so the apps' files still go in, and
imports stay hardlinks and atomic moves. `transcode` and `recordings` stay
the account's because Tdarr's and Dispatcharr's starts give them back to
it, and `DATA_ROOT` alone holds them in place.

Tdarr's start owns `/temp` by path, with `find -exec chown`, and a chown by
path follows a link. A service writing `transcode` as Tdarr started could
swap an entry `find` had listed for a link to a folder Tdarr mounts. In a
test race, Tdarr's seventh start handed `media` to `PUID`, which could then
rename root's folders in it. With `.empty` over `transcode`, no service but
Tdarr writes there, and Tdarr's own processes are stopped while its start
runs.

`validate.sh` fails a service that mounts a folder in `DATA_ROOT` that
`media_dirs` neither names nor holds, and a service but Tdarr that sees
`transcode` without `.empty` read-only over it. `make smoke` fails while
`DATA_ROOT` or a folder that holds another is not root's at its mode, a
folder below those is not root's at 2775, or a folder `media_dirs` names
is missing or a link.

**What a naive change would break.** Giving a folder that holds another
back to the account lets the account rename root's folders in it, and so
send a service any folder on the VM. An image whose start gives its mounts
to `PUID` does the same if it mounts one: `make smoke` names the folder,
and `make reload` gives it back to root. A mount of a folder `media_dirs`
does not name sits where an app could rename it. Dropping `.empty` over
`transcode` lets that service race Tdarr's start. In a sticky folder, an
operator in the group `PGID` removes an app's entry with sudo alone.

### Root reads and writes in an app's folder by file descriptor, never through a link (2026-12-19)

Where a script running as root reads a file in an app's folder or makes one
there, it opens `CONFIG_ROOT` and then each folder beneath the one before
with `O_NOFOLLOW`, and the file with `O_NOFOLLOW` too. A file is read only
if it is then a regular file, to the size it had then and no more than
64 MiB. A file is made under a name that must not exist, with `O_EXCL`, and
renamed into place within its folder, and its owner and mode are set on what
was opened. So the `env` step reads the keys it adopts from the \*arrs',
qBittorrent's and SABnzbd's settings, the `firstrun` step reads Seerr's and
Bazarr's, `dispatcharr-db.sh` makes Django's secret or hands it to `PUID`,
and `restore.sh` puts each snapshot back, making any folder `config.tar`
lacks as `cp` made it. `seed.sh` opens the folders it seeds without
following a link, and reads only a regular file there. A link, a file in a
folder's place or a FIFO stops the step, naming the path, with nothing read
or changed through it.

The reads go through `../tools/nofollow.py`, which the gateway's scripts
share (the estate's docs/decisions.md, Root opens a container's files
without following a link).

**Why.** Each app's account owns all below its folder, and Dispatcharr's web
writes there as root in its container, so a compromised app can put a link
or a FIFO where root reads or writes, and root, by path, follows it.
`dispatcharr-db.sh` wrote Django's secret through a link put at `jwt.new`
and then set mode 600 through `jwt`, so a link there to a host file had that
file's text replaced and its mode set to 600. The `env` and `firstrun` steps
read whatever file a link named, into `.env` where its text had a key's
form, a FIFO held either step until it was killed, and a link to `/dev/zero`
ran the read out of memory (section 8). `cp -a` refuses to copy a folder
over a link but writes through one at a file's name, so the restore was safe
only while an archive held nothing where a snapshot goes, as `backup.sh`
ensures. Placing each by descriptor does not rest on that.

**What a naive change would break.** Reading or writing an app's file by
path again, or guarding the path with a test first, lets a compromised app
have root read a host file into `.env`, hang a step, or overwrite a host
file and change its mode. Making a file without `O_EXCL` writes through a
link put at its name. Setting a mode by path after a rename follows a link
swapped in after it.

### Every service drops `ALL` and adds back what its start needs (2026-12-19)

Every service drops `ALL` and adds back only what a run of its start,
with every other capability gone, showed it needs:

| Service | Adds back |
|---|---|
| The nine on the stacks' `lsio-caps`, linuxserver's images and Bookshelf | `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `KILL`, `SETGID`, `SETUID` |
| Dispatcharr and Tdarr | `CHOWN`, `DAC_OVERRIDE`, `KILL`, `SETGID`, `SETUID` |
| Homarr | `CHOWN`, `DAC_OVERRIDE`, `SETGID`, `SETUID` |
| Profilarr | `CHOWN`, `DAC_OVERRIDE`, `SETGID`, `SETUID` |
| gluetun | `NET_ADMIN`, `NET_BIND_SERVICE` |

The rest add none, Jellystat among them, root in its image for good. A
service run as `PUID` holds no capability anyway. gluetun's two are for
its firewall, routes and tunnel, and for its DNS on 53.

**Why.** Each set is what an init needs to chown `/config` and become
`PUID`, and every one passes its health check under it. A root process
with the engine's set reads and writes any file in its mounts whatever its
mode and becomes any user, so a compromise of Jellystat, root for good, or
of an init held all of that. `KILL` lets Dispatcharr's and Tdarr's stop
signal what they started as `PUID`: without it Dispatcharr took 10 seconds
to stop rather than 3. Neither needed `FOWNER`, and Profilarr needs only
to read `PUID`'s folders as it takes them (docs/records.md, under
capabilities). `NET_RAW` is the notable absence: nothing may craft packets
on a shared bridge or in the namespace.

Every set here is part of the engine's default set. `DAC_READ_SEARCH`
would serve Profilarr too, but the default leaves it out: with it,
`open_by_handle_at` opens any file on a filesystem that one of the
container's mounts comes from, outside that mount. That was 2014's Shocker
escape, from a Docker whose default set held it.

gluetun is root in a namespace of its own, and with no DAC capability it
keeps to its files' modes, which takes three things of the stack. Its server
list, the provider's servers and their WireGuard keys, which choose where
the tunnel goes, is in `/var/lib/selfhost-media/gluetun`, root's at mode
700, which `host-prep.sh` makes. In a folder of `CONFIG_ROOT`, which the
stack's account owns, gluetun could not read it, and that account could swap
a list in. gluetun rebuilds the list from its image and its updater, so no
backup carries it. A host installed before keeps `CONFIG_ROOT/gluetun`,
which nothing reads now, in its backups until it is removed. `/tmp/gluetun`
is a tmpfs made in advance, as gluetun makes that folder at mode 644, which
root with no DAC capability cannot enter. Its `PUID` and `PGID` are 0, as
gluetun gives what it writes there to them, which takes `CHOWN` for anyone
else.

`validate.sh` holds each service to its row, in its table `HELD`. It fails
a service that does not drop `ALL`, that adds a capability its row does
not name or that lacks one its row names, in any spelling the engine
reads. It fails gluetun's list bound from anywhere but its folder, and any
other service that mounts that folder. `make up`, `restart` and `update`
stop, naming `make reload`, while the folder is missing.

**What a naive change would break.** Docker's default set holds
`NET_RAW`, which is ARP spoofing on `media_apps`: from a root container
with that set `arping` went out, and without `NET_RAW` it was refused its
socket, while `chown` and a change of user still worked.
A new release that needs one more capability fails at the step that needs
it, with "Operation not permitted" or "Permission denied" in its log. Find
it with a run of the new image with every other capability dropped, and
add that alone, to the stack and to `HELD`. Swapping `DAC_OVERRIDE` for
`DAC_READ_SEARCH`, which reads as the narrower, hands a container that way
out. Binding gluetun's list from `CONFIG_ROOT` again stops gluetun at its
first start, unable to read `servers.json`. Without the tmpfs, or with
another `PUID`, it logs an error each time it writes its public address.

### Every service has a PID limit of 2048 (2026-11-16)

The limit counts processes and threads together and comes from each stack
file's `x-hardening`, and on `config-render`. `validate.sh` fails a service
without a limit from 1 to 2048.

**Why.** Podman's default of 2048 is a setting a host may change
(`pids_limit`, containers.conf(5)), so without the stacks' own a fork bomb
or a thread leak in one container could take every process the VM can start.
Measured with each image at rest on a test host with 4 vCPUs, Dispatcharr
ran 65, the most in the estate, its database, cache, uWSGI, Daphne and
Celery then in one container. Tdarr ran 56, Jellyfin 29, Sonarr 25, Seerr 22,
qBittorrent 20 and Homarr 20. FlareSolverr ran 7, and 128 while it loaded a
page, the most seen at all. 2048 is sixteen times that. `media-health.timer`
names any container past `HEALTH_PIDS_PCT`, 75 per cent, of its limit.
Memory limits stay unset: no service's peak is measured on the VM, and a
transcode, a library scan or an import is where a limit under it would kill
one.

**What a naive change would break.** Removing a limit hands one container
the VM's whole process table. Lowering one under a service's peak fails its
forks and threads: ffmpeg's workers, a .NET thread pool, Postgres's
connections. Raise one only with its peak measured on the VM, recorded here.

### Images from GHCR, not `lscr.io` or Docker Hub (2026-10-08)

**Why.** `lscr.io` is a redirect in front of GHCR, one more service to be
up. Docker Hub limits anonymous pulls. Postgres and Profilarr V1 are
published only on Docker Hub.

**What a naive change would break.** A second registry path fails
independently of the first.

### Profile-aware configs rendered on every `up` (2026-10-08)

A one-shot `config-render` renders them, and carries the profiles of the
services that read them: `unpack`, `declutter`, `janitorr` and `soulseek`,
slskd's and soularr's. A file whose content has not changed is kept as it was,
so a reader restarts only when its own render changed (the section on renders
below).

**Why.** Decluttarr v2.2.0 skips an instance it was given that does not
answer, and reports it unreachable at every cycle until it does
(`src/utils/startup.py`, `retry_degraded_instances`), so its list must
follow `COMPOSE_PROFILES`. The renderer is the gateway's pattern: one list
of variables, and an unset one fails the render. Its unit is a oneshot that
stays active once its container has finished (tools/quadlet.py), which the
stack step's wait accepts, and each `up` runs it again (tools/stack.sh).
With their profiles it runs only beside one of them, and `smoke.sh` checks
it only then.

**What a naive change would break.** Listing every app always has Decluttarr
report each one whose profile is off as unreachable at every cycle, among any
that has really failed. Taking its profiles away renders for no reader
whenever all four are off.

### A service switched off or retired is stopped, and its unit removed, by every command that installs the units (2026-11-27)

**Why.** `tools/quadlet.py` renders the services `COMPOSE_PROFILES` enables
and no other, and the install (`stack_install`, tools/podman.sh) stops each
unit it finds that the render no longer holds, and removes its file and
environment, at `make up`, `make update`, `make restart` and `make reload`
alike. Its container goes with it, as each unit runs its container with
`--rm`.

**What a naive change would break.** Keeping the unit of a service switched
off makes the switch a change to the next render only, while the service
runs on, deleting on the configuration it last loaded.

### Every `up` restarts each running unit whose container started before the estate's Podman settings last changed (2026-11-27)

**Why.** A container takes its DNS servers, `DNS_SERVERS`, from
`dns_servers` in those settings as it is created, and no unit's file changes
with them, so nothing else would restart it while the firewall's DNS
exception follows the new value.

`stack.sh up`, which `make up`, `make update` and the stack step of
`make reload` run, restarts each running unit whose container started before
`/etc/containers/containers.conf.d/50-selfhost.conf` was last written, which
`host-prep.sh` writes only when it differs, and each that binds a secret file
under `/etc/selfhost-media` written since (`stack_stale`, tools/podman.sh). A
render that changed restarts its reader too (the section below).

**What a naive change would break.** Without it, a new `DNS_SERVERS` leaves
Jellyfin and Seerr forwarding DNS to a server the firewall then drops, with
every step passing. Restarting on every `up` restarts the namespace for
nothing.

### Every `up` restarts each running unit whose render changed after it started (2026-12-05)

`config-render` writes the configurations of Unpackerr, Decluttarr, Janitorr,
slskd and soularr under `CONFIG_ROOT/rendered` at each `up` that runs it, and
keeps a file whose content has not changed (`scripts/render.sh`). With
`STACK_RENDERED=1`, which `scripts/lib.sh` sets for this VM alone,
`stack.sh up` restarts each running unit that binds, read-only, a directory
under one named `rendered` that holds a file newer than the container's start
(`stack_stale`, tools/podman.sh).

**Why.** Each of the five reads its configuration as it starts, and no unit's
file changes with a key, a password or a profile in its render. So a reader
ran on with its old configuration until something else restarted it: a new
`SONARR_API_KEY` reached Unpackerr's render and not Unpackerr. Janitorr runs
on keys the `firstrun` step may replace (the section on Seerr's, Bazarr's and
Jellystat's keys), and each must reach it. The render keeps an unchanged file,
so its time is that of its last change, and an `up` that changes nothing
restarts nothing.

**What a naive change would break.** Restarting every reader at each `up`:
Unpackerr's extractions and Decluttarr's cycles are cut off for nothing.
Rewriting each file at every render: the same, since every file would then be
newer than its reader. Counting renders on every host: the gateway's Homepage
and the server of its `security.txt` read theirs as they change, and would
restart for nothing.

### The estate's Podman settings are a file of their own (2026-11-27)

`/etc/containers/containers.conf.d/50-selfhost.conf`, written whole by
`host-prep.sh` and only when it differs.

**Why.** Podman reads every file in `containers.conf.d` in order, so the
estate's keys need no file of the operator's, and the operator's settings, a
registry mirror in `registries.conf.d` say, sit in files nothing here
writes. Its keys are this stack's (section 3, invariant 6):

- the resolvers, `ping_group_range` and the unprivileged port floor in each
  container
- the journal for logs, with no event in it for each health check run (the
  estate's docs/decisions.md)
- netavark's nftables driver.

Written only when it differs, it restarts nothing on a run that changes
nothing (the section above).

**What a naive change would break.** Writing the estate's keys into a file
the operator edits loses one side's settings at the next run. Rewriting the
file on every run restarts every unit at every `up`.

### Heal, the backup, the drill and the smoke test are ordered `After=media.target` and require nothing (2026-11-27)

**Why.** Podman has no daemon to require, and `Requires=` of the target
would start a stack the operator stopped (`systemd.unit(5)`, systemd 257).
Ordered after it alone, a unit queued with the target at boot waits for the
stacks' start, which ends once each unit of theirs has started or failed to,
and with the stacks stopped each runs at its time: the smoke test then fails
naming what is down, and the backup, with `stats` or `iptv` on, as `stats`
is by default, fails by design, naming the server it could not dump
(docs/05-operations.md, Backups).

**What a naive change would break.** `Requires=media.target` starts every
stack at 03:15 after a `make down`. Dropping `After=` starts the smoke test
and the drill beside a stack still coming up at boot.

### Each scheduled unit's start job ends fifteen minutes after the unit's own bound (2026-10-09)

Its `JobTimeoutSec=` is the unit's own bound and fifteen minutes, and
`alert.sh` reports a start that never ran as one.

**Why.** A unit's `TimeoutStartSec=` runs once it starts, and one ordered
`After=` a start that never ends never does. That start is `media.target`'s,
which ends once each unit of the stacks has started or failed to, each
within its own `TimeoutStartSec=` (tools/quadlet.py), so the bound is a
backstop.

`JobTimeoutSec=` runs from the job's queueing, through the wait and the run
(`systemd.unit(5)`, `job_start_timer` in `src/core/job.c` at v257.13), so it
is written `5min 15min`, which systemd adds up. A job that ends `timeout` or
`dependency` triggers `OnFailure=` without the unit changing state
(`job_finish_and_invalidate`), and only a start resets `Result`
(`service.c`, `service_start`), so an alert on `Result` alone gives the
previous run's result.

`alert.sh` reads instead how the newest start job ended, from the manager's
own records (`JOB_RESULT=` under `_PID=1`), once `journalctl --sync` has had
journald write what it held. One that is `dependency` or `timeout`, written
after the unit last changed state, is reported as a start that never ran,
or, with the unit running, as one still starting, with each unit it pulls in
that is not active and its state as `systemctl status` gives it. Any other
record, or none, gives the unit's `Result`, and no alert carries a log line.

journald stamps a record as it writes it (`journald-server.c`), so the
comparison holds while journald keeps up with the manager. A start of the
stacks that hangs past it still costs the backup that night: its job ends at
2 h 15 min.

**What a naive change would break.** Dropping `JobTimeoutSec=` as covered by
`TimeoutStartSec=` leaves a start of the stacks that never ends holding the
four units while it lasts, reported by nothing. A job bound under the unit's
own ends runs that would pass, and alerts for them. Reporting `Result` alone
gives a cancelled start the previous run's result. Reading the newest record
without the comparison reports a unit that failed on its own after its job
ran out as never started.

Without `_PID=1` any local account can make a unit's own failure read as a
start that never ran, as `nobody` did. Without `--sync`, a record journald
had not yet written gave the previous run's result (section 8).

### Heal on a host timer, not a container (2026-10-08)

**Why.** Restarting containers needs root, and a container holding Podman's
socket is root on the host. Each member's unit requires gluetun's and is
part of it (tools/quadlet.py, from `depends_on: restart: true`), so systemd
restarts the members with gluetun. A member came back in gluetun's new
namespace after gluetun's container was killed, and after a `podman restart`
of it outside systemd, which its unit saw and answered (section 8).

Heal is the backstop for whatever else strands a member. It compares
namespace inodes and restarts only the stranded members' units, with any
member's unit systemd stopped restarting. A member stopped by hand is left,
and one whose profile is off has no unit to restart. A container no unit
runs, one started by hand into the namespace, is named and left, and heal
fails once the rest are restarted.

**What a naive change would break.** An "autoheal" container holds the
socket, which is root on the host. Doing nothing leaves members without a
network. Restarting every stopped member starts one its operator stopped.

### `check-tags.sh --json` is the Pi's contract (2026-10-23)

It prints one document on stdout: `repo`, `checked`, `min_age_days` and
`pins`, each pin's `name`, `ref`, `pin`, `status` (`update`, `waiting`,
`current`, `held`, `rebuilt` or `unverified`), `candidate`, `published`,
`major` and `note`. It exits 0 but for a usage error or a failure.
`--min-age DAYS` counts a newer release only once it was published DAYS days
ago.

**Why.** The gateway's admin dashboard shows which pins have an update at
least three days old: a timer on the Pi runs each directory's own script as
`--json --min-age 3` and merges the documents. Each status is the text
line's: a pin the text calls held is held, whatever is newer, and one with
nothing newer is current. Docker Hub dates a tag by its last push, from the
listing the script already reads. GHCR dates it by the OCI
`org.opencontainers.image.created` annotation on the index or its manifests,
else the image config's creation time. A plugin is dated by its GitHub
release's `published_at`. A release whose date cannot be read leaves the pin
unverified, never an update. The candidate is the newest release old enough,
at most ten dated per pin. With no option the script prints its text lines.

**What a naive change would break.** A renamed field, another status or
anything else on stdout breaks the Pi's merge for every directory. An
undated release shown as an update defeats the three days.

### `check-tags.sh` holds within a release line (2026-11-13)

Postgres is held at 19 and Profilarr at v1.

**Why.** As on the personal VM, a hold keeps a pin within its line: a
release in it is reported, and one beyond it is named as held, with the
newest and why. Postgres's major is a `pg_upgrade` once there is data.
Profilarr's V2 is published, and upstream calls it a closed beta.

**What a naive change would break.** Holding whole images hides security
patches within the line, such as a Postgres patch release with fixes for
index corruption.

### `make purge` and `make reinstall` remove what the install made, and install it again, as the gateway's do (2026-12-01)

Both run `../tools/reinstall.sh`.

**Why.** Everything the install made comes back from `.env` and the
checkout. The stack's units and environment, the schedule, the networks and
the volumes are made again, and `CONFIG_ROOT`'s apps start as on a first
install. So it all goes, after a backup the run drills, and only what the
checkout cannot make again, or makes again at a cost, stays:

- `.env`, the backups and the media library
- the keys beside the stack's environment, the VPN's and Dozzle's pairing
- the firewall, which keeps SSH reachable
- the images and the packages.

A run stopped part way is recorded, and the next goes on only from the
archive the first took.

**What a naive change would break.** Removing the account, the images or the
firewall: slow, and SSH could go with the firewall. A reinstall that backed
up again after a failed one would archive what that one left.

### `make reload` seeds a file an app has not yet written, as setup does (2026-12-01)

Its seed step runs `seed.sh` itself, which compares a file that exists and
writes one that does not.

**Why.** A profile turned on since the last run starts its app at the stack
step that follows, and SABnzbd's first start without its ini would take
qBittorrent's port. A file that exists is compared as before, and a
difference still stops the reload until `--converge` with the app stopped.

**What a naive change would break.** Running `--check` alone at a reload
again: a newly enabled SABnzbd starts on 8080.

### Setup goes on past a step the stack serves without (2026-12-25)

From `jellyfin` to `ollama`, `setup.sh` names a step that fails and goes on to
the timers and the first archive (docs/decisions.md at the root, One service
that cannot start costs itself alone). A reload does the same, but takes no
archive.

**Why.** Most of these steps rest on something outside the VM: Authentik,
GitHub, a Usenet indexer, a registry. Stopped at the first that failed, a VM
the household could already use had no heal, backup, smoke or alert timer, and
lacked every feature after it as well. The archive ends the setup because
`make smoke` fails without one from the last 27 hours, and the timer's first
is that night's. The Pi's `make proxmox-vm` takes 3 as an installed VM and
repeats what is left at its own end.

**What a naive change would break.** Stopping at `jellyfin`, for the wizard it
completes, which would hand Jellyfin to whoever opened it first, and for the key
most of these steps read. A run that stops there leaves the wizard as open, and
the VM without its timers. Its line at the run's end takes each step after it
again.

## Storage and backups

### One HDD for this VM, with the archives on a partition of their own (2026-11-07)

`DATA_ROOT` and `BACKUP_DEST` are two filesystems on the HDD passed whole to
the VM. The host's other HDD is the apps and personal VMs' thin pool, and
nothing here touches it. The host's weekly dump holds the OS disk alone, the
HDD marked `backup=0` (the gateway's docs/08-proxmox.md, section 12).

**Why.** The archives must not sit on the disk they protect, so they are on
the HDD, while `CONFIG_ROOT` is on the SSD: either disk's loss is recovered
from the other. They stay outside `DATA_ROOT`, which the \*arrs mount whole,
since an archive holds every app's keys. They stay outside `CONFIG_ROOT`
too, which `backup.sh` archives whole, or each archive would hold every
earlier one. `validate.sh` refuses `BACKUP_DEST` inside either. The dump
goes to storage off the SSD, never `local`, which is on it.

It is QEMU's own copy of the running VM, which the passed-through disk and
card do not stop, though the disk stops a Proxmox snapshot. So a lost SSD is
the VM restored from its dump with the newest archive over it, or without a
dump rebuilt from this repository and that archive (docs/01-proxmox.md,
section 4). `backup.sh` stages there and `restore.sh` unpacks there, never
in `/tmp`, which Debian 13 makes a tmpfs of half the VM's memory (systemd
257.13's `tmp.mount`, enabled by its package).

What a run killed outright leaves there, the next run removes (the lock's
section).

**What a naive change would break.** `BACKUP_DEST` under `DATA_ROOT` lets
every \*arr read every app's keys. On the SSD it dies with what it protects.
Scheduling Proxmox backups to `local` fills the host's root filesystem for a
copy on the same disk. A dump without the HDD's `backup=0` copies the whole
library every week. Unpacking in `/tmp` fails the drill and the restore once
an archive outgrows half the VM's memory, and holds it in RAM beside the
stack until then.

### The storage step partitions a blank disk alone (2026-12-10)

Setup's `storage` step gives a blank library disk two ext4 partitions:
`backup`, a fifth of the disk up to 200 GiB, and `media`, the rest, made
with `-T largefile -m 0`. A disk with a filesystem labelled `media`, ext4 or
XFS, is kept as it is. Any other disk is refused untouched. Each filesystem
is mounted by its label from `/etc/fstab`, and never over files on the VM's
own disk. Where the kernel declines sfdisk's re-read of the table,
`partx -a` hands it each partition.

**Why.** A script that erases a disk must be sure it holds nothing: `wipefs`
finds no signature on the disk or any partition, and it has no partitions.
A library worth keeping is adopted by a label someone sets, never guessed
from what the disk holds. A fifth up to 200 GiB keeps `BACKUP_KEEP`'s
archives and leaves a small disk room for both. A library is few, large
files, so an inode per MiB rather than per 16 KiB, and no blocks reserved
for root, who writes nothing there, give tens of GiB of a multi-terabyte
disk back. Labels hold when `/dev/sdX` changes between boots. The `partx`
fallback was found on kernel 6.18, whose loop devices took no partitions
from sfdisk's re-read (docs/records.md).

**What a naive change would break.** Partitioning a disk that is not blank
erases a library. Mounting over files hides them, and the stack seems to
have lost them. `/dev/sdb` in `fstab` mounts the wrong disk after a boot
that names the disks in another order.

### The library disk's mounts are `nofail` (2026-12-15)

`storage.sh` writes both of the library disk's lines in `/etc/fstab` with
`nofail`, and adds it to a line an earlier run wrote without it. Quadlet
gives each container a `RequiresMountsFor=` on every host path it binds, so
none that binds `DATA_ROOT` starts before the library is mounted.
`backup.sh` and `restore.sh` refuse a `BACKUP_DEST` whose filesystem
`fstab` mounts and is not mounted. `host-health.sh` fails any filesystem
`fstab` mounts at boot that is not mounted, which alerts.

**Why.** Without `nofail`, a disk missing or failed at boot holds up
`local-fs.target`, and about 90 seconds on the VM stops in emergency mode:
no SSH, no smoke test and no alert, with only the Proxmox console to reach
it. With it, the VM boots, and what needs the disk waits for it rather than
writing into the empty directory beneath the mount, on the 64 GiB OS disk.

**What a naive change would break.** `nofail` without the refusals lets a
night's archive land on the OS disk, and without the health check a VM that
booted without its library says nothing. Removing it brings emergency mode
back.

### One `/data` tree (2026-10-08)

The \*arrs and Janitorr mount it whole, with Tdarr's `transcode/` hidden
(the section on `DATA_ROOT`'s owners). qBittorrent, Unpackerr and qui see
`torrents/`, Jellyfin reads `media/` and Dispatcharr writes `recordings/`.

**Why.** `link` refuses to cross mounts, so two mounts of one filesystem are
two devices to it. One mount makes every import a hardlink or an atomic
move. The narrower mounts keep the download side out of the library and
Jellyfin read-only, and `validate.sh` holds them to it. It fails any other
mount of `DATA_ROOT` on qBittorrent and Unpackerr, and on Dispatcharr any
but `recordings/`. On Jellyfin it fails one that is writable or beyond
`media/`.

**What a naive change would break.** Mounting downloads and library
separately doubles every import's disk use without an error. A second mount
for the download side, or a writable one for Jellyfin, hands it the library.

### Dispatcharr's recordings are on the HDD (2026-11-30)

`DATA_ROOT/recordings` is mounted writable at `/data/recordings`,
Dispatcharr's only mount of `DATA_ROOT`, and is in no backup.

**Why.** Dispatcharr records to `/data/recordings`, fixed
(`apps/channels/tasks.py` at v0.35.0), inside the config tree it mounts at
`/data`, which is `CONFIG_ROOT` on the 64 GiB OS disk: a long recording
could fill the disk every database and the system share. Its init makes and
owns `/data/recordings` like its other data directories, and allows any of
them to be a mount of its own (`docker/init/03-init-dispatcharr.sh`, read),
so a mount of the HDD there is a layout upstream expects.

Only that directory, because Dispatcharr streams IPTV in the tunnel and has
no use for the library or the downloads: the narrowest mount is the one a
taken-over Dispatcharr damages least. It stays out of the backup, as the
library does: media, too large for a nightly copy and growing while a
recording runs. `host-prep.sh` makes it `PUID`'s and setgid, directly in
`DATA_ROOT`, where nothing but root can rename it (the section on
`DATA_ROOT`'s owners).

**What a naive change would break.** Dropping the mount sends recordings
back to the OS disk, where one long enough stops every database on the VM.
Mounting `DATA_ROOT` whole hands the library and the downloads to a service
that needs neither.

### One lock for `backup.sh`, the drill and `restore.sh` (2026-10-09)

`/run/selfhost-media/backup.lock` is taken before any working file is made.
Holding it, each removes what a run killed outright left in `BACKUP_DEST`,
by name and a link as a link. A backup waits up to an hour for it and a
drill half an hour. A restore refuses.

**Why.** A run ended by SIGKILL or a power cut runs no trap, and what it was
writing would stay for good, each taking room every later night needs:

- a backup's `.staging-*`, a copy of `CONFIG_ROOT`
- its `media-*.tar.gz.partial`
- a drill's or a restore's `.unpack-*`, a whole archive unpacked with every
  app's keys.

While the lock is held none of them is a live run's: every process that
inherited it holds it, so a `tar` outliving its killed script keeps the next
run waiting until it exits.

The timers can overlap: a backup still running at 04:40 on a Sunday meets
the drill, and `Persistent=true` starts both within twenty minutes of the
boot after a Sunday morning the VM was off (systemd.timer(5) at v257, with
`RandomizedDelaySec`). Refused, a drill would fail and alert for nothing,
and a backup would leave the night without an archive, for a drill or a
person's backup that takes minutes. So each waits up to half its unit's
`TimeoutStartSec`, saying so, then fails naming the lock. A drill that
waited takes the archive just written.

A restore is a person's, who can run it again, and refuses at once: one
queued behind another is never wanted. At its prompt it holds the lock too,
its `.unpack-*` in place. Neither script runs the other, and a restore's
checks run in its own process, so nothing waits on a lock it holds. The lock
is under `/run`, at 0700, as the gateway's `backup.sh` keeps its own: in
`/run/lock` any account can make the file first and hold it. Where it cannot
be made the run refuses, having written nothing.

**What a naive change would break.** Sweeping without the lock removes a
drill's `.unpack-*` from under it, or a backup's staging. A lock in
`/run/lock`, or in a file another account can open, lets that account hold
every backup off. A drill that refuses fails whenever the timers overlap. A
restore that waits begins again, prompt and all, once the one it queued
behind has finished. A wait past the unit's `TimeoutStartSec` ends in
systemd's stop instead, which names no lock.

### An unfinished restore is recorded (2026-11-29)

`/var/lib/selfhost-media/restore-unfinished` records it, and `backup.sh`
refuses while it stands.

**Why.** The gateway, the apps VM and the personal VM do the same.
`restore.sh` writes it before it moves `CONFIG_ROOT` aside, keeping the line
a failed restore left, and removes it once each database is loaded and the
stack started, whether or not every service then comes up. `make smoke` fails
while it stands.

**What a naive change would break.** Without it, the night after a failed
restore archives the half-restored tree as the newest, which the drill would
pass and the prune count. Left in place for a service that does not come up,
it stops every backup of a tree that is whole, and a second restore, which it
asks for, ends the same way.

### The archives go off the host, encrypted, once `BACKUP_OFFBOX_REMOTE` names a remote (2026-11-06)

`scripts/backup-push.sh`, the apps VM's design, runs as its own unit at
04:15, and `make backup-push` runs it by hand.

**Why.** The HDD is in the Proxmox host, which keeps no backup of its own,
so one host failure would take every \*arr database, Jellyfin's users and
history and Seerr's requests with the archives meant to restore them. The
push is its own unit, not a step of `backup.sh`, so a failed push never
fails or discards the backup. It is encrypted to `BACKUP_AGE_RECIPIENT` or
not sent at all, through a named rclone remote only, so no key reaches a
command line or the journal, with `copyto`, never `sync`. A key that can
delete is refused, by a probe each run writes and tries to delete. 04:15
follows the personal VM's push, 03:50 to 04:10, on the same uplink.

**What a naive change would break.** Folding the push into `backup.sh` turns
a network blip into a failed or discarded backup. `sync` instead of `copyto`
lets a wrong VM delete every copy. A key that can delete hands root on a
compromised VM the off-box copies too.

### A drill or a restore makes `BACKUP_DEST`, as `backup.sh` does (2026-10-10)

**Why.** On a VM rebuilt from nothing, a restore or a drill of an archive
fetched back comes before any backup, and both unpack beside the archives,
in `BACKUP_DEST`, which otherwise only a backup makes. Without it `mktemp`
fails and nothing runs (section 8).

**What a naive change would break.** Leaving it to `backup.sh` fails the
rebuild's first restore before it starts.

### A night whose recipient age refuses still writes its archive, with `.env`'s variable names alone, and fails (2026-10-10)

`validate.sh` checks the recipient's checksum.

**Why.** Under `set -e`, a recipient `age -r` refused (a character mistyped,
the private key's line pasted) would end the run with every database
snapshotted and nothing written: no archive that night, nor any night until
someone noticed. So the archive is written as with no recipient, and the run
fails once it is, naming why, so the timer's alert fires and the night is
kept. An age recipient is bech32, so `validate.sh` fails a mistyped
character or a private key's line before the timer meets it, as the personal
VM's does. An empty recipient stays allowed, and is noted at each run.

**What a naive change would break.** Encrypting under `set -e` again turns a
typo into nights without backups.

### The backup copies plain files live, and takes tar's exit 1 as a copy (2026-10-08)

**Why.** Stopping the stack nightly would take Jellyfin and the downloads
down for the length of the copy. A database read while it is written can
restore to something that does not open, so SQLite goes through its backup
API and Postgres through `pg_dump`. Every other file is taken as tar finds
it. GNU tar 1.35 exits 1 for a file that changed, shrank or went while it
read the tree, and, as this backup runs it, for nothing else
(`src/create.c`, `src/misc.c`, and observed of Debian 13's tar
1.35+dfsg-3.1).

It archives the rest, and a file that shrank as what it had read, padded
with zeros to the size it began with: a copy of no moment of that file, torn
as a file rewritten in place at its own size is torn, and taken with the
rest. `--warning=no-file-changed` hides the message and keeps the 1. 2 is a
failure, and fails the run.

Each app's account owns its tree and can swap a database there for a link,
and SQLite, given a path, follows one, so the snapshot step finds databases
by descriptor, never through a link, and keeps a copy only if SQLite opened
the very file it checked, by device and inode. `restore.sh` puts each copy
back by descriptor too (the section on root's reads and writes in an app's
folder).

**What a naive change would break.** Treating 1 as a failure fails every
night a writer overlaps the run, such as qBittorrent saving resume data or
Jellyfin's trickplay task, daily at 03:00 (`TrickplayImagesTask.cs`), and
that night has no archive at all. Checking a database by name and then
opening it by name would archive another app's database under the first's
name, for a restore to hand to the first (section 8).

## Jellyfin

### Jellyfin 12.4 (2026-11-06)

Pinned as `version-12.4ubu2604` and by the digest that tag names, so a new
build of 12.4 reaches the VM as the weekly digest refresh rather than
unseen.

**Why.** 10.11.11 lets any signed-in account read another's playlist by
naming that account's ID (`PlaylistsController.cs`,
`userId ?? User.GetUserId`). The fix, GHSA-9x85-gx46-6522, is in 12.x alone,
and there is no 10.11.12. linuxserver publishes 12.x with no plain release
tag, only a tag per build such as `12.4ubu2604-ls57`, and
`version-12.4ubu2604`, which follows the newest build of 12.4, so
`make update` still brings the weekly rebuilds in.

12.4 runs on .NET 10.0.14 with jellyfin-ffmpeg 8.1.3, as the same account
under the same capabilities and health check, and keeps its database in
`jellyfin/data/data/jellyfin.db`. It migrates that database one way:
10.11.11 started on 12's and failed its queries
(`no such column: b.ExtraIds`), so `make backup` comes before a move, and
its archive is the way back (docs/05-operations.md).

Jellyfin 12 turns legacy authorisation off as it upgrades
(`20260531160000_DisableLegacyAuthorization`), and then refuses
`X-Emby-Authorization`, `X-Emby-Token`, `X-MediaBrowser-Token`, `?api_key=`
and the `Emby` scheme. Every service here sends
`Authorization: MediaBrowser`, which it takes. Seerr before v3.5.0 signs a
person's Jellyfin device out with `X-Emby-Authorization`, so with Jellyfin
12 Seerr must be at v3.5.0 or later. The SSO plugin's build for 10.11 runs
on 12.4, and Intro Skipper runs its build for 12 (the plugin sections).

**What a naive change would break.** Going back to 10.11.11 brings the
playlist leak back and starts it on a database it cannot read. A `-ls` tag
holds one build, so the weekly rebuilds stop, and there is no plain `12.4`.
Moving the tag without `make backup` leaves no way back. Seerr before v3.5.0
with Jellyfin 12 leaves the person's device, and its token, in Jellyfin at
every sign-out from Seerr.

### Each sign-in secret is derived from `SSO_SEED`, the gateway's `MEDIA_SSO_SEED` (2026-12-04)

The `env` step derives `JELLYFIN_SSO_CLIENT_SECRET`,
`HOMARR_SSO_CLIENT_SECRET` and `QUI_SSO_CLIENT_SECRET`, each where empty,
from `SSO_SEED` (`../tools/sso-secret.py`), and asks for the seed on a
terminal while `.env` holds none. A secret already set is kept.

**Why.** The gateway derives its copy of each client's secret from the same
seed, as its decisions page says, so the seed is the one value copied to
this VM, once, however many clients it serves. Without the seed nothing here
needs the gateway to start: Jellyfin and qui keep their own logins, and
Homarr has none until it is set.

**What a naive change would break.** Failing the `env` step without the
seed fails a VM installed before the gateway.

### Jellyfin signs in through Authentik by the SSO plugin, and devices by Quick Connect (2026-10-08)

**Why.** Forward auth reaches browsers only. The plugin takes the Authentik
login, with the gateway's second factor, and Quick Connect lets a television
or phone app sign in from a session Authentik opened. Seerr signs in through
Jellyfin the same way. LDAP, the other option, is retired (the next
section).

The plugin also signs in through any other provider enabled on its page,
OpenID or SAML, by its name, and one without roles admits everyone its
identity provider does (`SSOController.cs`, `OidPost` and `SamlPost`), so
`jellyfin-sso.sh --check` fails any provider enabled there but `authentik`.

**What a naive change would break.** Returning to local Jellyfin accounts,
or to LDAP, makes the household's sign-in the one login in the house without
a second factor. A second provider on the plugin's page is a way in that
never meets Authentik.

### The LDAP outpost is retired (2026-10-03)

Its `ldap` profile, its fixed `172.30.1.53` and that address's exception to
the Pi's 443 went with it, rather than its provider and outpost being
declared in the gateway's blueprints.

**Why.** Its binds used the bare username, while single sign-on's accounts
are `sso-<username>`, so each person had two Jellyfin accounts. Its provider
and outpost were made by hand in Authentik, outside the gateway's
blueprints, so nothing declared, compared or restored them. A bind cannot
enrol a second factor: it carried none, or a TOTP code typed after the
password, on a television too. Browsers sign in through the SSO plugin and
devices by Quick Connect instead. The stacks render no unit for it, and
`make validate` fails a `COMPOSE_PROFILES` that still names `ldap`.

**What a naive change would break.** Bringing it back brings back two
accounts per person and a sign-in outside the blueprints and the second
factor. `validate.sh` fails `ldap` left in `COMPOSE_PROFILES`, naming the
replacement. It also fails `172.30.1.53` left in the firewall, where it
would pass to the next service fixed at it, in any notation nft lists as an
address, a prefix or a range short of the whole of `172.30.0.0/16`, though
not a raw payload match (the fixed-address section).

### The plugin is pinned by SHA-256 and installed from its release, not the catalogue (2026-10-08)

**Why.** It runs inside Jellyfin and decides who gets in. The catalogue
checks only an MD5 from a manifest the same party publishes.
`jellyfin-sso.sh` refuses a download that does not match. Release 4.0.0.4 is
built for Jellyfin 10.11 (`targetAbi` 10.11.0.0), and none for 12 yet.
Jellyfin loads a plugin whose target is no newer than its own version
(`PluginManager.cs`), and on 12.2 this one signed in, made, linked and
marked accounts as on 10.11.11 (section 8), so `check-tags.sh` compares
builds for 10.11 until one for 12 appears.

What is installed is held to a second pin on every run, one SHA-256 over
every assembly in its directory and every link there, each entry opened from
its directory without following a link or blocking (`plugin_assemblies`):
Jellyfin loads each `.dll` in the directory and reports the version the
assembly itself declares, so the file's presence and Jellyfin's own account
pass a build replaced in place. A check fails another build, and a converge
installs the pin again.

`jellyfin_plugin` in `scripts/lib.sh` sets the files' owner and modes in a
temporary directory only root reaches, then puts them in the plugins
directory as Jellyfin's account, from its parent: that account owns the
directory and whatever is planted in it, so a link planted there leads
nowhere it could not already write. A step that fails removes the
half-copied plugin and is reported, never followed by SET.

**What a naive change would break.** Installing from the catalogue takes
whatever the manifest says today, and the version then moves by itself.
Trusting the DLL's presence passes a same-version build Jellyfin's account
has written over it, and an assembly added beside it, for good (section 8).
Writing there as root follows a link Jellyfin plants: root moved the plugin
into `/etc`, stripped its tree of every permission for others and handed
`/usr/local` to Jellyfin's account (section 8).

Comparing only builds for the pinned Jellyfin's own line finds none for 12,
and `check-tags.sh` can then only say it could not query.

### `jellyfin-sso.sh` carries the plugin's links on every rewrite (2026-10-08)

**Why.** The plugin's Add replaces a provider's configuration whole,
`CanonicalLinks` included: the map from Authentik accounts to Jellyfin
users. A rotated secret was applied and a seeded link survived (section 8).

**What a naive change would break.** A plain rewrite unlinks every account,
and each person then signs in as a stranger.

### Every `sso-` account is the plugin's and refuses a password, and no linked account takes an empty one (2026-10-08)

The provider's `defaultProvider` names the plugin. `jellyfin-sso.sh --check`
fails any `sso-` account that names another provider, and any account linked
to Authentik that names another and has no password. A converge gives such
an account a random password before marking it, and gives one to each linked
account the plugin marked that has none. Whether an account has a password
is read from Jellyfin's database, and an account it cannot read fails
`--check`.

**Why.** Plugin 4.0.0.4 means each account it makes to name the plugin as
its authentication provider, `Jellyfin.Plugin.SSO_Auth.Api.SSOController`,
with a random password (`SSOController.cs`,
`CreateCanonicalLinkAndUserIfNotExist`). On Jellyfin 10.11.11 and 12.2
neither was saved: `CreateUserAsync` hands back a user detached from its
database context, and `Authenticate` reads the user again by ID before
saving it (`UserManager.cs`, where `GetUserById` is `AsNoTracking`). The
account was made with Jellyfin's default provider and no password, and
Jellyfin's own login accepted it with an empty password, around Authentik
and its second factor.

The plugin saves `DefaultProvider` at the end of every sign-in, so the
plugin's name there marks an account before its first sign-in returns.
Jellyfin has no provider of that name and refuses every password
(`InvalidAuthProvider`), while Quick Connect, which takes none, still signs
in.

The plugin also signs `sso-bob` in as any Jellyfin account of that name,
ignoring case (`GetUserByName`), and links it. An `sso-` account without the
mark is therefore a local one, which a converge and `--check` both fail by
name, or one the plugin linked before the mark, which a converge marks.

Jellyfin's dashboard undoes the mark. Its user page offers only enabled
providers, so Jellyfin's default is the one option, selected, and Save posts
it back (`Profile.tsx`). A rename there keeps the link, so the check looks
at every linked account, not at `sso-` names alone. Jellyfin sets a password
through the account's current provider, which for a marked account does
nothing (`InvalidAuthProvider.ChangePassword`). A converge therefore gives
the account Jellyfin's default provider for the moment it sets a random
password, then marks it again, the mark in a `finally` so that an error
between leaves it marked. Jellyfin signs out the account's devices as it
does (`UserController.UpdateUserPassword`), any the empty password let in
among them. The password, and the sign-out with it, comes once per account,
and an account that has one is not written at all.

Jellyfin's API does not say which account has none: Jellyfin 12 reports a
password for every account (`UserDto.HasPassword` is always `true`).
`jellyfin-sso.sh` therefore reads `Users.Password` in
`jellyfin/data/data/jellyfin.db` itself, NULL or empty meaning none. It
reads as root and read-only (`mode=ro`), and only when the file and its
`-wal` and `-shm`, where they exist, are plain files. It reads only the very
file SQLite opened, since Jellyfin's account owns the tree and could plant a
link to a file only root may write. It gives up after thirty seconds. A
database that cannot be read fails `--check`, naming why and the accounts it
could not judge, and a converge then sets no password and fails the same
way.

A linked account with a password and another name is left alone: it may be
the administrator, linked on the plugin's `/SSOViews/linking` page while
Jellyfin was 10.11. On 12.x that page neither links nor unlinks, since its
client sends `X-Emby-Authorization`, which 12.x refuses (401). Jellyfin logs
a warning whenever it looks up a marked account's provider.

**What a naive change would break.** Clearing `defaultProvider`, or setting
Jellyfin's default provider there as the plugin's page suggests, leaves
every new household account open to an empty password. A local `sso-`
account is taken over, with whatever it can reach, by the first Authentik
user of that name to sign in. Once taken it is linked and marked, and
nothing can tell it from one the plugin made, so the check must find it
first. Looking at `sso-` names alone misses a renamed account.

Without the database read and the converge's password, every account the
plugin made keeps no password, and a save on its user page lets an empty one
in. Going back to the API's `HasPassword` does exactly that on Jellyfin 12.
Without the timer, each new account waits for someone to run `make sso`.
Reading the database through a link, or waiting on it, lets Jellyfin's
account answer for it or hang the daily check. An empty-password sign-in as
the probe would count a failure towards Jellyfin's lockout on every account
that has a password (`UserManager.cs`).

An account made since the last converge has no password yet, so a save then
lets an empty password in until it has one. `media-sso.timer` gives it one
within fifteen minutes of its first sign-in, by `jellyfin-sso.sh --seal`:
the converge's accounts alone, which change no file and restart nothing, so
they can run that often. `make sso` gives it one sooner, and its next
sign-in through Authentik marks it again. The timer is installed while
`JELLYFIN_SSO_CLIENT_SECRET` and `JELLYFIN_API_KEY` are both set. A converge
writes two policies for each linked account without a password, and during
the first, for a moment, that account takes an empty one.

Marking a linked account that has a password would take the administrator's
fallback. The plugin does so itself at the administrator's next sign-in
through Authentik once it is linked, and sets its administrator right from
that identity's groups (`Authenticate`, with `enableAuthorization`), taking
the right as well unless the identity is in `JELLYFIN_SSO_ADMIN_GROUP`.
docs/05-operations.md restores both and removes the link with the API key,
through the plugin's own Add. The linking page's call to remove a link
refuses an API key (`RequestHelpers.AssertCanUpdateUser` reads the session's
user, which an API key has not), and on 12.x the page cannot make it at all.

### Jellyfin's first run is the `jellyfin` step's (2026-12-04)

`jellyfin-setup.sh` completes Jellyfin's wizard straight after the `stack`
step starts Jellyfin. It names the administrator `JELLYFIN_ADMIN_USER`,
`admin` where empty, with `JELLYFIN_ADMIN_PASSWORD`, which it generates where
empty and writes into `.env` before Jellyfin is given it. It sets the
metadata's country and language from `.env` and adds Movies, Shows and Music
at `/data/media/movies`, `/data/media/tv` and `/data/media/music`. Then it
makes `JELLYFIN_API_KEY` as the administrator, named `estate`, where `.env`
holds none, Jellyfin refuses it or the run has just completed the wizard, and
revokes every older key of that name. A Jellyfin whose wizard is complete
keeps its account, its settings and its libraries. A run that stopped after
the account step leaves a wizard the next run carries on: Jellyfin refuses
that step a second time, but signs the account in with `.env`'s password.
The account step comes before the metadata, so a wizard begun by hand with
another password is refused before its settings change (docs/records.md).

**Why.** Until the wizard is complete, Jellyfin's startup API answers anyone
(`StartupController.cs`, `Policies.FirstTimeSetupOrElevated`, at v12.4), so
the first visitor to `media.${DOMAIN}` would choose the administrator.
Completing it from the step that starts Jellyfin narrows that to seconds and
takes a person out of the install. The gateway answers that API with 418 as
well (`jellyfin-refused`), for a Jellyfin that loses its configuration later
and starts at its wizard again. The step puts the administrator's password in
`.env`, which was the reason to leave the wizard to a person. But `.env` is
root's, mode 600, and already holds `JELLYFIN_API_KEY`, which acts as an
administrator too. The `downloads`, `sso`, `plugins` and `transcode` steps and
Homarr's widget all use that key, so the same step makes it, before them. A
key in `.env` while the wizard is incomplete is an earlier install's, as
`make reinstall` leaves it, and Jellyfin answers it as it answers anyone, so
the run that completes the wizard makes another.

The libraries are added only in the run that completes the wizard. After
that each is reported and left, so one removed on purpose stays removed.
Only keys named `estate` are revoked, so a key made by hand under another
name stays.

**What a naive change would break.** Leaving the wizard to a person leaves the
administrator to whoever opens Jellyfin first. Adding the libraries on every
run brings back one removed on purpose. Keeping each key a run replaces leaves
administrator keys nothing uses. Trusting an earlier install's key because
Jellyfin answered it leaves `.env` naming a key Jellyfin does not hold once
the wizard is done, so every step after it is refused. Taking over a wizard
begun by hand would mean guessing its account's password, so the step fails
instead, naming the remedy. Failing every refused account step leaves a run
that stopped there unable to finish its own wizard. Setting the metadata
first changes a hand-begun wizard's country and language before refusing
it.

### One local Jellyfin administrator, `JELLYFIN_ADMIN_USER`, and no other person's account (2026-12-04)

**Why.** Authentik down means no new sign-in. Devices already signed in keep
playing, and the local administrator is the way in meanwhile. The `jellyfin`
step makes it, and `.env` keeps its password (the section above). Janitorr's
service account, `JANITORR_JELLYFIN_USER`, is the one other local account, a
program's, made by the same step (the section below).
`jellyfin-sso.sh --check` and a converge both fail a second enabled local
account, as they do one that is not an administrator or one without a
password. A local account here is one neither marked as the plugin's nor
linked to Authentik, as a linked one is judged by the accounts section above.

**What a naive change would break.** Local household accounts skip Authentik
and its second factor. People join through the gateway's `make invite`
instead, whose account is an Authentik one.

### Janitorr's Jellyfin account is the `jellyfin` step's, hidden and able to delete media (2026-12-05)

With the `janitorr` profile on, `jellyfin-setup.sh` makes
`JANITORR_JELLYFIN_USER`, `janitorr` where empty, with
`JANITORR_JELLYFIN_PASSWORD`, which the `env` step generates where empty, 32
letters and digits. It makes the account where Jellyfin holds none, and gives
Jellyfin `.env`'s password again where Jellyfin refuses it. It holds the
account's policy to hidden, not an administrator and able to delete media,
with downloads, live TV, sharing, collections, subtitles and control of other
sessions refused, and playback off.

**Why.** Janitorr deletes through Jellyfin as that account
(`DELETE /Items/{id}` in `MediaServerUserClient.kt` at v1.8.0), so it needs
deletion and nothing it is refused. Made by a person, its password was one
more value to copy into `.env`, and its policy whatever the dashboard's
defaults were. Playback off only hides the play controls: Jellyfin's apps
honour it, and its stream endpoints answer the account all the same
(`GetPlayAccess` in `BaseItem.cs` at v12.4). So its password is what guards
the library, as any account's is, and it is generated, 32 characters long. It
travels inside Janitorr's YAML, so it is letters and digits.

**What a naive change would break.** An administrator's account: Janitorr's
rendered file would carry an administrator's password. Deletion off:
Janitorr's deletions are refused. A name beginning `sso-`, or the
administrator's: single sign-on or the administrator would take the account
over, so the step refuses both.

### No container on `media_direct` or `media_ingress` reaches another (2026-12-25)

The table drops what passes within either bridge, and `host-prep.sh` loads
`br_netfilter` at every boot, without which the bridge switches such a
packet past the table. `media_apps` and `media_db`, where the containers
meet, are spared.

**Why.** Nothing on either network calls a neighbour there, by name or by
address. Before, a compromised Seerr or Tdarr could reach every port of
Jellyfin, Aurral and Audiobookshelf, past the gateway's sign-in. The apps
and personal VMs already kept theirs apart.

### Jellyfin may reach the Pi's 443, from its fixed address (2026-10-08)

**Why.** The browser carries only the redirect. The code is exchanged server
to server, so Jellyfin must reach Authentik. Through Traefik it is then one
more LAN client: `chain-internal` routes, which every LAN device reaches,
and not `chain-admin`. From its address the Pi's 443 opened, while the Pi's
80 and another LAN host's 443 stayed shut, and so did the Pi's 443 from a
neighbour on `media_direct` (section 8).

**What a naive change would break.** Widening the exception to
`media_direct` hands the Pi's routes to every direct container.

### `make sso` and `make dashboard` wait for Authentik (2026-10-08)

They wait up to `SSO_WAIT`, fifteen minutes, and name what stands in the
way.

**Why.** This VM is often installed while the gateway is still coming up,
and Authentik's first start runs some 780 migrations. One ten-second try
would fail the step for causes that clear by themselves, and name none. Each
attempt is sorted by curl's exit status and the HTTP code. What can clear by
itself is waited on and reported each minute: a name that does not resolve
yet, nothing listening, a certificate not yet issued, 502 to 504 and a 404
from Traefik before its route exists or from Authentik before the gateway
declares the client.

What cannot, a 403 or an issuer naming another `DOMAIN`, ends the wait at
once. A timeout is waited on as well, since the gateway may be slow, and
names this VM's own firewall: its forward chain drops and never rejects, so
a stale exception for Jellyfin shows as a timeout, never as a refused
connection. Time is wall-clock, and each attempt bounded.

`SSO_WAIT` is refused before anything runs unless it is a whole number of
seconds: bash reads a variable's value as an expression in arithmetic, a
command substituted in a subscript included, and a leading 0 as octal.
`--check`, which `make smoke` runs, asks once. All ten outcomes were
reproduced against a stand-in (section 8). `homarr.sh` waits the same way
before Homarr's own discovery, since the `sso` step before it waits for
nothing while `JELLYFIN_SSO_CLIENT_SECRET` is empty. There a name that does
not resolve is the `extra_hosts` pin missing, which ends the wait.

**What a naive change would break.** One try fails installs that were only
early. Waiting on a 403 spends fifteen minutes on something only a person
can fix.

### Jellyfin's NVENC settings come from `.env`, set only once the card has done each codec (2026-10-08)

**Why.** Jellyfin takes a codec in its hardware list as one the card
decodes. When NVDEC refuses it, the pipeline built on
`-hwaccel_output_format cuda` has no way back to the CPU, so every stream in
that codec fails. `jellyfin-transcode.sh` runs Jellyfin's own FFmpeg in its
container, as its account, the way Jellyfin builds its commands
(`-hwaccel cuda`, `-c:v av1` for AV1, `tonemap_cuda` for HDR,
`EncodingHelper.cs`).

A decode passes only if its frames reach `scale_cuda` in GPU memory, and the
probe must end with its sentinel, or a run cut short would pass the codecs
it never reached. A codec whose sample could not be made fails too, never
having been tried on the card. VC-1 alone, for which FFmpeg has no encoder,
is taken on trust, and the smoke test shows the note. The names are the ones
the transcoding page offers for NVENC, the same in 10.11 and 12
(`features/playback/constants/codecs.ts`), MPEG-4 Part 2 among them.

The defaults are a GTX 1070 Ti's: Pascal has no AV1 and no HEVC range
extensions.

**What a naive change would break.** Ticking codecs in the dashboard, or
copying another card's list, breaks playback in whatever the card cannot do,
and the next `make reload` puts `.env`'s list back anyway. Trusting the list
unproven turns a driver update that took the card into films that fail to
play, not a smoke failure.

### Trickplay on the card, from key frames alone (2026-12-12)

`jellyfin-transcode.sh` turns on `EnableHwAcceleration` and
`EnableKeyFrameOnlyExtraction` in Jellyfin's `TrickplayOptions`, once the
card has done every codec (the section above). `make smoke` fails a server
that differs. It takes effect in a library with trickplay's images turned
on. The libraries `make jellyfin` adds have them off, as an empty
`LibraryOptions` leaves `EnableTrickplayImageExtraction` false
(`LibraryOptions.cs`).

**Why.** Trickplay's task, daily at 03:00, decodes each film for a picture
every ten seconds, by default on the CPU (`TrickplayOptions.cs`). With both
on, NVDEC decodes, and FFmpeg skips every frame but the key frames
(`-skip_frame nokey`), so most of each film is never decoded at all.
Jellyfin 12.4 takes key frames alone on the card for NVENC with the
enhanced NVDEC decoder, which the section above sets. A file that fails that
way is extracted again the standard way, with a warning (`MediaEncoder.cs`).
Each picture is then a key frame near its moment, not the moment itself,
which a scrubbing preview does not need.

`EnableHwEncoding` stays off. It asks for MJPEG on the card, which Jellyfin
has for VA-API, QSV, VideoToolbox and RKMPP, not NVENC. Transcode
throttling stays off too: it pauses a transcode that runs ahead of playback,
which saves work only when playback stops early, and Jellyfin's own help
warns that some clients play badly with it.

**What a naive change would break.** Turning off the enhanced NVDEC
decoder, which the section above sets, takes trickplay off the card
altogether: Jellyfin then decodes key frames alone on the CPU
(`MediaEncoder.cs`). Turning key frames alone off, for pictures at their
exact moments, decodes every frame of every film again.

### Debian's own NVIDIA driver, 550 in trixie, on trixie's own kernel (2026-10-08)

The `gpu` step installs it without a desktop's packages:
`nvidia-kernel-dkms`, `nvidia-smi`, `libcuda1`, `libnvcuvid1`,
`libnvidia-encode1` and `nvidia-persistenced`, with the kernel's headers.

**Why.** The 580 branch is Pascal's last. NVIDIA's CUDA repository for
Debian 13 carries only 590 and later, which does not know the card, and 590
has been reported to leave a GTX 1070 Ti's machine unable to boot. The 550
module does not build against trixie-backports' newer kernels. The toolkit
comes from NVIDIA's `libnvidia-container` repository, which carries no
drivers.

**What a naive change would break.** Adding NVIDIA's CUDA repository, or a
backports kernel, trades a working card for one that no longer loads.

### The card's spec is `nvidia-cdi-refresh`'s, in `/var/run/cdi` (2026-12-10)

`nvidia-container-toolkit-base` alone, from NVIDIA's flat repository with
the key kept as `tools/apt-keys/nvidia.asc`, is installed at
`tools/host-packages.txt`'s pin and held there, and Renovate proposes each
newer release. Its `nvidia-cdi-refresh` writes the card's spec,
`/var/run/cdi/nvidia.yaml`, at each boot and when the driver changes, and
Jellyfin's unit is ordered after it. Debian's driver packages are the `gpu`
step's, not `tools/host-packages.txt`'s.

**Why.** The spec lists the driver's own files, so a spec written once goes
stale with the next driver update, and Jellyfin's unit then fails to start.
Written at each boot by the toolkit's own units, it follows the driver. The
base package carries `nvidia-ctk` and those units without the hooks for
Docker's engine, which nothing here runs. Debian's driver moves with
trixie's point releases and security updates, which a pin would hold back,
and comes from `non-free`, which only a VM with the card adds to its
sources.

**What a naive change would break.** A spec written once by hand: the next
driver update leaves it naming files that are gone, and Jellyfin's unit
fails at start. The driver pinned in `tools/host-packages.txt`: a security
update waits on a pin, and every VM without the card is asked for it.

### Intro Skipper, pinned by SHA-256 and tied to the Jellyfin pin, from `scripts/jellyfin-plugins.sh` (2026-10-08)

The pin is 12.0.8.0, built for Jellyfin 12.4. No File Transformation plugin
is installed.

**Why.** Like the SSO plugin, it runs inside Jellyfin with all of Jellyfin's
access, and its catalogue is a manifest carrying an MD5 its publisher also
writes, so the release archive is checked against a SHA-256 here. Each build
targets one Jellyfin release line, from a given release on, and Intro
Skipper lists its builds for 12 in its `12.0/` manifest.

That release is read from the build's own assembly references as well as the
manifest's `targetAbi`, and the later kept: its archive carries no
`meta.json`, and Jellyfin writes its own version as the `targetAbi` of the
one it makes, so only those references stop a build loading on an older
release. Jellyfin refuses a build for a newer release, and one for an older
line may load and then fail: 12.2 refused 1.10.11.24, a build for 10.11,
outright (`NotSupported`). So `validate.sh` fails a pin for another line
than the Jellyfin image's, or for a later release, and `check-tags.sh`
offers only builds that would load.

The plugin writes Jellyfin's own media segments and changes no web page. The
File Transformation plugin its README offers would rewrite Jellyfin's web
client at run time, in the UI every household member signs in to, for
cosmetic extras. Nothing here sets the plugin's own settings. Jellyfin
writes a manually installed plugin's `meta.json` with `autoUpdate: false`,
and the script replaces another version in the pin's place with the pin, and
fails one beside it (the next section). The install routine, and the pin on
the assemblies installed, are the SSO plugin's, in `scripts/lib.sh`.

**What a naive change would break.** Installing from its catalogue takes
whatever the manifest says that day. Adding its repository lets Jellyfin
replace the pin. Moving the Jellyfin tag alone leaves the plugin unloaded,
with every skip button gone and nothing said outside Jellyfin's log. Reading
`INTRO_SKIPPER_ABI` from the manifest alone would pass a build whose
manifest names an older release than its assemblies reference, as 12.0.6.0's
named 12.0 and referenced 12.2 (read, not run).

### Nothing in Jellyfin's plugins directory but the pins in force and what Jellyfin keeps there (2026-10-09)

`jellyfin-plugins.sh` names anything else, in a converge and `--check`
alike, and removes none of it. Setup's `sso` step runs before `plugins`.

**Why.** Jellyfin 12 takes every directory there for a plugin,
`configurations` among them, and loads every assembly in one at any depth
unless its `meta.json` lists them. A file at the top it never loads
(`PluginManager.cs`, `DiscoverPlugins` and `TryGetPluginDlls`). Beside the
plugins it keeps its marker, `.jellyfin-plugin`, made at every start
(`BaseApplicationPaths.cs`, `Program.cs`), and the plugins' settings in
`configurations`. A catalogue install writes into its own `<name>_<version>`
directory alone, its image too (`InstallationManager.cs`,
`PluginManager.cs`), and a version superseded or awaiting deletion is marked
in its own `meta.json`.

Observed on 12.2 (section 8): a directory planted there was listed as a
plugin, and an assembly put in `configurations` made a plugin of that name.
A link to a directory outside the tree was followed, and the assembly there
taken for that plugin's.

So the directory may hold Intro Skipper's pin while `JELLYFIN_INTRO_SKIPPER`
is true and the SSO plugin's while `JELLYFIN_SSO_CLIENT_SECRET` is set, each
a directory its own script holds to its assemblies, the second's version
read from `jellyfin-sso.sh` as `check-tags.sh` reads it. It may also hold
the marker, as a file, and `configurations`, as a directory with no assembly
and no link in it. With `JELLYFIN_INTRO_SKIPPER=false`, Intro Skipper's
directories stay the removal's.

Anything else is named and left: an administrator's plugin is theirs to
remove, and a planted one is evidence. This script judges it because
`make smoke` runs it whatever single sign-on's state, and
`jellyfin-sso.sh --check` only while that is configured. The tree is opened
from `CONFIG_ROOT` down by descriptor, `jellyfin`, `data` and `plugins` each
without following a link, and nothing below is opened but a directory. So a
link is read and never followed, and a pipe is never waited on.

`GET /Plugins` is not compared. It is Jellyfin's own account, which a
compromised Jellyfin gives, and it lists what loaded at the last start, so
not a plugin planted since. It also lists Jellyfin's six built-in providers
beside the plugins, which would need a list of their own kept with each
release. A converge that installs a pin removes every other version of that
plugin first, so an old one planted while the pin was missing is named by
`--check` alone.

With `JELLYFIN_INTRO_SKIPPER=false` the converge removes Intro Skipper as
Jellyfin's account, from the plugins directory's parent, as
`jellyfin_plugin` removes a version: that account owns the tree, so the
removal reaches nothing it could not already remove.

**What a naive change would break.** Judging the pins' directories alone
passes a third plugin, an assembly in `configurations`, a link and a pipe
for good (section 8). Following a link at `data` or `plugins` judges
whatever it names on the host, while Jellyfin resolves it inside its
container and may load from elsewhere. Deleting what is found destroys the
evidence of a compromise along with an administrator's plugin. Allowing the
SSO plugin's directory while single sign-on is off passes a plugin nothing
holds to its pin.

Running `plugins` before `sso` again stops `make reload` at `plugins`
whenever the SSO pin moves, on the very version `sso` replaces (section 8).

## Homarr

### Homarr v2.17.1, rebuilt here without jsDelivr (2026-12-22)

`media-homarr:v2.17.1`, built from `images/homarr` over
`ghcr.io/homarr-labs/homarr:v2.17.1`, which is pinned by tag and digest.
`setup.sh`'s stack step and `make build` build it in under 30 seconds, and
it is never pulled.

**Why.** Homarr V2 is the household's dashboard. Its code names jsDelivr for
every integration's and sample widget's icon, which its widgets drew on the
boards. The image built here rewrites every address its code gives jsDelivr,
in Next's server and client chunks, the seed and migration bundles and the
CLI, to `ORIGIN`, `https://mediahub.${DOMAIN}`, under `/icons/`. The address
is absolute, since Homarr's seed refuses a sample widget's icon that is not
an HTTP or HTTPS address, and Homarr then stops at start
(`seedDefaultCustomWidgetsAsync`).

The icons its pages show come from one commit of homarr-labs/dashboard-icons
(Apache 2.0), each checked against a SHA-256, and Homarr serves them from
Next's `public/`. Any other icon answers 404 and draws nothing. The
declaration names those paths, relative, which `homarr.sh` requires and
`validate.sh` holds to the Dockerfile's list. The build fails if any file
outside `node_modules` and the source's tests still names jsDelivr. A
database upstream's image made keeps two sample widgets whose stored copies
name jsDelivr, which `homarr.sh` removes and Homarr's next start seeds again
from this image.

At this release `homarr.sh` and the stack also hold the following:

- The image is Debian 13's, without curl, so the stack's health check asks
  through Node, as the image's own does, and `validate.sh` holds it to that.
- `homarr.sh` asks for an API key that writes, and fails a run on a
  read-only one.
- An app opens by `openIn`, `newTab` here, since saving a board rewrites the
  older `openInNewTab` (`app-model.ts`), which would otherwise read as a
  difference at every run.
- The custom CSS is a custom theme's. `homarr.sh` holds every board to the
  colours and radius a board was given before themes, since a board made now
  leaves them to the theme (the look's section).
- The sign-in pages' backdrop, `showSignInMarquee`, draws every
  integration's icon from jsDelivr in the visitor's browser, so the
  declaration turns it off and `homarr.sh` holds it with the other branding
  settings.
- A custom widget's HTTP source may ask any address Homarr reaches, as an
  integration's can (#7120). Only `admin` makes one. Here only
  `credentials-admin` holds it, the group of the script's account alone, and
  the declaration makes none.
- Homarr no longer refuses an app's link for a `javascript:` scheme (#7238),
  so `homarr.sh` holds every declared link to `http` or `https`.
- `HOMARR_TRUSTED_PROXIES`, unset here, trusts no proxy's forwarded address,
  and `validate.sh` fails the stack if `ENABLE_BOARD_DEBUG` is set, since it
  once turned on a board playground outside the session guard.

**What a naive change would break.** Moving the pin unread: `homarr.sh`
speaks Homarr's internal tRPC API, which no release promises to keep, and
Homarr migrates its database one way, so `make backup` comes first
(docs/05-operations.md). Upstream's image alone sends each browser to
jsDelivr for every icon, and a release whose icons move needs them fetched
here.

### Homarr's cache is Valkey's (2026-11-30)

`images/homarr` copies Valkey 9.2.2's server and client over the Redis 8.8.4
upstream copies in. `run.sh` starts `valkey-server` with `/app/valkey.conf`,
and its dump is `valkey.rdb`.

**Why.** The estate runs Valkey in Redis's place, as Dispatcharr's cache
here and the personal VM do. Homarr's image copies Redis's binaries in from
the redis image and `run.sh` starts the server unless `REDIS_IS_EXTERNAL` is
set (Dockerfile and `scripts/run.sh` at v2.17.1), so the swap keeps one
process, the same protected mode and the same directory. Homarr asks only
what Valkey serves: strings, lists, publish and subscribe, transactions and
scripts through `redis.call` (`packages/redis/src/lib/channel.ts`).

The dump has a name of its own because Redis 8.8.4 writes RDB format 14,
which Valkey 9.2.2 refuses and exits on (section 8), so the cache an older
image left is never read and Homarr fills it again. The build fails if
`run.sh` stops starting the server as it did, or Valkey lacks a library.

**What a naive change would break.** Starting Valkey on Redis's dump name
makes it exit at the first start on a VM that ran an older image, leaving
Homarr without its cache.

### Homarr is declared (2026-10-08)

`config/static/homarr/dashboard.yaml` declares it and `homarr.sh` converges
it. `make smoke` fails drift.

**Why.** Homarr keeps its configuration in its database and offers its UI to
change it. A declaration is reviewed, survives a lost database and is what
the next reload puts back. Each part is read back, compared and repaired
only where it differs:

- every server setting, held to the file or to Homarr's default where the
  file says nothing (`packages/server-settings/src/index.ts`)
- the background jobs an administrator may switch off or reschedule, held on
  and at the schedules Homarr gives them (`packages/cron-jobs/src/jobs`)
- the search engine, apps, integrations and groups
- boards by item ID, with their settings and layouts and each item's kind,
  options, integrations and positions
- permissions, home boards, API keys, invitations, accounts and providers
- its assistant, held off (its section).

An integration is rewritten only when it differs or its stored key fails
Homarr's own connection test, since no read returns a key, so a second
converge changes nothing: a logical dump of the database was the same either
side of it (section 8). `--expected` resolves the file without Podman, and
`validate.sh` fails one it could not converge.

Not read back: trusted certificates and hostnames, custom widgets, the
assistant's settings but whether it is on and uploaded images but the header
image's. That one is `homarr-converge`'s own, named `header-` (the banner's
section), which only an administrator, the converge key, can change.

**What a naive change would break.** Changing a board in Homarr's UI: the
next reload undoes it, and the change is recorded nowhere.

### The media board links the other VMs' apps, as links alone (2026-12-11)

`links:` on a board names apps of the apps and personal VMs, declared with
`vm:`. Each is a tile while `LINK_APPS` or `LINK_PERSONAL` names its VM and
its profile, which `make env-import` carries from the Pi's `VM_*_HOST` and
`*_PROFILES`. They sit below every widget, at `link_tiles`, so a VM not yet
running leaves no gap.

**Why.** The household signs in here first. The apps it uses on the other
VMs were reached by typing their names. The Pi already knows which VMs it
routes to and what each runs, so the board follows it with no value typed
twice. Homarr reaches no other VM by name on `media_apps`. Through the Pi's
443 a ping would meet forward authentication and report Authentik's
redirect, not the app, so `homarr.sh` refuses `ping` on such an app.

**What a naive change would break.** A personal VM app on a board for a
wider group shows it to everyone who views that board, while the route
(chain-personal, or Dawarich's chain-personal-map) still opens it for the
`personal` group alone. Hiding it would need a board of its own, viewed by a
group Homarr's Authentik application admits, which the gateway's
`validate.sh` holds to its blueprint. An app declared and left off every
board would be made in Homarr and seen by nobody. `make validate` fails that,
such an app in a board's `apps:`, this VM's own in `links:` and a `ping` on
any app with `vm:`.

### One search engine, Jellyfin's, declared (2026-10-08)

**Why.** Homarr seeds Google's, YouTube's and its documentation's at every
start that finds none (`packages/db/migrations/seed.ts`), so declaring none
would last only to the next restart. Jellyfin's web client searches from
`#/search?query=` (`src/apps/legacy/routes/search.tsx`), and a search then
goes to the library and nowhere else.

**What a naive change would break.** `search_engines` emptied:
`homarr.sh --expected` refuses it, as the three would be back after any
restart.

### Homarr signs in through Authentik alone (2026-10-08)

`AUTH_PROVIDERS=oidc`, with one local account, `homarr-converge`, the
script's.

**Why.** With `credentials`, Homarr offers a password sign-in that never
meets the second factor, and invitations and registration with it
(`packages/api/src/router/invite/checks.ts`). Homarr's onboarding is first
come, first served (`/api/onboarding/claim`), so the account and its API key
are made before the service starts on a database without them, on a one-off
with `credentials` on that publishes nothing.

Whether one is needed is read from the database the stacks would start
Homarr on, not from `.env`. `homarr.sh` reads its onboarding step with the
image's own node, in a container with no network, and makes the account
wherever the database is missing or not `finish`, whatever `HOMARR_API_KEY`
holds, as after a lost disk or a restore from before the profile was on. It
fails rather than start Homarr on a database it cannot read, after waiting
five seconds for a write of Homarr's, which locks the whole file.

Who finished the onboarding is not read: a database finished on Homarr's own
page is left to the converge, which fails on it, naming the remedy. The
password is generated, used once and never stored. A lost key is replaced
through Homarr's CLI, `reset-password`, on the same one-off. The stack step,
which `make up` and `make update` run, bootstraps before it starts Homarr.
Where that fails it leaves Homarr out, or as it is where it runs, and starts
the rest. `make restart`, `make dashboard` and `make restore` bootstrap first
too, and stop there when it fails.

**What a naive change would break.** `credentials` in `AUTH_PROVIDERS` is a
way in around Authentik. `../tools/stack.sh up` run by hand with the profile
on, before `homarr.sh` has onboarded the database Homarr finds, starts
Homarr with its onboarding open to the first person through Authentik who
opens it.

### Homarr is at `mediahub.${DOMAIN}`, the gateway's route, and signs out to the outpost's `sign_out` there (2026-10-08)

**Why.** The media server's dashboard has an address of its own, not `home`.
The name is the gateway's: its routers, the forward-auth provider's host and
the client's redirect URI (its docs/decisions.md). Here it is spelled once,
in `AUTH_LOGOUT_REDIRECT_URL`: Homarr builds its sign-in redirect from the
host it is asked on, and `homarr.sh` asks the VM's own port. The gateway's
`validate.sh` holds that URL to the host its Homarr client's redirect URI
names.

**What a naive change would break.** Renaming it here alone sends a sign-out
to a host whose outpost holds no session, so it ends nothing and the next
visit signs straight back in. The gateway's `make validate` fails it.

### Homarr may reach the Pi's 443 (2026-10-08)

From its fixed `172.30.2.75` on `media_ingress`, with `auth.${DOMAIN}`
pinned to `PI_LAN_IP` by `extra_hosts`.

**Why.** As Jellyfin's section: the code is exchanged server to server, and
Homarr is then one more LAN client through Traefik. `media_ingress` has no
DNS path off the VM, so the name is pinned, not resolved. Homarr trusts
Node's bundled roots and `/appdata/trusted-certificates`, not
`NODE_EXTRA_CA_CERTS`, which the gateway's public wildcard does not need. In
a stand-in its address opened the Pi's 443, where a neighbour at a dynamic
address, the Pi's 80 and another LAN host's 443 stayed shut. With Homarr's
packets to it dropped, `homarr.sh --check` named this VM's firewall (section
8).

**What a naive change would break.** Widening the exception to
`media_ingress` hands the Pi's routes to Jellystat and whatever joins it
later.

### The media board is view-only, and requests are made in Seerr (2026-10-08)

Seerr's and Jellyfin's integrations are on the admin board alone.

**Why.** Homarr asks Seerr with its administrator key only, so a request
through Homarr's widget is made as Seerr's first user, approved at once and
outside each person's quota, and `interact` lets whoever holds it approve or
decline everyone's (`overseerr-integration.ts`, Seerr's
`server/middleware/auth.ts`).

An integration on a board opens every query of it to the board's viewers
(`integration-query-permissions.ts`), through every widget that takes its
kind, wherever that widget is (`createManyWidgetIntegrationMiddleware`
checks kinds, not boards), so Jellyfin's would show every media user what
everyone is watching, and Seerr's everyone's requests. Both are shown to
`gateway-admins` alone, on the admin board: what is playing and what
Jellyfin added last, and everyone's requests with their counts, which
`gateway-admins` may approve or decline.

`--expected`, so `make validate`, refuses a widget on either on a board any
other group views. A member of `gateway-admins` read them all and approved
one, which reached Seerr (section 8).

**What a naive change would break.** Adding Seerr's request widget, or
Jellyfin's "recently added", to the media board shows every viewer
everyone's requests or viewing. `make validate` refuses either.

### Homarr reads every service here it has an integration for (2026-10-08)

The \*arrs, Bookshelf as Readarr, qBittorrent, SABnzbd, Bazarr, autobrr,
Jellyfin, Seerr and Jellystat, each with its key from `.env`, but not Tdarr
or gluetun.

**Why.** Each kind is one Homarr reads with an API key alone
(`packages/definitions/src/integration.ts`), and Bookshelf kept Readarr's
API, so it is a `readarr`. Profilarr and Dispatcharr have no integration.
Tdarr sits on `direct` alone, which Homarr does not join, and gluetun's
control server answers on its own loopback with a role for its version alone
(`config/static/gluetun/auth.toml`): reading either needs a new network
path, or a wider control server on the kill switch's container, and both
were left out.

The media board gets the \*arrs' calendar, Bookshelf's included, and
Jellystat's four counts of the last 30 days' plays by kind, which are all
Homarr can ask Jellystat for
(`packages/integrations/src/stats/providers/jellystat.ts`). The rest go on
the admin board. A key that only its app makes (Jellyfin's, Seerr's,
Jellystat's, autobrr's or Bazarr's) may be empty: its integration then
waits, with every widget it leaves with none, and `homarr.sh`,
`make validate` and `make smoke` say where to get the key, rather than
failing an install before the apps have started.

Homarr tests Jellyfin with `/System/Ping`, which Jellyfin answers to anyone
(`SystemController.cs`), so a stale key passes Homarr's own test.
`homarr.sh` also puts the stored key to `/System/Info` through Homarr's
`integration.request`, which needs full access, `homarr-converge`'s alone,
and a refused key is a difference a converge repairs (section 8). A widget
on one profile's integrations alone carries that profile.

**What a naive change would break.** Tdarr or gluetun's control server on
`media_apps` for a widget: each widens what reaches what. A widget on one
profile's integrations declared without that profile: `make validate`
refuses the declaration whenever the profile is off.

### The media board shows what the server costs to run (2026-10-08)

A `notebook` holds a table `homarr.sh` works out from `costs:` in
`dashboard.yaml`, in Australian dollars per month and per year, as at the
date declared.

**Why.** The running cost is put in front of the media server's users,
household and outside alike. The figures sit in the declaration, reviewed
with the rest, and the table is computed rather than typed, so a total
cannot disagree with its lines: electricity is each device's watts over
8,766 hours at the tariff, a monthly bill counts twelve times a year and
hardware is its price over its expected years. A figure not yet known is
null, shown as a dash and left out of every total, and `make validate` lists
each.

The HTML is the form Homarr's editor saves (TipTap with the notebook's
extensions, `notebook.tsx`), so it reads back byte for byte and a save from
the UI would leave it as it is. `showToolbar` and `allowReadOnlyCheck` are
false, and no integration feeds it. Only `modify` on the board changes it
(`widget.notebook.updateContent`, `widget.options.saveItemOptions`,
`board.saveBoard`), and no group holds that.

**What a naive change would break.** Typing the figures into Homarr's own
notebook leaves them unreviewed and outside `--check`. Giving a group
`modify` lets its members rewrite what every viewer reads. Everyone who
views the media board sees the table, outside users over WireGuard included,
so it holds only what the household is content to share.

### Homarr's look is `config/static/homarr/custom.css` (2026-10-08)

Its custom CSS is named by `css:` in `dashboard.yaml` and held by
`homarr.sh` like every other server setting.

**Why.** The file is the liquid glass design the gateway's Homepage wears,
in the same palette and material (its
`config/templates/homepage/custom.css.tmpl`), with opaque panes for less
transparency, firmer edges for more contrast and a still field for less
motion. The banner's rule sits at its end (the next section).

A pane rises a little under the pointer, and its glass, rim and sheen
brighten together through one registered property, `--lg-lift`, which the
stylesheet registers for the whole page from Homarr's `<style>` in the
page's head. A registered property animates where a gradient does not, so no
layer moves. The sheen once slid as a box, and its edge showed inside the
pane as a second, smaller rim, while the fill snapped from one gradient to
the next.

It hides the notebook's count of words and characters, which no option of
Homarr's hides, and every board's colours, which `homarr.sh` holds, are
purplecoral's violet and coral, `#8b5cf6` and `#ff6b5b`, for Homarr's own
accents.

A file of its own reads and diffs as CSS, where a YAML block scalar would
not, and is checked like the rest. `--expected` refuses:

- a name that is not a `.css` file beside the declaration
- a file that cannot be read or is not UTF-8
- one over the 16,384 characters Homarr keeps, counted as JavaScript counts
  them (`packages/validation/src/theme.ts`), with the header image's rule
  where `header:` names one
- one holding `</`
- `settings.branding.themeId` or `customTheme` beside `css:`.

The CSS is a custom theme's, served while that theme is the one chosen
(`resolveThemeSelection`, `apps/nextjs/src/theme/branding.ts`), so
`homarr.sh` sets `themeId` to `custom` and the theme to Homarr's own preset
with the file's CSS, as Homarr makes of a stylesheet stored before themes
(`parseBrandingSettings`, `packages/server-settings/src/index.ts`), and
reads the CSS back there. A byte-order mark is dropped: in a `<style>` it
voids the first rule, here the `:root` that holds every colour.

Homarr renders the text unescaped in a `<style>` in every page's head, the
sign-in page included (`apps/nextjs/src/app/[locale]/layout.tsx`), so the
look is everyone's, and `--check` names a difference by length and SHA-256,
not by the text.

**What a naive change would break.** Restyling in Homarr's settings:
`make smoke` names the difference and the next reload puts the file's back.
A stylesheet grown past 16,384 characters fails `make validate` before
Homarr's own schema refuses it at `make dashboard`
(`brandingServerSettingsUpdateSchema`,
`packages/api/src/router/serverSettings.ts`), and one holding `</` fails it
rather than ending Homarr's `<style>` early. Moving the sheen or the rim as
a box under the pointer shows its edge inside the pane again, and a hover
that swaps one gradient for another snaps.

### The boards open under the household's banner (2026-10-11)

`config/static/homarr/purplecoral-header.jpg`, which `header:` in
`dashboard.yaml` names, is uploaded by `homarr.sh` as a media of
`homarr-converge`'s named for its content, `header-` and the first 12 hex of
its SHA-256. The converge ends the custom CSS with a rule setting
`--header-image` to its address and `--header-content` to `""`, and removes
the account's other `header-` medias once the CSS has moved off them.
`custom.css` draws it as the `::before` of the board's canvas.

**Why.** It is the household's purplecoral banner, a JPEG of 2064 x 512 and
55,311 bytes (SHA-256 `3a17116c1559...`), whose EXIF block and a 13.8 KB
APP11 segment were dropped losslessly before it came here. It cannot be
inlined: as a data URI it would be some 74,000 characters, where Homarr
keeps 16,384 of custom CSS.

Homarr serves an uploaded media at `/api/user-medias/<id>` to anyone, with
no session check (`apps/nextjs/src/app/api/user-medias/[id]/route.ts`), and
its CSP allows any image (`img-src * data:`, `next.config.ts`). The ID is
`createId`'s, random, so it is known only after the upload:
`media.uploadMedia`, which takes multipart form data that tRPC hands the
procedure untransformed (`formDataContentTypeHandler`) and answers as any
other call. Named for its content, a changed file is a new media.

`--check` judges the media by what its address serves, byte for byte but for
an SVG, which Homarr rewrites as it serves it (DOMPurify, the next section).
It names a CSS that differs, and an image that is missing, duplicated or
left over from an older banner. With the image missing it compares the CSS
once it is there, since the rule names an ID not yet given. The banner's
rule is static, readable CSS that draws nothing until the generated rule
sets `--header-content` (`content: var(--header-content, none)`), so the
file works with no header at all.

It sits in the canvas,
`main[data-advanced-focus-background] [data-board-canvas-content]::before`,
not in `<main>`. Homarr zooms the canvas to fit the window
(`scaled-board-canvas.tsx`), so in it the banner has the cards' corners at
every width, `--card-radius` zoomed alike. It lines up with their edges by
Homarr's own inset of each card,
`calc(10px * var(--board-canvas-inverse-scale))`
(`section-grid.module.css`), and pushes them down. In `<main>` it overhung
the cards by 10 pixels a side at 1280 wide, with corners twice theirs
(section 8).

Its height follows the width as padding does: 35% of it on a phone, at most
208 pixels and never under 12.5%, past which `cover` would crop the brand,
about x 479 to 1585 and y 144 to 365 of the image. In a window 480 pixels
high or less, a phone on its side, it is 12.5% alone. No viewport unit is
used inside the canvas: Chromium scales `vh` and `vw` there by the canvas's
zoom, and another browser may not.

`--expected`, so `make validate`, refuses:

- a name that is not an image file beside the declaration, or one that
  cannot be read
- a file that is not PNG, JPEG, WebP, GIF or SVG by its first bytes, or
  whose name says another type
- a file over 32 MiB (`packages/validation/src/media.ts`)
- a stylesheet that does not use both variables
- custom CSS that with the rule, its ID counted at cuid2's longest, 32
  characters, would pass 16,384.

**What a naive change would break.** Embedding the image in the CSS: Homarr
refuses a stylesheet that long. Uploading it in Homarr's UI instead: its ID
is one the CSS does not name, and `make smoke` names it until
`make dashboard`. Moving the rule into `<main>`: its edges and corners no
longer match the cards'. Replacing `custom.css` with a new theme and no
banner rule: `make validate` refuses the declaration until the rule is back
or `header:` goes.

### An SVG banner is held to what Homarr's sanitiser keeps (2026-10-16)

`--expected`, so `make validate`, refuses an SVG that:

- does not parse as XML
- has no `<svg>` root in the SVG namespace
- holds an element DOMPurify's svg and svgFilters profiles drop, such as
  `<use>`, `<foreignObject>` or `<script>`
- holds an attribute they drop, such as a radial gradient's `fr`, judged by
  its name in lower case, leaving out those in Inkscape's or Sodipodi's
  namespace, which draw nothing.

`make dashboard` and `make smoke` judge what an SVG's address serves by its
parsing as XML and by the elements in the SVG namespace the file draws with,
each counted, and each of their attributes, which catches one dropped for
its value, a `javascript:` link say.

**Why.** Homarr runs an SVG media through DOMPurify's `sanitize` with those
two profiles as it serves it
(`apps/nextjs/src/app/api/user-medias/[id]/route.ts`), which drops every
element and attribute outside the profiles' lists and writes what is left
back as HTML. A banner drawn through `<use>`, as Illustrator's symbols,
Figma's image fills and cairo's glyphs are, comes out as the empty fallback
box, which a check of the Content-Type alone passes. The lists in
`homarr.sh` are DOMPurify 3.5.1's, which Homarr v2.17.1's image ships, and
refuse such a file before anything is uploaded.

What is served is judged as well, because two files the lists pass came out
with nothing drawn: an Illustrator export whose namespace is an entity,
which the HTML parser leaves unexpanded, and an Inkscape file with a
non-breaking space, written back as `&nbsp;`, which XML does not define
(section 8). A file that does not parse as XML is refused even where
Homarr's parser would repair it, since a browser would then be given
something other than the file.

**What a naive change would break.** Comparing an SVG's served bytes with
the file's: Homarr rewrites every one, so none would pass. Taking `<use>`
off the refused list: the banner is an empty box that every check passes.
Judging a served SVG by its Content-Type alone passes the same empty box.

### A replaced header image is removed only once the custom CSS Homarr holds no longer names it (2026-10-16)

The CSS is read back after the settings are saved, and `--check` says which
image the stored CSS names.

**Why.** A save Homarr acknowledges and does not keep, which the settings
check reports, would leave the CSS naming an image already deleted, and
every board would draw the empty box until a later converge's save held.
`saveSettings` and `getAll` read and write the branding setting in the
database directly, so only a write lost after it was acknowledged needs the
read-back, and the read-back catches it (section 8).

**What a naive change would break.** Removing the replaced images straight
after the save: a lost save leaves the CSS on a deleted image.

### One group permission, `gateway-admins`' `integration-interact-all` (2026-10-08)

Boards hold `view` and no integration holds a grant of its own. Only
`credentials-admin`, which holds `homarr-converge` alone, is `admin`.

**Why.** A global permission counts only for the groups a user is in
(`packages/auth/callbacks.ts`). Up to v2.6.0 Homarr counted every group's
grant on an integration as the caller's, member or not, and a grant of any
kind made the integration answer its queries to a caller with no session
(`packages/api/src/middlewares/integration.ts`). With `interact` granted to
`gateway-admins` on each integration, a member of `jellyfin-users` alone
paused every torrent and tested every indexer, and a request with no session
read qBittorrent's torrents. With `integration-interact-all` on
`gateway-admins` and no grant on any integration, the same calls got 403,
and a member of `gateway-admins` paused torrents and tested indexers from
the admin board (section 8). From v2.7.0 the middleware loads only the
caller's own grants and its groups' (#7243), which a run at v2.15.0 bore
out: a grant to one group was refused to a user outside it, and to a caller
with no session (section 8). The global permission is still all the split
needs.

It changes nothing a converge would undo, which is why no group holds any
other: what each group may see is in the file. `everyone` holds nothing and
has no home board, and users, made by Authentik sign-ins, hold nothing of
their own. The split is held by `--expected`, so by `make validate`: it
refuses `interact` on any group but `gateway-admins`, and a widget on
qBittorrent, Prowlarr, Jellyfin or Seerr on a board any other group views. A
grant made in the UI is drift.

**What a naive change would break.** A grant on an integration again, for
any group: up to v2.6.0 it was everyone's who named the integration, and
going back to v2.6.0, which no migration prevents, would make it so again. A
wider permission for `gateway-admins` "to manage it from the UI": each
change made with it is undone by the next reload.

### Homarr on the PUID path, with CHOWN, DAC_OVERRIDE, SETGID and SETUID (2026-10-08)

Its root file system stays writable.

**Why.** Its `run.sh` rewrites `/etc/nginx/nginx.conf` at every start and
runs nginx and Valkey in the container. Its entrypoint chowns `/appdata` and
nginx's paths, then drops to `PUID` with `setpriv`
(`scripts/entrypoint.sh`). With `user:`, nginx's root-owned paths are not
writable and it never listens. Each capability was removed in turn, and
Homarr stopped where it is needed: the chown of `/appdata`, a `mkdir` in it,
`setgroups`, `setuid` (section 8). FOWNER and KILL, which the linuxserver
images get, are not needed.

**What a naive change would break.** `read_only: true` or a `user:` stops
the entrypoint before Homarr serves. Dropping any of the four stops it at
that step.

### Homarr reaches out for nothing itself (2026-10-08)

`NO_EXTERNAL_CONNECTION=true` and `ENABLE_DOCKER=false`, with status pings
to the services' own health paths on `media_apps`.

**Why.** Without the first, Homarr sends analytics and asks GitHub, jsDelivr
and a weather service. With Docker on and no host given it reads
`/var/run/docker.sock` (`packages/docker/src/singleton.ts`), never mounted
here. The public addresses have no DNS path from `media_ingress`, so a ping
there would fail every minute. `validate.sh` fails other values, and a
`_FILE` variable the entrypoint would read in their place. Its assistant,
which Homarr seeds on whatever these say, is held off (the next section).

**What a naive change would break.** Docker turned on, with the socket
mounted to make it work: root on the host for whoever reaches Homarr's
administrator.

### Homarr looks names up as the system does, `/etc/hosts` first (2026-10-22)

`ENABLE_DNS_CACHING=false`.

**Why.** Homarr caches the names it resolves unless this is false
(`packages/core/src/infrastructure/dns/env.ts` and `init.ts`, #7207). The
cache, the dns-caching package, replaces Node's `dns.lookup`: it asks the
resolver for A and AAAA records first and reads `/etc/hosts` only when that
fails, keeps an answer five minutes at least (`forceMinTtl`), and once a
name stops resolving goes on using the last address it had.

Here Homarr reaches every service by its name, from the hosts lines at the
address the stacks fix for it, and Authentik's name through `extra_hosts`,
which only `/etc/hosts` holds, with no DNS path off the VM. Upstream's
research for #6997 reproduced, with the cache on, a request failing after a
service was recreated at a new address and a hosts entry overridden, and its
documentation says to set it false for both. `validate.sh` fails any other
value, unset included, and an `ENABLE_DNS_CACHING_FILE`. The cache was read
in the source and in the library's published package, not run.

**What a naive change would break.** Leaving it unset: each service's name
and Authentik's goes first to a resolver that cannot answer it, and an
answer it does give wins over the hosts line for five minutes or more.

### Homarr's assistant is held off (2026-10-17)

`homarr.sh` reads it with `assistant.getAdminConfiguration` and a converge
turns it off with `assistant.clearCredentials`. `--check`, so `make smoke`,
fails it on.

**Why.** Homarr seeds an assistant at every start that finds none, on, with
its own hosted provider, `homarr` at `https://homarr.dev/api/ai/v1` and the
model `homarr/model`, which needs no API key, whatever
`NO_EXTERNAL_CONNECTION` says (`packages/db/migrations/seed.ts`,
`seedAssistantConfigurationAsync`, `packages/definitions/src/assistant.ts`).
Every signed-in user is then offered a chat whose tools read what that user
can read, sent to the provider once they sign in to Homarr's Community
Workshop.

Homarr has no way out to it from this VM, but the household would be offered
it all the same, and nothing here declares one. `clearCredentials` turns it
off and clears its model without asking the provider anything, where
`updateConfiguration` asks the provider for its models first
(`packages/api/src/router/assistant.ts`). The seed adds nothing where a
configuration exists, so it stays off across restarts. With its
configuration deleted, the next start seeds it on again, and the next
converge turns it off (section 8).

**What a naive change would break.** Leaving it as Homarr seeds it: every
member is offered a chat with a third party's model. Declaring a provider,
hosted or local: it sees whatever the asking member can read, the admin
board's integrations for `gateway-admins` included.

### What Homarr answers its own networks, and what a board shows its viewers, are accepted (2026-11-30)

**Why.** Homarr's Next.js and websocket listen on every interface, and its
neighbours on `media_ingress` and `media_apps` are the stack's own
containers, to none of which a board shows, since none is public.
`HOMARR_API_KEY` is an administrator's key in `.env` alone, reachable on
7575 by the VM and the Pi. A member taken out of a group keeps their boards
for Homarr's 12-hour session, and what a board shows, its calendar, its apps
and the cost summary, is what its viewers are meant to see.

The bootstrap's one-off answers its networks for about 13 seconds,
publishing nothing. Narrowing any of them would want Homarr to bind one
interface, which upstream offers no setting for.

**What a naive change would break.** Making a board public shows it to every
container beside Homarr.

### Homarr's admin board lists SABnzbd's downloads beside qBittorrent's, and tiles SABnzbd and slskd (2026-12-01)

SABnzbd is an integration by its API key, on boards `gateway-admins` alone
view, and slskd has its tile and status alone.

**Why.** Homarr v2.17.1 tests an slskd integration's key on slskd's
`/api/v0/server`, which slskd 0.26.2 answers for an administrator's key
alone (403 for a readwrite or readonly key, section 8), and a dashboard
holds no administrator's key. SABnzbd's key runs its whole queue, so it goes
where qBittorrent's does.

**What a naive change would break.** Giving Homarr an administrator's key to
slskd: whoever holds Homarr's database and its key then holds slskd.

## The other services

### The first runs of Seerr, Jellystat, Tdarr and Dispatcharr are the `firstrun` step's (2026-12-05)

`firstrun.sh` runs straight after the `jellyfin` step, for each of the four
whose profile is on. It completes Seerr's setup as `JELLYFIN_ADMIN_USER`,
naming Jellyfin at `http://jellyfin:8096`, and enables each film and series
library Jellyfin holds. It makes Jellystat's account, `JELLYSTAT_USER` with
`JELLYSTAT_PASSWORD`, and gives Jellystat Jellyfin by a key of its own, named
Jellystat. It adds Tdarr's libraries Movies and Shows while Tdarr holds none,
and makes Dispatcharr's first administrator, `DISPATCHARR_USER` with
`DISPATCHARR_PASSWORD`. An app whose setup is complete keeps its account and
settings, and one that cannot be set up fails alone. `make smoke` fails a
setup still open, and a Seerr that signs people in at another Jellyfin.

**Why.** Seerr's setup answers anyone until it is complete, and makes the
first Jellyfin administrator to sign in its owner (`server/routes/auth.ts` at
v3.5.2). Jellystat sets its account and its Jellyfin for whoever asks first
while either is missing (`backend/routes/auth.js` at 1.1.12), and Dispatcharr
makes its first administrator for whoever opens it first
(`apps/accounts/api_views.py` at v0.35.0). Left to a person, each was a race
the install could lose. Seerr's setup signs in to a running Jellyfin as its
administrator, and Jellystat's needs Jellyfin's key, so neither can be made
before the app serves, as autobrr's and qui's are. The step follows the
`jellyfin` step instead, and each setup is open for the minutes between the
`stack` step and it (docs/04-security.md). Dispatcharr's is made in the same
step, through the API its own page uses.

Jellystat keeps the hash its page sends, CryptoJS's SHA3 of the password,
which is Keccak-512 and not hashlib's SHA3. So the step has Jellystat's own
crypto-js make it, inside its container, and the page then takes the password
as typed. Tdarr's libraries carry every setting its page gives a new library
at 3.14.00 (`static/js/main.*.js`), which neither scan nor watch the folder,
so nothing is transcoded until the household chooses each library's plugins or
flow and scans it. Dispatcharr takes three sign-ins a minute from one address,
every attempt counted (its `login` rate in `settings.py` at v0.35.0), so a
call it refuses with 429 waits once for the time Dispatcharr names, at most 65
seconds.

Seerr sends each Jellyfin password typed at it to the one address its settings
hold, and takes that address from whoever signs in first. A stranger there
first can name a server of their own, which Seerr then signs everyone in at.
So the step sends the administrator's password only in a sign-in that names
this VM's Jellyfin. Seerr refuses to be told an address once it holds one, so
the password reaches this Jellyfin or none, even where a stranger comes
between the step's read of the settings and its sign-in. Where they hold
another address, or a setup begun with Plex, the step sends nothing, fails and
says how to start Seerr again from nothing (docs/05-operations.md). It looks
where the setup is complete too, since a stranger could have completed it.

A setup begun by hand is finished. Seerr's, at this VM's Jellyfin, is
finished by Seerr's own key, which acts as whoever began it, and keeps them as
its owner. Jellystat's, with an account and no Jellyfin, takes
`JELLYSTAT_USER` in that account's place.

**What a naive change would break.** Leaving the setups to a person: each app
goes to whoever opens it first. Signing in to Seerr without an address, as it
asks once it holds one: the administrator's password goes to the server a
stranger named. Stopping at the first app that is not running: every other
setup stays open for as long as that one is down. Hashing Jellystat's password
with Python's SHA3: the page's sign-in, which sends CryptoJS's, never matches.
Adding Tdarr's libraries on every run: one removed on purpose comes back.
Scanning them as they are added: Tdarr's default plugins would queue the whole
library before anyone chose how. Failing on Dispatcharr's 429: a rerun within
a minute of three sign-ins fails for nothing.

### Seerr's and Bazarr's keys adopted, and Jellystat's made, by the `firstrun` step, and a refused one replaced (2026-12-05)

`SEERR_API_KEY` and `BAZARR_API_KEY` are adopted from each app's settings, and
`JELLYSTAT_API_KEY` is made as Jellystat's account, named `estate`, where
`.env` holds none or the app refuses it. A refused key is noted and replaced,
and every older Jellystat key named `estate` removed. Each Jellyfin key named
Seerr but the one Seerr's settings hold is removed, and every Jellyfin key
named Jellystat before Jellystat's setup makes its own.

**Why.** Seerr and Bazarr make their keys as they first start and answer to no
other, so a key generated here would be neither's, and Jellystat makes keys
only for a signed-in account. The `env` step adopted Seerr's and Bazarr's
before, at the next `make reload` after each had started. The `firstrun` step
runs before `downloads` and `dashboard` in the same run, so one install puts
every key in place. A refused key means the app was reset or set up again, and
its own is then the right one, so the step takes it rather than fail until a
person empties `.env`'s. A Seerr reset and set up again makes another Jellyfin
key and leaves the earlier one valid, and each Jellyfin key acts as an
administrator, so one that nothing holds is removed. The app's account owns
the settings, so they are read by descriptor (the section on root's reads
and writes in an app's folder).

**What a naive change would break.** Generating Seerr's or Bazarr's key in the
`env` step: neither app would know it. Failing on a refused key: a reset app
holds up the steps after it until a person empties `.env`'s. Keeping the keys
a reset leaves in Jellyfin: administrator keys nothing uses.

### `DISPATCHARR_DB_PASSWORD` and `DISPATCHARR_REDIS_PASSWORD` generated (2026-12-09)

**Why.** Dispatcharr's Postgres and Valkey share the namespace's loopback
with every member, and neither image asks anything there by default: the
postgres image's initdb trusts loopback, and Valkey's protected mode admits
it. So the cluster is made with `--auth-host=scram-sha-256`, its socket
alone trusted, which only its own container has, and Valkey starts with
`--requirepass`. Dispatcharr gives both passwords from its environment
(`dispatcharr/settings.py` and `core/redis_connection.py` at v0.35.0).
`make smoke` connects to each on loopback without its password and wants a
refusal.

**What a naive change would break.** Leaving `DISPATCHARR_DB_PASSWORD`
unset gives Dispatcharr `secret`, the default its entrypoint keeps without
TLS (`docker/entrypoint.sh`), and Valkey without `--requirepass` answers any
member, Celery's queue among its keys. Valkey takes a new password at its
next start, but Postgres takes one only at initdb: a changed
`DISPATCHARR_DB_PASSWORD` must be set on the role as well, or Dispatcharr is
refused.

### Dispatcharr 0.35.0, pinned by tag and digest (2026-12-22)

GHCR's image, not the dated builds Docker Hub carries beside it.

**Why.** It was read at its tag, commit 6e9e7420, and what this stack relies
on holds there: the password default and the migration under `set -e`
(`docker/entrypoint.sh`), the servers' binds (`docker/uwsgi.modular.ini`),
the Celery container's start (`docker/entrypoint.celery.sh`) and
`/data/recordings` (`apps/channels/tasks.py`). The image proxy's fetches and
plugin downloads dial the address they checked, so DNS cannot rebind a name
onto the namespace's loopback between the check and the connection
(`core/http_security.py`). Failed API-key and XC sign-ins are limited per
client address, and every view without a permission of its own is held to
administrators.

`DISPATCHARR_TRUSTED_PROXIES` names the Pi. For a trusted proxy the client
address is the `X-Forwarded-For` it reports, which a client's own
`X-Real-IP` does not override, and the Pi's Traefik replaces any
`X-Forwarded-For` a client sends. Each migration has a reverse, though
0041's fails on a stream URL longer than the old limit, and the guide's
0029 leaves the dates it made compact as they are.

**What a naive change would break.** Turning on its Reverse Proxy Auth, off
by default: with `DISPATCHARR_TRUSTED_PROXIES` naming the Pi, it signs in
whoever the configured header names on any request from the Pi
(`dispatcharr/utils.py`, `proxy_auth_identity`), so anything on the Pi, or
anyone whose copy of the header the gateway passes on, is any user. Going
back a release needs this one to reverse its migrations first, or
`make backup` from before the move, restored under the earlier pin.

### Dispatcharr in modular mode, its Postgres its own (2026-12-09)

Four containers in gluetun's namespace under the `iptv` profile:
`dispatcharr`, the pin above with `DISPATCHARR_ENV=modular`,
`dispatcharr-celery`, the same pin running its Celery workers and beat,
`dispatcharr-db` on the estate's Postgres through
`config/static/postgres/start.sh`, and `dispatcharr-cache` on the estate's
Valkey. No image is built here for it.

**Why.** The all-in-one image ran PostgreSQL 17 from Postgres's own
repository, started by `pg_ctl` with upstream's settings
(`docker/init/02-postgres.sh` at v0.35.0), and Redis beside it, which this
tree rebuilt the image to replace with Valkey. Modular mode is upstream's
own. The web container waits for an outside Postgres with `pg_isready`,
takes a newer major than its own client, and starts nginx, uWSGI and Daphne
but neither server (`docker/entrypoint.sh`, `docker/uwsgi.modular.ini`). The
Celery container waits for the web's migrations before it starts
(`docker/entrypoint.celery.sh`) and needs no root, so it runs as `PUID` with
every capability dropped. So Dispatcharr's database runs the estate's major,
sized to the VM with the others (`PG_MEMORY_PERCENT`, 8) and refused an
empty cluster beside a full one (the estate's docs/decisions.md, Every
Postgres starts through one start script). Its cache is the estate's Valkey
pin, with nothing rebuilt.

All four share the namespace, as the all-in-one image's processes did, so
each reaches the others on loopback, and the post-rules keep the servers
from anything else (the section on gluetun's post-rules). Valkey holds
nothing durable, since Dispatcharr empties it at every start
(`scripts/wait_for_redis.py`), so it keeps no dump and runs on a read-only
root. A recording reads its channel from uWSGI at `http://127.0.0.1:5656`,
not from the container named `web` that modular mode otherwise asks
(`apps/channels/tasks.py`, `get_dvr_stream_base_url`).

`scripts/dispatcharr-db.sh` makes `CONFIG_ROOT/dispatcharr-db`, and on a
host that ran the all-in-one image it first carries that image's cluster. It
stops Dispatcharr, starts the old cluster with the release that wrote it in
a container with no network, and dumps it. The pinned Postgres makes a new
cluster in a staging directory, the dump is replayed into it in one
transaction, and each table's rows are counted against the old cluster's.
Only then is the directory renamed. The new cluster is made under the
stack's read-only root, `/dev/shm` with it, where initdb picks System V
shared memory, as it does for a cluster the stack makes. The old cluster and
the dump stay until `make dispatcharr-db DROP_OLD=1`. setup.sh's stack step,
`make up`, `restart` and `update` run the script, and once the directory
exists it does nothing. Nothing else makes the directory but `restore.sh`,
so a stack started without it finds the bind missing and Podman refuses to
start the database, rather than an empty one taking the old one's place.

The same script makes Django's secret, `/data/jwt`, or hands it to `PUID`,
before every start. The web makes it as root, mode 0600, and only while it
is missing (`docker/entrypoint.sh`), and Celery, as `PUID`, would read it
empty and wait on its migrations until it gave up (section 8). The web reads
it as root whoever owns it. The web writes the folder as root, so the script
makes and hands over the secret by descriptor (the section on root's reads
and writes in an app's folder).

**What a naive change would break.** Making the directory by hand on a host
that ran the all-in-one image: Dispatcharr migrates an empty database and
looks like a new install, its channels left behind. Moving one of the two
Dispatcharr pins without the other: the web and the workers run different
releases against one schema, which `make validate` refuses. Dropping
`DISPATCHARR_INTERNAL_TS_BASE_URL`: a recording asks for a host named `web`,
which nothing answers. Making the carry's cluster with a writable root:
initdb writes POSIX shared memory into its settings, and the stack's server,
whose `/dev/shm` is read-only, stops at its first start (section 8). Running
Celery as root to read the secret: what it writes, recordings among them,
is root's. Going back to the all-in-one image: it reads only the
old cluster as the carry left it, without anything changed since, so `make
backup` from before the move is the way back.

### Tdarr's `auth` on, with `seededApiKey` and the node's `apiKey` from `TDARR_API_KEY`, and `seededAdminPassword` from `TDARR_ADMIN_PASSWORD` (2026-12-09)

**Why.** Before 3.00.00 Tdarr shipped with authentication off. A new install
now starts with it on and takes the first registration as its administrator.
On, it keeps local bcrypt accounts, and its internal node is refused 401
without a key. With the shared key the node registers.

Given the seeded key and no account, it makes `admin` as it starts, and so
takes no registration from the first start (`create_seeded_api_key` in
`Tdarr_Server_Rust`). Without `seededAdminPassword`, new at 3.12.00, that
password is the key, which the node, `firstrun.sh` and `smoke.sh` all hold,
and Tdarr warns that whoever holds it signs in as `admin`. So `admin` is
seeded with `TDARR_ADMIN_PASSWORD`, which `setup.sh` generates and
`validate.sh` refuses equal to the key. An `admin` made before then keeps
the key as its password, so the `firstrun` step signs in with it and moves
it to `TDARR_ADMIN_PASSWORD` through Tdarr's own `auth/reset-password`, and
leaves one changed in Tdarr as it is. `smoke.sh` fails the key signing in.

At 3.14.00, from empty, anonymous calls to the data API got 401 and the key
was accepted. `admin` signed in with `TDARR_ADMIN_PASSWORD` and not with the
key, and every registration was refused 403. At 3.12.00 a server made without
the password moved off the key through the same call, which answered 201, and
the key kept the API. Without the stack's environment, Tdarr wrote
`"auth": true` and took a first registration (section 8).

**What a naive change would break.** Turning it off to "avoid a second
login" leaves Tdarr open to every WireGuard peer until the gateway's rule is
loaded, and to anything on the Pi after. Dropping `seededAdminPassword` makes
every holder of the API key Tdarr's administrator on a new server.

### Tdarr 3.14.00, pinned by tag and digest (2026-12-18)

**Why.** Tdarr is closed source. Its server ships compiled, in Rust since
3.00.00, and no changelog was within reach, so each release is read from its
image against the one before: its base layers, packages, init scripts,
services and the server's functions by name. At 3.14.00 the server still
holds `create_seeded_api_key`, which makes the seeded `admin` of Tdarr's
`auth` section with `seededAdminPassword`, and both pages still ask jsDelivr
for monaco-editor 0.36.1 alone, which the image built here removes (the next
section). Its base layers, its 431 packages and its init scripts are
3.13.00's, with jellyfin-ffmpeg8 8.1.2 and HandBrake 1.10.2 on Ubuntu
24.04.5, and only Tdarr's own layers are new. The build installs its
packages from an Ubuntu snapshot taken two weeks before the build day and
upgrades them. Each service applies `UMASK` itself, and the
init scripts' branch for a start as a user other than root is not used here.

**What a naive change would break.** Moving the pin unread: no changelog
says what a release changes, and one can change how Tdarr signs people in,
as 2.94.03 did.

### Tdarr 3.14.00, rebuilt here without jsDelivr (2026-12-18)

`media-tdarr:3.14.00`, from `images/tdarr` over
`ghcr.io/haveagitgat/tdarr:3.14.00`, with Monaco served by Tdarr at
`/monaco/vs`.

**Why.** Tdarr's plugin and flow pages open Monaco, its code editor, through
`@monaco-editor/loader`, whose default asks `cdn.jsdelivr.net` for
monaco-editor 0.36.1 (`static/js/main.*.js` at 3.14.00, the server's page
and the node's copy alike), and the image holds no copy of it. No browser
here reaches jsDelivr, so the editor would not open. The image is upstream's
with that one address made `/monaco/vs`, and `min/vs` of monaco-editor
0.36.1 (MIT, 12 MB), fetched from the npm registry against its sha256, in
both public folders.

The build fails if a page asks jsDelivr for anything else or another
release. Tdarr answers its files as JavaScript, CSS and so on, which the
gateway's `nosniff` requires.

**What a naive change would break.** Pulling upstream's image again sends
every admin who opens the editor to jsDelivr, or leaves it empty. A Monaco
other than the one the page asks for fails the build. `validate.sh` holds
the tag to the Dockerfile's, `pull_policy` to never and each `ADD` to the
npm registry's monaco-editor with a sha256.

### Tdarr's `ffmpegVersion` unset (2026-10-08)

**Why.** With `6`, the image's init apt-installs a jellyfin-ffmpeg6 package
downloaded from GitHub at every start, as root
(`/etc/cont-init.d/03-setup-ffmpeg`). Unset, Tdarr uses the FFmpeg its image
carries, jellyfin-ffmpeg8 8.1.2 at 3.14.00.

**What a naive change would break.** Setting it adds an unpinned download to
every start.

### Bazarr 1.6.2, rebuilt here without jsDelivr (2026-11-03)

`media-bazarr:1.6.2`, from `images/bazarr` over
`ghcr.io/linuxserver/bazarr:1.6.2`, asks GitHub for its announcements.

**Why.** Every six hours Bazarr fetches its announcements from
`cdn.jsdelivr.net/gh/morpheus65535/bazarr-binaries@latest`, and only on a
failure the same file from GitHub's raw host (`bazarr/app/announcements.py`
and the scheduler at v1.6.2). Nothing else of its code names jsDelivr, one
comment aside. The image is upstream's with the fallback's address made the
first, and its log line for a failure naming GitHub. It fetches nothing to
build.

**What a naive change would break.** Pulling upstream's image again has
Bazarr ask jsDelivr four times a day. `validate.sh` holds the tag to the
Dockerfile's, `pull_policy` to never and the Dockerfile to no `ADD` at all.

### FlareSolverr v3.5.2, rebuilt here over Debian's current packages, its browser checking certificates (2026-11-16)

`media-flaresolverr:v3.5.2`, from `images/flaresolverr` over
`ghcr.io/flaresolverr/flaresolverr:v3.5.2`, runs a Chromium no older than
the Dockerfile's `CHROMIUM_FLOOR`.

**Why.** Upstream built v3.5.2 on 2026-09-12 with Debian 12's Chromium 152
and has released nothing since. Trivy found 39 CRITICAL and 2,030 HIGH
findings with fixes in it, nearly all Chromium's, code execution among them,
in the one service here that renders untrusted pages.

The build runs `apt-get upgrade` from Debian's archive, which apt checks
against Debian's signed index. It installs Chromium and ChromeDriver at
Debian's newest, puts the driver back in `/app` and deletes the Intel media
libraries as upstream's Dockerfile does. It fails below the floor or on a
driver of another release.

Upstream's `utils.py` also starts Chromium with
`--ignore-certificate-errors` and `--ignore-ssl-errors`, so whoever is on
the tunnel's path could answer for any page or script it loads. Prowlarr
makes each request itself first, with certificate validation at its default,
on, and asks FlareSolverr only when the answer is a Cloudflare challenge
(`src/NzbDrone.Core/IndexerProxies/FlareSolverr/FlareSolverr.cs` at
v2.7.0.5723, v3.0.2.5780 and v3.1.0.5799 alike), so the two switches go.

Upstream's image loaded a page under a forged certificate, where this one
refused it with `ERR_CERT_AUTHORITY_INVALID`. Trivy found 2 CRITICAL and 7
HIGH with fixes in it, none of them reached here. The floor is
156.0.8078.129-1~deb12u1, on which a plain page and a trusted one loaded and
a forged certificate was refused (section 8). `check-tags.sh` names a newer
Chromium in Debian's security archive, and moving the floor to it rebuilds
the image.

**What a naive change would break.** Pulling upstream's image again runs
Chromium 152 and takes any certificate. A release whose `utils.py` no longer
gives the two switches as written fails the build, so its source is read
before its pin moves. `validate.sh` holds the tag to the Dockerfile's,
`pull_policy` to never, the Dockerfile to no `ADD` and the floor to one
Debian release of Chromium. `make smoke` fails a browser below the floor or
ignoring certificate errors.

### Postgres 19 for Jellystat, as the stack's account (2026-12-07)

`postgres:19.0-alpine`, pinned by digest.

**Why.** As on the personal VM, the major moved while nothing held data, the
one time it costs a tag rather than a migration. The gateway's Authentik runs
19 as well. Jellystat 1.1.12 ran on 19.0 from empty as on 18.7, with the
same tables and migrations (docs/records.md). None of 19's incompatibilities
reaches it. The user is named `jfstat` like its database, because Jellystat
first connects to a database named after its user. The image keeps its
socket in `/run/postgresql`, which `/var/run` links to. The drill reads each
dump with the image the stacks pin, so the two cannot drift.

**What a naive change would break.** Naming the user differently logs an
error at every start. Putting 18 back would start an empty cluster under
`18/docker` beside this one's `19/docker`, and Jellystat would migrate it
from nothing. `start.sh` refuses that start, and the next major's beside 19
alike, until the data is carried across by hand
(../../docs/decisions.md, Every Postgres starts through one start script).

### Profilarr V1, Seerr in Jellyseerr's place and Bookshelf in Readarr's (2026-10-08)

**Why.** Jellyseerr's last release was 2.7.3 before the merge into Seerr.
Readarr was retired upstream in 2025. Profilarr V2's README calls it a
closed beta.

**What a naive change would break.** Returning to the old images returns to
unmaintained code.

### Seerr v3.5.2, pinned by tag and digest (2026-11-13)

**Why.** It was read at its tag, commit 18a90b4e, on Node.js 22.23.5. Since
v3.5.0 it closes GHSA-8j73-j6rc-q8xh, by which a request carried its
requester's notification settings, Pushover and Pushbullet tokens, PGP key
and Telegram chat among them, to whoever could read it
(`server/entity/User.ts`, `toJSON`). It also closes GHSA-xc6j-6p6h-p799, by
which `GET /movie/:id` and `/tv/:id` carried other users' e-mail addresses
(`server/entity/Media.ts`, `filter`). It answers 409 to approving or
declining a request no longer pending (`server/routes/request.ts`). An
administrator can change another administrator's account, permissions or
notification subscriptions only as the owner, and their own permissions not
at all. The request API enforces the advanced-request permission, and the
image proxy's cache has a size bound.

**What a naive change would break.** Moving the pin unread: Seerr migrates
its database as it starts, and a migration may have no way down, as v3.5.0's
`RemapOverseerrDeletedStatus` has none, so only `make backup` undoes a move.
Going back before v3.5.0 reopens both advisories.

### No Dragonfly (2026-10-08)

**Why.** Dispatcharr's cache is the estate's Valkey in a container of its
own (the section on Dispatcharr in modular mode), and nothing else here asks
for one, so another would serve nothing.

**What a naive change would break.** Re-adding it is a container with no
client.

### Unpackerr serves nothing and keeps no history on disk (2026-10-27)

`[webserver] listen_addr = ""` and `keep_history = 0` in its rendered
configuration.

**Why.** Unpackerr has a web interface and an API, listening on
`0.0.0.0:5656` unless `listen_addr` is empty, that read and rewrite its
configuration, the \*arrs' API keys with it (`pkg/unpackerr/webserver.go`
and `configapi.go` at 1.1.0). With no `ui_password` it makes one at every
start and logs it in clear. It makes an admin API key too, and tries to
write both into its configuration, which the read-only `/config` refuses
(`password.go`, `apikeys.go`).

With history on, it keeps `unpackerr.history.jsonl` beside that file, to
resume an extract after a restart, and the same mount refuses every write
(`historyfile.go`). On the defaults it listened on 5656, logged the password
and failed five writes. With these it logged "Webserver Disabled", listened
on nothing and wrote nothing. Its extract was the same (section 8).

**What a naive change would break.** The defaults put a password in the log,
which the gateway's Dozzle shows, and an API on `media_apps` that hands out
the \*arrs' keys to whoever holds it. Making `/config` writable to quiet the
errors would let that API rewrite which servers Unpackerr trusts.

### Unpackerr starts under `.env`'s `UMASK` (2026-10-27)

Its entrypoint is the image's shell, `umask "$$UMASK" && exec /unpackerr`,
with `UMASK` in its environment.

**Why.** Unpackerr reads no `UMASK`, and the engine starts it under `0022`,
which takes the group's write from the template's `file_mode` and
`dir_mode`. An extract then lands `0644`, so no other member of `PGID` can
change it (`pkg/unpackerr/start.go` at 1.1.0 logs the umask and sets none).
The shell sets `.env`'s, as the \*arrs and Tdarr apply it, and `exec` hands
PID 1 to the binary, the image's own entrypoint, which still takes the stop
signal. `validate.sh` fails another entrypoint, or a `UMASK` other than
`.env`'s.

**What a naive change would break.** Without it the extracts are `0644`
again. A umask written into the entrypoint parts from `.env`'s. An image
that drops `/bin/sh` or moves `/unpackerr` stops at start, which a pin move
must check.

### Decluttarr in test mode, Janitorr in dry-run until told otherwise (2026-10-08)

**Why.** Both delete things. Private-tracker torrents are tagged `Obsolete`
rather than removed, and removed only once seeding is done, because an early
removal there is a hit-and-run.

**What a naive change would break.** Starting live removes what nobody has
seen it would remove.

### Decluttarr, not Cleanuparr, beside qBittorrent's own excluded file names (2026-12-01)

`excluded_files` in `downloads.yaml` lists programs, scripts and shortcuts,
which `downloads.sh` converges into qBittorrent's Excluded file names.
Decluttarr's bad-file job unselects every other file no \*arr imports,
keeping archives for Unpackerr with the `unpack` profile on.

**Why.** Cleanuparr 2.x is a web application with an account of its own. Its
settings sit in SQLite or Postgres, changed in its UI or through its API. It
has a queue cleaner, a download cleaner, a malware blocker and a blacklist
synchroniser that writes qBittorrent's excluded names hourly. Decluttarr's
settings are a template here, rendered at every `up` and parsed by
`make validate`, with no page, account or database. Its jobs already cover
the queues: stalled, slow, failed, orphaned, missing metadata and bad files.

What Cleanuparr adds is its blocklists. qBittorrent's own excluded names,
declared and converged, refuse such a file as each torrent is added, a step
before any cleaner could. A second cleaner would strike the same downloads,
and Cleanuparr would be one more route, login and database to secure and
back up. Decluttarr v2.2.0's bad-file job keeps media files alone, and with
`keep_archives` the archives Unpackerr extracts too (its README at v2.2.0).
It takes qBittorrent's API key, as every other client does, so its rendered
file holds no WebUI password.

**What a naive change would break.** Running both: each strikes and removes
the same downloads. Dropping the excluded names because Decluttarr unselects
bad files: it acts every ten minutes, and not at all in test mode, so a
program could finish downloading first. Dropping `keep_archives` with
Unpackerr on: Decluttarr unselects the archive before Unpackerr can extract
it.

### Janitorr's policy lives in the template (2026-10-08)

**Why.** It deletes media. Its rules belong in version control. v1.8.0 binds
every client's fields even when disabled and refuses unknown `application`
keys, so the template carries placeholders for unused clients.

**What a naive change would break.** Editing the rendered file loses the
change at the next `up`.

### Janitorr starts once the keys it reads exist, from the `firstrun` step (2026-12-05)

Janitorr reads `JELLYFIN_API_KEY`, and `SEERR_API_KEY` and `JELLYSTAT_API_KEY`
with `requests` and `stats` on, from its rendered configuration. While one is
empty, the `stack` step leaves `janitorr` out of the profiles it brings up and
says so, `make validate` in setup's run notes it and renders the rest rather
than failing, and the `firstrun` step brings Janitorr up once each is in
`.env`. Where Janitorr runs already, that `up` restarts it if its render
changed after it started (the section on renders).

**Why.** Its configuration cannot be rendered without each key, and
`config-render` fails on an empty one, which would fail the `stack` step of a
first install, before the steps that make those keys. The profile, with
`make reload`, is now all Janitorr needs.

**What a naive change would break.** Bringing Janitorr up with the rest on a
first install: `config-render` fails, and every reader's start with it.
Failing `make validate` on the keys, as before: a first install with the
profile on stops before the steps that make them.

### The gateway's Dozzle reads this VM's containers through Dozzle's agent (2026-10-17)

`media-dozzle-agent`, the `logs` profile's, publishes 7007 on `VM_MEDIA_HOST`
from `media_ingress`. It runs the hub's release and refuses actions and the
shell itself.

**Why.** The agent serves a hub the container list and each container's
logs, stats, events and inspect, over gRPC with mutual TLS. Each end
presents one pair and trusts its certificate alone
(`internal/agentcerts/certs.go`, `internal/container/agent/server.go` and
`client.go`), so the pair is the credential.

The other way, the gateway's `DOZZLE_REMOTE_HOST`, is a container API on the
LAN: a socket proxy here would answer anyone who reached it, with no
credential at all. The agent refuses a client without the pair, with the
alert "certificate required" for none and "unknown ca" for another pair
(section 8), and the hub refuses an agent without it.

On `media_ingress` it answers the Pi, and what the hub sends it reaches
little. Its Cloud link would go out from here, which the firewall drops. Its
webhooks, which Dozzle sends to any private address
(`internal/notification/dispatcher/webhook.go`), reach only the network's
other members, Homarr, qui and Jellystat, whose ports the Pi reaches
already.

It runs the hub's release because the hub only marks an agent on another
release outdated (`HostCard.vue`), and an RPC either adds is one the other
lacks. The gateway's `validate.sh` holds the two tags equal while `logs` is
on. The profile is off by default, as `homarr` is, since it needs the
gateway's pair. The agent took 16 MiB and its proxy 18 MiB, beside the VM's
6 GiB.

The agent also answers three reads more: a container's healthcheck runs, a
network and a volume (`internal/container/agent/server.go`). Its proxy
refuses the API's `/networks` and `/volumes`, so the hub's inspect drawer
shows an error for those two. The healthcheck runs, which only Dozzle
Cloud's tools ask for, come from the container inspection it already serves
(section 8).

An agent refuses a hub's container actions and shell when its own
`DOZZLE_ENABLE_ACTIONS` and `DOZZLE_ENABLE_SHELL` are false, and does what
the hub asks while they are unset (`internal/cli/agent_command.go`,
`internal/container/agent/server.go`). This one sets both false, which
`validate.sh` holds, so the refusal rests on neither the pair alone nor the
proxy alone.

**What a naive change would break.** Without the profile the gateway's
Dozzle shows the Pi alone, and this VM's logs are read over SSH. On another
network than `media_ingress` the agent could post the hub's webhooks to the
internet or the rest of the house.

### The agent reaches Podman's API through `dozzle-socket-proxy` alone (2026-11-27)

`dozzle-socket-proxy` is docker-socket-proxy's image running this
repository's whole policy (`config/static/socket-proxy/dozzle-agent.cfg`).
It has no network and answers on a Unix socket in `media_dozzle_socket`,
which the agent alone mounts beside it. No other service mounts Podman's
socket.

**Why.** With its own switches unset, the agent carries out whatever a hub
holding the pair asks: start, stop, restart, remove, update, rollback, exec,
attach and prune are each one RPC (`internal/container/agent/server.go`).
The agent logs each, at Warn with the error when it fails and at Info
otherwise, naming the asking hub's address and its certificate's SHA-256,
which is the pair's own. It logs an exec or attach as it starts as well, but
never commands or input (`internal/container/agent/audit.go`).

So the API's socket is a boundary too. The policy allows `HEAD` and
`GET /_ping`, `GET /version`, `/info`, `/events`, `/containers/json` and a
container's `json`, `logs` and `stats`. That is everything the agent called
while a hub listed, streamed, inspected and charted, seen through a proxy
that logged each request. It refuses the rest, matched on the raw path.
`GET /system/df`, which the agent asks for disk usage, is refused, as on the
Pi, and the agent logs that at Debug.

A hub may also ask the agent what a prune would reclaim, `ListReclaimable`,
which reads the same refused path. A hub asks only with its actions on, and
the gateway's are off. Inspect stays allowed: refused, the agent logged an
error on every container event and showed no health, ports or mounts.

Every allowed read answered 200. A stop, restart, exec, attach, delete,
archive, export, pull, prune, image list, disk usage, network and volume
list, an escaped path and a dot-dot path answered 403. A hub with actions
and the shell on, holding the pair, was refused a stop, a restart, a remove
and an update of a container here, which kept running (section 8).

`validate.sh` fails any other service that mounts the socket or a directory
above it, takes it by `volumes_from` or mounts the agent's socket volume. It
holds the proxy to no network, to a read-only root with no capability and to
its policy line for line, read as HAProxy reads it. `smoke.sh` compares the
policy the proxy started from with the checkout's and asks it each allowed
and refused request.

**What a naive change would break.** The agent on Podman's socket, read-only
or not, rests on its own switches alone: with them unset, it starts, stops,
execs into and pulls for any hub holding the pair. The proxy on upstream's
template serves archive and export, every file in every container. A policy
changed in the checkout reaches the proxy only when it restarts.

### The agent's pair is the gateway's, copied into `.env` (2026-10-17)

`DOZZLE_AGENT_CERT` and `DOZZLE_AGENT_KEY` hold the base64 of each DER on
one line. They reach the agent as root's files, which `host-prep.sh` writes
to `/etc/selfhost-media/dozzle-pair/` and the agent binds read-only with
`create_host_path: false`, never through its environment.

**Why.** `.env` is where every secret here lives, and the backup carries it
encrypted. In the agent's environment, the key would be read by whatever
reads container inspect, and the agent sends every container's environment
to the hub. A file under `CONFIG_ROOT` would sit in a directory the stack's
account owns, and in the plaintext archive.

Dozzle reads a pair from `DOZZLE_CERT_PEM`, then from its files, then from
the pair built into every copy of its image, which anyone holds. It warns at
start when it falls back to that one (`internal/cli/certs.go`,
`internal/cli/agent_command.go`). Without both files Podman refuses to start
the container, as it refuses any bind whose source is missing (observed on
Podman 5.4.2), so the agent never falls back to it.

A new pair changes the agent's `selfhost.dozzle-pair` label, its
certificate, so the next `up` restarts its unit, which reads the new files.
`host-prep.sh` writes the files only with `logs` on and the pair set, each
by a rename and only when it differs, and removes them otherwise.
`validate.sh` holds the pair to what Dozzle asks of it: a certificate and
its key that authenticate each other both ways, as hub and as agent, and are
not expired. The gateway's compares it with its own. `smoke.sh` checks the
files' owner, modes and content against `.env`, and that the running agent
serves that pair and refuses a client holding none.

**What a naive change would break.** A pair in the environment is every
inspect reader's. A bind that makes its missing source, as Docker's default
does, would leave Dozzle presenting its image's pair. Without the label, a
new pair reaches the agent only when something else recreates it.

## The download side

### The download side declared (2026-11-30)

`config/static/downloads/downloads.yaml` declares it. `scripts/downloads.sh`
converges it, from setup's `downloads` step and `make downloads`, and
`make smoke` compares it daily. It holds:

- qBittorrent's categories `tv`, `movies`, `music`, `books` and `manual`,
  each saving to `/data/torrents/<category>` with automatic torrent
  management on
- the file names qBittorrent never downloads
- qBittorrent's working hours, with its scheduler and its alternative
  limits from `.env` (the section on working hours)
- each \*arr's root folder in `/data/media`, with hardlinks and completed
  download handling on
- each \*arr's qBittorrent client, by qBittorrent's API key, in its
  category, removing a torrent once it is imported or failed
- Prowlarr's application for each \*arr that runs, its own qBittorrent
  client in `manual` and its FlareSolverr proxy with the `flaresolverr`
  profile on
- the declared indexers, tagged `declared`.

**Why.** A first run otherwise asks for dozens of settings across six UIs,
each a chance to miss one: a category left at the \*arr's own default,
`tv-sonarr`, which files nothing under `/data/torrents/tv`, or a client
signed in by a password. Each app tests what it is given as it saves it, the
client against qBittorrent and an application against its \*arr. So the
converge sets neither where it does not work, and a save that fails is named
and changes nothing. What is tested against something outside is kept
whatever that answers: an indexer, by its site (the section on what a site
answers), and the FlareSolverr proxy, by a page of Prowlarr's own site, as
long as FlareSolverr itself answers.

The converge ends 0 with all of it in place, 1 where something on this VM is
wrong and 3 where all that is missing waits for something outside that did
not answer, so setup goes on past either, and its last lines name each again.
Prowlarr's definitions come through the tunnel from Prowlarr's own site, and
Profilarr's database from GitHub. `--check` ends 0 or 1, and asks nothing
outside but the household's news server, through SABnzbd's own test.

The API key is what `.env` already holds and every other consumer uses, so
no \*arr stores the WebUI password. What the file does not name is left
alone: a category autobrr makes, another client or an indexer made in
Prowlarr's UI.

Prowlarr can give up waiting for an \*arr as it hands it an indexer. The
\*arr then holds a copy Prowlarr did not record, which Prowlarr's removal
misses. So the converge removes each copy synced from an indexer Prowlarr no
longer has.

**What a naive change would break.** Wiring an \*arr in its UI alone: the
next `make downloads` puts the file's back, and `make smoke` reports it
until then. Giving an \*arr qBittorrent's password: it would hold one more
copy of it. Saving a client or an application with `forceSave`: one that does
not work would pass. Ending 1 for what lies outside: the operator would look
for a fault on this VM that is not there.

### Where downloads come from is the household's to declare (2026-12-01)

Five public indexers ship, chosen by reputation: Nyaa, Knaben, The Pirate
Bay, LimeTorrents and the Internet Archive. Each has a priority, and each
but the archive asks three seeders of a release. Any other is declared by
its Prowlarr definition, and every account as `${NAME}` from `.env`.

**Why.** What may lawfully be fetched depends on what it is and where, which
stays the household's to judge. The Internet Archive is a non-profit library
of films, television, music and books, mostly in the public domain. It needs
no account, and lets the chain be tried from the first install: its
definition is Prowlarr's v11 `internetarchive`, public, searching films,
television, audio and books. Most of its own titles name no quality, which
the estate's copy of its definition supplies (the section on it).

Each candidate was made, tested and searched on the pinned Prowlarr 3.1.0,
through a test host's proxy rather than the tunnel (section 8). Nyaa, the
long-standing anime index, passed with its trusted uploads alone, as did
Knaben, The Pirate Bay and LimeTorrents. 1337x's and EZTV's own pages
answered Prowlarr with Cloudflare's challenge, and Knaben's search reaches
both. Torrent Downloads and Uindex were refused. YTS passed, and every
profile Profilarr syncs scores its releases at -999999 (the section on
Profilarr).

Priority orders releases otherwise equal, the most selective index first.
Three seeders keep out a release nobody can finish, since nothing here seeds
it back. Quality is Profilarr's (the section on it). A private tracker with
no seed limit would make every download a hit-and-run while
`QBITTORRENT_SEED_RATIO` stops the rest at completion, and a public indexer
with a ratio would seed, which `qbittorrent-seeding.sh` fails.

`downloads.sh --expected`, which `make validate` runs, refuses both. It also
refuses a setting that looks like a secret and is not a `${NAME}`, a
`${NAME}` that `.env` lacks and, while `seeding` is false, any private
tracker or seed limit (the section on nothing seeding).

**What a naive change would break.** Writing an account into the file: it is
committed. Declaring YTS: every release it offers is refused under the
profiles Profilarr syncs. Declaring 1337x or EZTV by their own definitions:
Cloudflare refuses Prowlarr, and FlareSolverr would run a browser through
the tunnel for sites Knaben already searches. Declaring a public indexer
with a seed ratio while the ratio is 0: every torrent from it would seed.
Allowing Unknown in a profile for the archive's sake: it would take whatever
names no quality, from every indexer.

### The Internet Archive searched through the estate's own copy of Prowlarr's definition (2026-11-30)

`config/static/prowlarr/internetarchive-quality.yml` is Prowlarr's v11
`internetarchive` with each release's title ending in the quality its item
holds:

- `[WEBRip]` for video unless the title names a source
- `[FLAC 24bit]`, `[FLAC]`, `[ALAC]`, `[MP3 VBR V2]` or `[MP3 <bitrate>]`
  for music
- `[EPUB]`, `[MOBI]` or `[PDF]` for a book, whose title leads with its first
  creator, first name first.

A book's or an album's search looks for its title among the archive's titles
and its author or artist among the item's creators. The directory is mounted
read-only as Prowlarr's `Definitions/Custom`, and `downloads.sh` asks
Prowlarr for a definition update at each converge.

**Why.** Most of the archive's own titles name no quality, 65 of the 78
Radarr found for one film, which every profile rejects as Unknown. For A
Trip to the Moon, 1902, the release Radarr ranked first was a 1080p trailer.
The archive lists each item's formats and creators, which the original
definition does not ask for. Prowlarr joins a list with commas, and its
filters rewrite the line whole, the first rule that matches winning.

Each word is the one the pinned \*arr's own parser reads: WEBRip is
WEBRip-480p, or WEBRip-720p beside a title's 720p. The archive's VBR MP3s
average 174 to 207 kbit/s, LAME's V2. Bookshelf finds a release only by its
author, which the archive's titles seldom name, and its creators write as
Austen, Jane, 1775-1817. A book's search with its author in the archive's
titles matched 26 items for Pride and Prejudice, and with the author among
the creators 101. Prowlarr's templates neither nest nor negate, so the
query's parts each test only what is present.

A custom definition needs a name of its own, and Prowlarr reads it again
only at a definition update, daily and as it starts. A file's own mount
would keep showing Prowlarr the copy from before a pull, which replaces the
file. With the copy, A Trip to the Moon's 21 releases all carried a quality.
Its trailer was refused and Radarr grabbed the film. Pride and Prejudice by
Jane Austen returned 100 releases titled as
`Jane Austen - Pride and Prejudice [EPUB]` (section 8).

**What a naive change would break.** Declaring the original definition
again: most of the archive's releases are Unknown, and Bookshelf matches
none of its books. Mounting the file alone: Prowlarr reads the copy from
before the last pull. Allowing Unknown in a profile instead: it takes
whatever names no quality, from every indexer.

### Words an indexer's releases must not contain, as a release profile given for that indexer alone (2026-11-30)

`must_not_contain` under an indexer, `trailer` and `teaser` for the Internet
Archive, is converged into each \*arr's release profile for that indexer's
copy. In Sonarr and Radarr the profile is named after the copy. In Lidarr
and Bookshelf, whose release profiles keep no name, it is known by the
indexer it is given for.

**Why.** The archive holds trailers beside the films they trail, named as
the films are and often in better quality, so its trailer outranked the film
itself. A release profile for every indexer would refuse a tracker's release
of any title holding the word. What the converge does not own is left alone:
a release profile of the household's own for every indexer, and a 4K Radarr
of its own in Seerr, were left as they were, while each of eight changes
planted in the UIs was reported and put back (section 8).

**What a naive change would break.** A release profile for every indexer: a
title that holds trailer is refused from every source.

### Quality is Profilarr's, from Dictionarry's database (2026-12-01)

`quality:` in `downloads.yaml` names the database's `stable` branch and the
profiles 1080p Balanced, 1080p Efficient and 2160p Balanced, synced into
Sonarr and Radarr daily with the custom formats they score. `downloads.sh`
gives Profilarr the login `ARR_USER` where it has none, clones the database,
checks out the branch and makes each instance. It asks a sync where an \*arr
lacks a declared profile. Seerr's requests use 1080p Balanced, which
`make validate` refuses with the `profilarr` profile off.

**Why.** Prowlarr manages indexers and no quality, so Profilarr manages
quality. The database's profiles are curated and kept current upstream, each
with the custom formats it scores, where a profile made by hand drifts from
the releases. Each asks a score of 20000, which only a release from a group
the database ranks reaches, and scores YTS's, YIFY's and a release naming no
group at -999999, so the Internet Archive's are refused under them and
Radarr's own Any takes those.

The database's default branch is now V2's layout, which V1 cannot read, and
a clone lands on it, so the converge checks out `stable`. It pulls nothing
after the clone, so a change upstream reaches the \*arrs only once the
household pulls it in Profilarr's UI. Lidarr and Bookshelf are left alone:
the database has no profiles for them.

**What a naive change would break.** Leaving the branch at the database's
default: V1 reads nothing from V2's layout. Pulling the database from the
converge: a change upstream would reach the \*arrs unread. Giving Seerr a
curated profile with the `profilarr` profile off: no \*arr would hold it.

### Profilarr answers one request at a time, and no idle connection holds it (2026-12-25)

`GUNICORN_CMD_ARGS` in `stacks/automation.yaml` gives Profilarr's gunicorn a
`gthread` worker of one thread, where the image runs a sync worker, and has
it close each connection once answered, as the sync worker does. Its health
check asks the page the Pi's monitor and Homarr's status dot ask.

**Why.** The sync worker takes a connection and waits for its request, so
one that sent nothing kept every other request waiting until it closed, the
Pi's monitor's among them. `gthread` watches a connection apart from its
thread until something arrives on it.

It has one thread because Profilarr's code expects one request at a time.
Saving an \*arr empties its scheduler and fills it again under no lock, a
custom format is rewritten in place where another request may be reading it,
and the interface reverts several files by a request each, all sent at once,
which meet at git's index. With four threads each of these failed, and an
\*arr's daily sync went missing from the scheduler (docs/records.md,
Profilarr's worker). A second worker would run each scheduled sync again, as
every worker starts a scheduler of its own.

A long request still holds the others, as it did. The health check fails at
its third failure in a row, two minutes apart, and the Pi's monitor at its
third, a minute apart, so neither reports a request of a minute or two. One
that never ended would hold Profilarr until its unit restarted, since the
image's `--timeout 600` ends a sync worker held that long and not a thread.

**What a naive change would break.** More threads or workers, as above. A
keep-alive: gunicorn closes a kept connection after that many seconds, which
Traefik may be sending a request on. A check through curl, which the image
lacks.

### Jellyfin connected to Sonarr, Radarr and Lidarr, and Seerr to Radarr and Sonarr, by the converge, once each one's own first run is done (2026-11-30)

Each \*arr's Emby / Jellyfin connection, `MediaBrowser`, at `jellyfin:8096`
with `JELLYFIN_API_KEY`, updates the library on each import, upgrade, rename
and deletion. With the `requests` profile on, Seerr gets Radarr and Sonarr
with the root folders and the quality profile `requests:` names, and its local
sign-in is off. The `firstrun` step adopts `SEERR_API_KEY` from Seerr's
settings.

**Why.** Each needs a key that exists only after its app's first run.
Jellyfin's is the `jellyfin` step's, and Seerr's setup and key are the
`firstrun` step's. Both steps run before `downloads` (the section on
Jellyfin's first run, and the one on the `firstrun` step). Where either has
failed, the converge waits and says so, then connects the app at the next
`make downloads` or `make reload`.

Seerr saves a server without testing it, so the converge tests it first
through Seerr's own test, and Seerr refuses an update that names the
server's id, "request/body/id is read-only". Local sign-in is turned off
only where Seerr's media server is Jellyfin, whose sign-in must then let
people in. Bookshelf has no Jellyfin connection, and Jellyfin serves no
books here.

**What a naive change would break.** Failing until Seerr's setup is done
fails every fresh install's `downloads` step with the `requests` profile on.
Turning Seerr's local sign-in off while its media server is not Jellyfin: no
one could sign in.

### Prowlarr's and each \*arr's login set where none exists (2026-11-30)

`ARR_USER` with `ARR_PASSWORD`, which the env step generates, set by
`downloads.sh` before anything else it does.

**Why.** With Forms required from `.env` (the section on the \*arrs' API
keys and Forms authentication) and no account, each app's page admits no
one, so a first visit would ask for an account no page could make. One login
serves the five, given each through its API key, and one that exists is left
alone, its password with it. Radarr 7 signs in with its form's
`rememberMe=true` and answers 400 to `on`, which the other four take.

**What a naive change would break.** Relaxing Forms so that a first visitor
makes the account: whoever opened a page first would choose it. Replacing a
login that exists: an account changed in the UI would be lost.

### The \*arrs' API keys and Forms authentication from `.env` (2026-10-08)

**Why.** Every request reaches the VM from `PI_LAN_IP`: Traefik's, whoever
it proxies for, and every container's on the Pi after Podman's masquerade.
`DisabledForLocalAddresses` would exempt all of them. The keys in `.env`
also let Unpackerr, Decluttarr, Janitorr and Prowlarr be configured without
copying them out of four UIs. At Sonarr v4.0.20, `Sonarr:Auth` binds
`ApiKey`, `Method` and `Required` (`Bootstrap.cs`, `ConfigFileProvider.cs`).
The environment wins over the UI.

`validate.sh` fails an \*arr that lacks any of the three, Bookshelf's under
`READARR__`. Radarr 7 adds two settings a UI could choose. One is `Required`
`DisabledForLocalhost`, which admits whatever reaches it on loopback, and in
gluetun's namespace every tunnelled service, qBittorrent, Prowlarr and
FlareSolverr's browser among them, shares Radarr's loopback. The other is
`Method` `Oidc`, whose `/login/sso` sends a browser to `/login` while the
method is Forms (`UiAuthorizationHandler.cs`, `AuthenticationController.cs`
at v7.0.3.10918, section 8). `validate.sh`'s `Enabled` and `Forms` refuse
both.

Prowlarr 3, on .NET 10, takes the same three variables and adds no setting
of the kind. It answers a request marked `X-Requested-With: XMLHttpRequest`
without a session with 401 rather than sending it to the login, which a
browser's page request is not (`AuthenticationBuilderExtensions.cs` at
v3.1.0.5799). It answered 401 without the key and with a wrong one and 200
with it, and sent a browser's `/` to `/login` (section 8).

**What a naive change would break.** Removing the variables hands the choice
back to a UI setting that every peer satisfies.

### Bazarr's login is `ARR_USER`'s, set by `downloads.sh` where it has none, and `make smoke` fails until it is (2026-12-01)

The check fails while Bazarr's page at `/` carries its API key to an anonymous
request. `downloads.sh` sets Form authentication through Bazarr's API, by the
key the `firstrun` step adopts from its settings, and leaves a login that
exists alone.

**Why.** Bazarr 1.6.2 ships with no login (`auth.type` null), and with none
writes its key into the page it serves anyone. With Form or Basic, it writes
the key only into a signed-in session's (`bazarr/app/ui.py`, `catch_all`).
Its API takes the key alone whatever the login (`api/utils.py`,
`authenticate`), so an anonymous API call cannot tell the two apart, as its
image showed (section 8). The check also looks for the key from `.env`,
should the name the page gives it change. Under Basic, `/` answers 401, so
Bazarr's healthcheck takes 401 as well as 200, as the check does.

Its key exists only once Bazarr has started, under `auth` in
`config/config.yaml`, so the `firstrun` step adopts it, as it adopts Seerr's,
and the converge then sets the login by it. `POST /api/system/settings` takes
`settings-auth-password` and stores its MD5 as Bazarr's own form does. That
MD5 is unsalted (`utilities/helper.py`, `check_credentials`), which costs
nothing against `ARR_PASSWORD`'s 24 random characters.

**What a naive change would break.** Seeding a login into Bazarr's
`config.yaml` before its first start, as qBittorrent's account is: the file
is Bazarr's to write as it first starts, and its API sets the same login
once it has. Probing Bazarr's API anonymously: it answers 401 with no login
at all. A healthcheck that takes 200 alone, as `curl -f` does, holds Bazarr
unhealthy under Basic, and with it the stack step's `up --wait` and
`make smoke`.

### Lidarr loads no plugin (2026-10-27)

An empty, read-only tmpfs at `/config/plugins`, owned by `PUID`.

**Why.** Lidarr loads, at every start, any assembly under
`/config/plugins/<owner>/<name>/`, and installs one from any GitHub
repository's release on an `InstallPlugin` command, for whoever holds its
API key or a session (`src/NzbDrone.Host/Bootstrap.cs`,
`src/NzbDrone.Core/Plugins/InstallPluginService.cs` at v3.1.6.5079). Nothing
switches either off. The key is Homarr's, Unpackerr's and Decluttarr's too,
and a plugin would run as Lidarr, with all of `DATA_ROOT` writable.

Read-only, the folder takes nothing, as Lidarr's account or as root, and
holds nothing to load. Owned by `PUID`, the image's chown at start passes it
by, where a root-owned one made it warn at every start. `validate.sh` fails
the mount missing or writable. Run so, Lidarr was healthy with its plugins
and health empty, and a write was refused (section 8).

**What a naive change would break.** Removing the mount, or making it
writable, lets anything holding `LIDARR_API_KEY` run code in Lidarr at its
next restart, with the whole library writable.

### Prowlarr's own qBittorrent client, in the category `manual`, by qBittorrent's API key (2026-12-01)

**Why.** Prowlarr's search page offers a release to grab, which fails
without a client. `manual` keeps such a download apart from every \*arr's
category, so no \*arr imports or removes it, and Decluttarr, which works
through the \*arrs' queues, leaves it alone. qBittorrent still stops it as
it completes.

**What a naive change would break.** Giving it an \*arr's category: that
\*arr would list a download it never asked for, and could import or remove
it.

### An indexer is in place whatever its site answers, in Prowlarr and in every \*arr that can search it (2026-12-25)

`downloads.sh` makes a declared indexer in Prowlarr switched off, waits until
each \*arr has its copy, tests it against its site and switches it on with
`forceSave`, one indexer at a time. It then compares each \*arr's copy with
what Prowlarr hands it, and puts one that is missing or differs right in the
\*arr itself, past the \*arr's own test. A site that does not answer is
named last and leaves the status 0. `--check` asks no site. It notes each
indexer Prowlarr holds back, since when and until when, and fails one that is
missing, or not as declared, in Prowlarr or in an \*arr.

An account or a setting the site refuses fails the converge. Prowlarr's words
for a refused account are a 401, a 403, the site's login page again or what
that page says, and the last three count as one only for an indexer that has
an account, since a public site that is down gets the same words. Each
converge asks the site of an indexer with an account, as nothing else tells
that it stopped working. A list's choice the definition has not got fails too,
as Prowlarr saves it with `forceSave` and then fails at each search. So does a
definition Prowlarr cannot read, and one it does not have, with the status 3
where Prowlarr could not fetch its definitions. What Prowlarr says of a failed
request ends with the address it asked, which can hold an account's key or
password, so the converge cuts that off wherever it reads a refusal. A Usenet
indexer whose site does not answer is 3 as well: Prowlarr asks such a site
what it carries as it switches the indexer on, whatever it is told, and leaves
it switched off.

**Why.** Nobody here can mend a public site that is down or that Cloudflare
keeps Prowlarr from, and each is asked from Mullvad's addresses, which a site
may refuse one day and serve the next. An indexer refused as it is saved
would be missing until someone ran the converge at a better hour. Prowlarr
has a back-off of its own for one it holds: a minute after the first failure
and a day at most after many, ended by the first answer, with the site asked
at an \*arr's next search or RSS sync. Four sites that failed, then answered,
were each asked by every \*arr within 23 minutes, with nothing run (section
8). So the converge has nothing left to do, which is why it ends 0.

Prowlarr tests an indexer made switched on even with `forceSave`, and tests
neither one made switched off nor one changed with `forceSave`
(`ProviderControllerBase.cs`). An \*arr does the same with its copy, whose
test also refuses an indexer with no release of the \*arr's own categories
among its latest, "Query successful, but no results in the configured
categories". LimeTorrents' definition files every latest release but a
series' under Other, so Radarr, Lidarr and Bookshelf refused it for good,
though a search of it finds films and albums by category. Held past that
test, it serves their searches.

One indexer at a time, as Prowlarr fills in two copies for one \*arr at once
from the same fields. Three made together left Radarr's copy of The Pirate
Bay with LimeTorrents' address and categories, and nothing in Prowlarr said
so (section 8).

**What a naive change would break.** Making an indexer switched on: one whose
site is down is refused and missing. Switching it on before each \*arr has
its copy: Prowlarr offers that \*arr another, which it refuses, and the first
stays switched off. Making several at once: an \*arr's copy of one searches
another. Failing `make smoke` over a site: it would fail each day for what
nobody here can mend. Reading a site's feed in `--check`: one Prowlarr holds
back answers 429, and one that hangs outlasts the check. Adding Other to the
\*arrs' categories for LimeTorrents' sake: every indexer's Other would reach
them, programs and fakes among them.

### qBittorrent's account seeded before its first start, PBKDF2 as 5.3.2 stores it, in its `[WebUI]` section (2026-10-08)

**Why.** Its password otherwise exists only in a log line, and every
consumer needs it. The hash is `PBKDF2-HMAC-SHA512`, 100000 iterations,
16-byte salt, 64-byte key (`src/base/utils/password.cpp`). A login with the
seeded password was accepted and a wrong one refused (section 8).

The WebUI's settings are a `[WebUI]` section of their own. As it first
starts on a file, qBittorrent moves any `[Preferences]` `WebUI\` keys there
over what `[WebUI]` holds, and reads them nowhere else after
(`src/app/upgrade.cpp`, `migrateWebUISettings`). So `seed.sh` seeds
`[WebUI]`, and compares and converges each key where qBittorrent will read
it at its next start, as `setup.sh` adopts the API key. A release before
5.3.0 does not read `[WebUI]` and starts without the account, so going back
is to the archive from before the move (section 8).

The name is written as plain INI. Qt reads it back otherwise when it holds a
comma, a semicolon, a quote or a backslash, or starts with `@` or a space or
ends with one. It rewrites the name at its next save when it holds an equals
sign or a control character (`qsettings.cpp`). So `seed.sh` refuses such a
name in every mode, and `validate.sh` refuses it by the same pattern,
`QBT_USER_REFUSED` in `scripts/lib.sh`.

**What a naive change would break.** Letting qBittorrent generate one means
copying it out of the log into four places. Comparing `[Preferences]` alone
fails `make reload`'s seed step once qBittorrent has moved the keys, and
converging there changes nothing qBittorrent reads.

### qBittorrent bound to `wg0`, localhost authentication on (2026-10-08)

**Why.** Belt and braces inside the namespace. The namespace's loopback is
shared by every member, FlareSolverr's browser included, so an auth bypass
for localhost would hand qBittorrent to anything that browser runs.

The smoke test reads both bypasses from qBittorrent's live preferences. Its
own anonymous request reaches qBittorrent from the VM's own address, which
netavark leaves as it is (observed on Podman 5.4.2), and which the localhost
bypass does not admit (`isAuthNeeded` in `webapplication.cpp` at 5.3.2).

A forwarded address is believed from the Pi only as far as the nearest hop
it does not vouch for (`resolveForwardedClientAddress`,
`src/base/utils/net.cpp`), so a client behind Traefik cannot choose the
address its failed logins count against.

**What a naive change would break.** Enabling "bypass authentication for
localhost" to save a password entry hands qBittorrent to anything in the
namespace. Enabling the subnet whitelist for the LAN, to skip a second login
behind Authentik, admits the Pi and everything on it.

### The port-forward hook returns at once (2026-10-08)

**Why.** gluetun runs the up command synchronously before it starts the
port's keep-alive (`portforward/service/start.go`). A ProtonVPN mapping
lapses within a minute without one. The retries run detached, writing to
gluetun's own stdout, because gluetun also waits for the command's pipes to
close. It returned in 82 ms.

**What a naive change would break.** A hook that waits for qBittorrent can
lose the forwarded port it is waiting to set.

### qBittorrent keeps to its alternative limits through the working hours, by its own scheduler (2026-12-21)

`working_hours` in `downloads.yaml` gives the household's working hours,
weekdays from 08:30 to 19:00, by `TZ`. `downloads.sh` sets qBittorrent's
alternative limits from `QBITTORRENT_WORK_UP_LIMIT` and
`QBITTORRENT_WORK_DOWN_LIMIT`, 250 and 2500 KiB/s by default, with µTP held
to them, and turns its scheduler on for those days and times. Empty or 0 is
no limit. The global limits, none by default, hold outside the hours. The
converge then sets the mode the hours give, and `--check` notes one switched
by hand. Without the block, the scheduler is left as it is.

**Why.** The work network's calls and tunnels share the line, and a full
upload queues each of them behind it ([the work network's
plan](../../docs/plans/work-vlan.md), section 2.3). Nothing here seeds, but
a torrent uploads while it downloads, trading pieces, and a full download
delays the tunnels' replies too. qBittorrent's own scheduler switches its
limits by the container's clock, which runs in `TZ`, so the cap holds with
nothing else running.

qBittorrent 5.3.2's scheduler reads the clock every 30 seconds and switches
only when its answer changes (`bandwidthscheduler.cpp`), and turning it on
while it is on does nothing (`sessionimpl.cpp`,
`setBandwidthSchedulerEnabled`). A request that turns it on and moves its
times turns it on first, by the times it held (`appcontroller.cpp`,
`setPreferences`). So the converge sends the times, then turns the scheduler
on, then switches the mode itself where it differs from the hours. It skips
the minute after the hours begin or end, which the scheduler may not yet
have reached. A switch made by hand holds until the scheduler's next, so
`--check` notes it and `make downloads` puts it back.

A span past midnight with its days named holds the alternative limits all
day on every day it does not name (`bandwidthscheduler.cpp`,
`isTimeForAlternative`), so `from` comes before `to`. qBittorrent takes each
limit in bytes a second, reads it as a 32-bit integer and keeps whole KiB
(`appcontroller.cpp`). So `.env` gives KiB/s, as its options show them, up
to 2097151. µTP is held to the limits, qBittorrent's default, or a peer on
it would pass them.

**What a naive change would break.** A cap at all hours, or the global
limits in place of the alternative ones: every download slows, since a
swarm favours the peers that give (the next section). Leaving µTP out: the
cap holds only TCP's peers. Times unquoted: YAML reads `19:00` as 1140,
which `make validate` refuses. A span past midnight with days named: the cap
holds all day on the days it does not name.

### Nothing seeds (2026-12-21)

`seeding: false` in `downloads.yaml`, which `downloads.sh --expected` holds
to a `QBITTORRENT_SEED_RATIO` of 0. It refuses a private indexer, an
indexer's `seed_ratio` or `seed_time` and a share in slskd's template, since
sharing on Soulseek is seeding. A Usenet indexer, `usenet: true`, passes:
Usenet uploads nothing.

`qbittorrent-seeding.sh` holds the running apps to the rule too. It fails a
torrent that would seed on, a private tracker's among them. In Prowlarr, it
fails an enabled private indexer and any indexer's Seed Ratio, a
semi-private one's included. In autobrr, it fails an action that takes a
private tracker's releases, whatever it hands them to, and a qBittorrent
action with a Ratio limit.

**Why.** qBittorrent's queue pauses each torrent the moment it completes,
and its share limit, a ratio of 0, stops it (the next two sections). The
rule makes that a declaration the checks hold, so a later edit cannot
quietly seed. The file declares only what the estate adds, so what an app's
own page adds is read from the app: an indexer's Seed Ratio, or an autobrr
action's Ratio limit, reaches each torrent as a limit of its own, over the
global 0. A private tracker requires seeding, and each of its downloads
would be a hit-and-run, so none may be declared or enabled until the rule
changes. Uploading while a torrent downloads is how BitTorrent trades
pieces, and stays: a swarm favours the peers that give, so a cap slows
every download. It is capped through the working hours alone (the section
on them).

**What a naive change would break.** Capping qBittorrent's upload at all
hours to stop the pieces it trades while downloading: every download slows.
Declaring a private tracker with a seed limit while `seeding` is false:
`make validate` refuses it, rightly, since nothing would seed it. Noting a
private indexer, or an autobrr action for one, rather than failing it: each
of its downloads is a hit-and-run.

### No seeding by default (2026-12-01)

One global share limit, a ratio of `QBITTORRENT_SEED_RATIO`, 0, with the
action Stop, both time limits off and the limits matched as any, converged
through qBittorrent's API by `qbittorrent-seeding.sh`. With the queue, it is
how qBittorrent keeps the household's rule (the sections on nothing seeding
and on the queue).

**Why.** qBittorrent 5.3.2 applies share limits as a torrent finishes and
every ten seconds after, and, matched as any, its default, stops a torrent
at the first it reaches (`sessionimpl.cpp`, `processTorrentShareLimits`).
Every finished torrent has reached a ratio of 0. Matched as all, a torrent
seeds on until it has reached every limit it has, so a Seed Time an \*arr
hands a public indexer's torrent seeds it past the ratio's 0 (section 8).

Stop, because Sonarr 4.0.20 counts a stopped torrent past its limit as done
with: it imports by moving and, with Remove Completed on, removes the
torrent and its data (`QBittorrent.cs`, `CanMoveFiles`), while its client
test refuses Remove outright. The ratio is the only global limit because the
\*arrs give a torrent only what its indexer sets and leave the rest to the
globals (`QBittorrentProxyV2.cs`, `AddTorrentSeedingFormParameters`), the
inactive limit always.

At 0, the one field a private indexer needs is its Seed Ratio, which the
script checks for in Prowlarr, and autobrr's actions are held to it too (the
section on autobrr's actions). A force-started torrent ignores every limit,
so one seeding fails the check.

**What a naive change would break.** A global time limit of 0, instead or as
well, turns every private indexer that sets only a ratio into a hit-and-run.
Remove, or Remove with content, takes the torrent before an \*arr imports
it, and Sonarr then refuses the client. A limit set only in qBittorrent's
options has nothing to put it back. Matching as all turns any indexer's Seed
Time into seeding.

### With seeding false, qBittorrent's queue holds no completed torrent (2026-12-21)

`qbittorrent-seeding.sh` holds qBittorrent's queue, which `seed.sh` turns
on, at no active uploads, `max_active_uploads` 0, with slow torrents
counted. With `seeding` true, a queue left so gets qBittorrent's default of
3 back.

**Why.** The share limit stops a torrent at qBittorrent's next status
update after it completes, within one and a half seconds, and every ten
seconds after (`sessionimpl.cpp`, `processPendingFinishedTorrents` and
`processTorrentShareLimits`). It stops it only by the limits that torrent
answers to, so a ratio of its own, such as an indexer's Seed Ratio, seeds it
on. libtorrent 2.1.3 sorts its queue again the moment an auto-managed
torrent completes, and with no place for a seed pauses it, whatever its
share limits, and drops its peers (`torrent.cpp`, `finished`,
`session_impl.cpp`, `auto_manage_torrents`). Slow torrents are counted, or a
seed uploading to no one would take no place and start again for the next
peer (`torrent.cpp`, `is_inactive`). qBittorrent 5.3.2 hands libtorrent the
three settings as they are, 0 included (`sessionimpl.cpp`,
`loadLTSettings`). Sonarr 4.0.20 reads a queued seed, `queuedUP`, as
complete (`QBittorrent.cs`, `GetItems`), so it imports as before, and
removes the torrent once the share limit has stopped it.

**What a naive change would break.** Leaving slow torrents out of the
count: a seed with no peers starts again and seeds whoever asks next.
Holding the queue at 0 with `seeding` true: nothing seeds, a private
tracker's torrent included, and each download from one is a hit-and-run.
Turning the queue off in qBittorrent's options: until `make reload` puts it
back, a torrent with a ratio of its own seeds to it. A force-started torrent
is outside the queue, as it is outside the share limits, and fails the
check while it seeds.

### With the ratio at 0, only a private tracker's torrent seeds (2026-10-08)

`qbittorrent-seeding.sh` fails a torrent not marked private that seeds on,
by a ratio limit of its own or its category's, a share limit action of
Enable super seeding or a time limit matched as all. It fails an enabled
public indexer in Prowlarr with a Seed Ratio too. It notes a private
tracker's torrent seeding so, and a semi-private indexer's Seed Ratio. With
`seeding` false, the default, it fails both (the section on nothing
seeding).

**Why.** Anyone can join a public torrent's swarm. qBittorrent 5.3.2 reports
each torrent's private flag from its metadata and the ratio and time limits
it answers to: its own, its category's or the global ones. It reports
whether the torrent super seeds, and its own share limits mode, Default
unless set (`serialize_torrent.cpp`). The check resolves Default as
qBittorrent does, through the category, its parents and the global mode
(`torrentimpl.cpp`, `effectiveShareLimits`, `sessionimpl.cpp`,
`categoryShareLimits`).

An action of Enable super seeding, the torrent's own or its category's,
keeps a torrent seeding once it reaches a limit (`sessionimpl.cpp`,
`processTorrentShareLimits`), so a check of ratios alone would pass it. An
\*arr hands each torrent its indexer's Seed Ratio as a ratio limit of its
own: any but 0 seeds it, a negative one without limit (`torrentimpl.cpp`,
`setShareLimits`). A Seed Time alone seeds nothing under the global 0, which
stops the torrent first, matched as any (section 8).

**What a naive change would break.** Failing every torrent that seeds on: a
private tracker's must, or it is a hit-and-run. Only noting public ones: the
check would pass while they seeded. Failing a semi-private indexer's Seed
Ratio: its tracker may ask for one, and any of its torrents not marked
private fails as it seeds.

### autobrr's account is made before it serves anyone, and its key as that account (2026-12-04)

`autobrr-account.sh` makes `AUTOBRR_USER`, `admin` where empty, with
`AUTOBRR_PASSWORD`, which the `env` step generates, by autobrrctl's
`create-user` on a one-off that joins no network. `make up`, `make restart`,
`make update` and the `stack` step run it before any unit starts. Once the
stack serves, the `stack` step makes `AUTOBRR_API_KEY` through autobrr's own
API, signed in as that account, with `filters:read`, `indexers:read`,
`feeds:read` and `releases:read`, named `estate`, and deletes every older
key of that name. A key that is empty, refused or short of a scope is
replaced, and one made by hand that is replaced is noted, since it still
works.

**Why.** autobrr's onboarding makes its one account for whoever opens it
first while it has none (`internal/http/auth.go` at v1.94.0), as Homarr's
and qui's would, so the account is made before autobrr first serves. autobrr
holds one account at most (`internal/database/user.go` at v1.94.0), so one
that exists is left alone, its password with it. `create-user` reads the
password from its standard input when that is not a terminal
(`cmd/autobrrctl/main.go`), so it is never an argument. The one-off only
writes autobrr's database, and autobrr's own namespace is gluetun's, which
exists only while gluetun runs, so it joins none.

autobrr makes every key itself, replacing one a request supplies
(`internal/api/service.go`, `Store`), keeps each in its database, hashed and
scoped, and takes none from its environment (`internal/config/config.go`).
So only autobrr can make the key, for an account signed in, once it serves.
The fourth scope is Homarr's: its autobrr widget reads release statistics
(`packages/integrations/src/stats/providers/autobrr.ts` at Homarr v2.17.1),
which autobrr refuses a key with the other three alone (403).

**What a naive change would break.** Leaving the account to autobrr's
onboarding leaves it to whoever opens autobrr first. Replacing an account
that exists loses a password changed in the UI, and autobrr refuses a second
account. Seeding a key that `setup.sh` generates through
`autobrrctl db:seed`, which the image carries and which runs any SQL file
against autobrr's database (`internal/database/tools/seed.go`), would write
autobrr's internal `api_key` table from outside, while autobrr holds it
open, to do what `Store` deliberately refuses. Dropping `releases:read`
leaves Homarr's widget refused.

### autobrr keeps its own password, behind the admin route (2026-12-04)

autobrr's route is on `chain-admin`, and behind it autobrr asks for its own
account's password. Its other sign-in modes, OpenID Connect, forward
authentication and none at all, are off unless configured, and none is.

**Why.** autobrr's OpenID sign-in needs autobrr itself to reach Authentik,
for discovery as it starts and for each code exchange, server to server.
autobrr lives in gluetun's namespace, whose one way out but the tunnel is
`FIREWALL_OUTBOUND_SUBNETS`, every port to each address it names, and the
Pi is refused there (the section on no outbound exception for the Pi). A
rule admitting the Pi's 443 alone would still give the namespace,
qBittorrent included, a path outside the tunnel to everything Traefik
serves. The password behind forward authentication is the second lock the
\*arrs keep as well.

**What a naive change would break.** Adding the Pi to
`FIREWALL_OUTBOUND_SUBNETS` so that autobrr reaches Authentik opens the DNS
path that section refuses. Turning autobrr's own sign-in off leaves forward
authentication as the one lock on a service that can push torrents into
qBittorrent.

### autobrr's qBittorrent actions are held to the Seed Ratio and Seed Time Prowlarr gives the same tracker (2026-10-08)

`qbittorrent-seeding.sh` reads them through `AUTOBRR_API_KEY`, the key the
`stack` step makes (the section on autobrr's account above). This holds with
`seeding` true. With it false, the default, no action may take a private
tracker's releases, and none may give a torrent a Ratio limit (the section
on nothing seeding).

**Why.** autobrr v1.94.0 sends a torrent's ratio and seeding time only when
its action's are above 0, the ratio to two decimal places
(`internal/action/run_qbittorrent.go`, go-qbittorrent's `domain.go`), and
never an inactive limit. A limit sent none comes from the torrent's
category, its parents, then the global one (qBittorrent 5.3.2,
`torrentimpl.cpp`, `effectiveShareLimits`, `sessionimpl.cpp`,
`categoryShareLimits`): the 0 its form calls no limit is, here, a stop at
completion.

The torrent stops at whichever limit it reaches first, matched as any
(`sessionimpl.cpp`, `processTorrentShareLimits`). So a ratio may not be
below the tracker's Seed Ratio, and a time limit, the action's Seed time or
a category's seeding or inactive limit, may not be shorter than its Seed
Time or a longer Pack Seed Time. A category matched as all only holds the
torrent longer.

Prowlarr syncs the Pack Seed Time to Sonarr for season packs and to Lidarr
for discographies, and not to Radarr (`Applications/Sonarr/Sonarr.cs`,
`Lidarr/Lidarr.cs`, `Radarr/Radarr.cs`). A filter may take packs and single
releases alike, and nothing in an action says which, so every action is held
to it, a film's too, and the failure names which of the two it fell short
of. A tracker with no Seed Time is held to its ratio, and any time limit
fails. The category is read as autobrr sends it, trimmed.

An action holding a template, filled per release
(`internal/domain/action.go`, `ParseMacros`), is judged by the lowest limit
any category would give, or none, as a new category has no limits of its own
(`sessionimpl.cpp`, `addCategory`). Prowlarr's Seed Ratio is where each
private tracker's ratio is already recorded and synced to the \*arrs, so the
script reads it there rather than from a second copy in `.env`, which would
be one number for trackers that each set their own, and could drift from
Prowlarr's.

The two are matched by the tracker's host, or a subdomain of it, autobrr's
definition URLs and base URL against Prowlarr's `indexerUrls` and
`legacyUrls`. A Torznab feed read through Prowlarr is matched by the indexer
ID in the feed's URL. autobrr's generic feeds all say `private`
(`definitions/generic_torznab.yaml`), so a feed with no match is noted and
not judged. A private tracker Prowlarr lacks is held to seeding at all, the
Prowlarr check's own floor. An action that hands the release to an \*arr is
noted.

A key autobrr refuses, or that lacks a scope, fails the check, which names
`make reload` as the remedy. With the key empty the check fails once
`GET /api/auth/onboard` answers 503, autobrr having an account, and before
that, at 204, notes that autobrr can have no filters.

**What a naive change would break.** Taking autobrr's "0 is no limit" at its
word makes every action without a ratio a hit-and-run on a private tracker
under the default 0. Judging the ratio alone passes an action whose Seed
time, or whose category's time limit, stops the torrent first. Holding each
action to the Seed Time alone passes one that stops a season pack short of
the tracker's Pack Seed Time. The conservative rule only over-holds an
action that takes no packs, whose remedy, clearing its Seed time so it seeds
to its ratio, is the one already advised.

Skipping an empty key quietly leaves autobrr's actions unjudged for good.

### Seeding is judged from Prowlarr and qBittorrent, and an autobrr action or an indexer added to an \*arr itself is noted (2026-11-30)

**Why.** Judging the rest means reading every \*arr's indexers and its
client's category, and autobrr's actions, each through its own API, for a
case that arises only when an indexer is added outside Prowlarr, which syncs
the household's. `make seeding` fails a public indexer's ratio in Prowlarr,
and `qbittorrent-seeding.sh` names an autobrr action for a private tracker.

**What a naive change would break.** Adding an indexer in an \*arr directly
passes every check until one of its torrents seeds, and so, with `seeding`
true, does an autobrr action for a public tracker.

### SABnzbd, every \*arr's Usenet client, with the `usenet` profile on (2026-12-15)

It listens in gluetun's namespace on 8085. `seed.sh` writes its
`sabnzbd.ini` before its first start with the port, its keys from `.env`
(`SABNZBD_API_KEY`, `SABNZBD_NZB_KEY`), `ARR_USER`'s login, its folders
under `/data/usenet` and `PI_LAN_IP` alone in `xff_trusted_hosts`.
`downloads.sh` converges the rest:

- a category for each of qBittorrent's, saving under `/data/usenet/complete`
- the release check off and no script folder
- every extension `excluded_files` names failing its download
- NZBs fetched by URL checked against their certificates
- the household's news servers from `.env`, over TLS with the certificate
  checked strictly, `ssl_verify` 3
- each \*arr's client and Prowlarr's, named SABnzbd as Decluttarr expects,
  by its API key, in the \*arr's own category, removed once the profile is
  off.

**Why.** The image gives SABnzbd a host and no port, so it listens where its
ini says, and its default, 8080, is qBittorrent's in the namespace they
share. So the file is written before the first start, which is why
`make reload` seeds a missing file. SABnzbd has no login by default and
counts every private address as local, so without one anyone who reached its
page, any container on `media_apps` among them, could read its key.

From 5.2.0 SABnzbd believes `X-Forwarded-For` only from the addresses in
`xff_trusted_hosts`, and from every private address while the list is empty
(`xff_trusted_networks`, `misc.py`). Its sign-in's cooldown counts guesses by
the client that header names (`login_cooldown_remaining`, `security.py`), so
with the list empty a container on `media_apps` could name a new client with
each guess and never wait. With the Pi's address alone, a header from any
other peer has its request refused, and the gateway's clients keep their own
addresses, as Traefik writes them. Its API will not set the list, so
`seed.sh --converge` writes it into a file made before, and `--check` notes
one that trusts more.

Its server test with a masked password tests the password it holds
(`api.py`, `test_nntp_server_dict`, at 5.2.0), so a changed password in
`.env` shows as the test failing and is sent again. It makes its default
categories the first time it lists them, replacing any made before, so the
converge lists them first. Its strict check wants the server's name in its
certificate and a chain to certifi's bundle, which SABnzbd points Python at
as it starts.

**What a naive change would break.** Starting SABnzbd before its ini exists:
it binds 8080 beside qBittorrent. `ssl_verify` below 3: a certificate for
another name, or none, would carry the account's password. A script folder:
a category could run anything on what a stranger posted. An empty
`xff_trusted_hosts`: any container beside it may name the client its
sign-in's cooldown counts.

### A Usenet indexer is declared with `usenet: true` (2026-12-01)

Its key is a `${NAME}` from `.env`, and it needs the `usenet` profile. The
seeding rules pass it by, and a torrent's settings, `private`, `seed_ratio`,
`seed_time` and `min_seeders`, are refused on it. None ships, as each needs
a paid account. Prowlarr 3.1.0 has one definition for them, `Newznab`, each
provider a preset of it, chosen by `baseUrl`.

**Why.** Prowlarr calls every Newznab indexer private, which the seeding
rules would refuse as a tracker that requires seeding, and Usenet uploads
nothing.

**What a naive change would break.** Declaring one without `usenet: true`:
refused as a private tracker. Declaring one with the profile off: no \*arr
could download what it finds.

### slskd, with the `soulseek` profile on, configured by its rendered file alone (2026-12-01)

`config/templates/slskd/slskd.yml.tmpl`, rendered by config-render, is
mounted read-only, the directory and not the file, as `SLSKD_CONFIG`. slskd
runs as `PUID` on a read-only root with no capability, in gluetun's
namespace on 5030. Its web interface may change neither its settings nor
files, needs `ARR_USER`'s login, serves plain HTTP to the gateway's Traefik
and listens on IPv4. It shares nothing, by the household's rule.

It has two API keys, each taken from its holder's fixed address alone:
soularr's, readwrite, and with the `aurral` profile Aurral's, an
administrator's (the section on Aurral's key). It has no release check, no
log on disk and no part in Soulseek's distributed search, having nothing to
answer with. Its Soulseek listener, 50300, is refused on `media_apps` by
gluetun's post-rules, and no peer reaches it through the tunnel. The env
step generates its Soulseek account, `SLSKD_SOULSEEK_USERNAME` with
`SLSKD_SOULSEEK_PASSWORD`.

**Why.** slskd's defaults are a login of slskd and slskd, an HTTPS listener
with a certificate of its own, a release check and both address families,
with Kestrel on `[::]`, which fails where the namespace has no IPv6.
`remote_configuration` off keeps the scripts its integrations can run on
every event out of reach of whoever reaches its page. soularr's key was
refused 401 from another address and with a forged `X-Forwarded-For`,
`X-Real-IP` or `Forwarded`. slskd reloaded a changed rendered file through
the directory mount, and `make downloads CHECK=1` reported a planted share
and remote configuration (section 8).

Soulseek's server takes a password in the clear, so the account's is
generated and used nowhere else.

**What a naive change would break.** Mounting the file and not the
directory: a render that replaces it would not reach slskd. Sharing a
folder: that is seeding. Widening the key's address: any container that
reached slskd could use it. An administrator's key for soularr: it could
restart slskd or log it out of Soulseek, which soularr never needs.

### soularr fetches what Lidarr wants from Soulseek every five minutes, with its web interface off (2026-12-01)

`WEBUI_ENABLED` is false. soularr runs as `PUID` on a read-only root with no
capability, on `media_apps` alone at `172.30.3.20`, its configuration
rendered and read-only and its state in `CONFIG_ROOT/soularr`. It asks
Lidarr and slskd by name and takes only files of the audio type it chose for
an album, `mp3 320` before `mp3`, which Lidarr's `Standard` profile imports.
It has Lidarr import from `/data/soulseek/downloads`, the path both see.

**Why.** Its web interface, on by default, serves `config.ini`, Lidarr's and
slskd's keys in it, to anyone who asks, and replaces it with whatever is
posted, with no login (`webui/webui.py` at v1.2.4). Its image runs as root,
and needs nothing of root. `download_filtering` keeps a shared folder's
programs out of an album. Lidarr 3.1.6's Standard takes lossy formats from
192 kbit/s and its Lossless FLAC, ALAC, APE and WavPack, so `validate.sh`
holds soularr's file types to the profile `downloads.yaml` gives Lidarr's
music.

**What a naive change would break.** Its web interface on: both keys go to
anyone on `media_apps`. FLAC asked of soularr while Lidarr's profile is
Standard: every album it fetches is refused at import.

## qui

### qui (2026-12-01)

qui, autobrr's web interface for qBittorrent, is qBittorrent's frontend at
`qbit.${DOMAIN}` on `chain-admin`, pinned by tag and digest. It
runs as the stack's account with no capability, a read-only root and `/tmp`
a `noexec` tmpfs, on `media_ingress` and `media_apps` alone. It sees
`torrents/` alone of `DATA_ROOT`, at qBittorrent's own path,
`/data/torrents`.

**Why.** Started as non-root, its entrypoint runs the binary itself, with no
su-exec or chown (`distrib/docker/entrypoint.sh`), and it writes only
`/config` and `/tmp`, where it unpacks a backup it is asked to import
(`internal/api/handlers/backups.go`). It reaches qBittorrent at gluetun's
alias with `QBITTORRENT_API_KEY`, the bearer key qBittorrent 5.3 takes for
its API.

Local file access needs qBittorrent's files at the paths qBittorrent
names, for the orphan scan, hardlink cross-seeding, file downloads and
MediaInfo. Orphan scan deletes what no torrent names under a torrent's save
path once it is older than its grace period. It deletes after a preview, or
without one with Auto-cleanup on. It keeps a torrent's hardlinked files, the
folders qBittorrent monitors, every download folder and the files behind a
symlinked save path. It checks a file's identity again just before deleting
it (`internal/services/orphanscan/protected.go`). An extract Unpackerr made
waits there, named by no torrent, until its \*arr imports it. So
`make downloads` keeps Auto-cleanup off and the grace period at a day (the
section on qui's instance), and the library stays out of reach, as it does
for the rest of the download side. What qui does to a torrent goes through
qBittorrent's API, where `make smoke`'s seeding check judges it as any
client's.

The content-file download answers 403 for qui's own `config.toml`, database
and their sidecars, matched by file identity. Only a signed-in browser may
change the log file path, and a new one must end in `.log`. Keys without
write see no RSS or search links, notification URLs or a creation task's web
seeds, and the proxy and e-mail passwords are not sent to the browser. Its
proxy to qBittorrent drops a caller's Referer and Origin. Problem reports to
bin.getqui.com answer 404 unless an experimental feature names them, which
nothing here does (the section on what qui asks for outside).

**What a naive change would break.** `media_direct` would give it the
internet for fetches it is told not to make. The library mounted would let
its orphan scan or its hardlinks reach what Jellyfin serves. A capability or
a writable root would outlast the session that used it.

### qui's account is made before it serves anyone (2026-10-27)

`scripts/qui-account.sh` makes it from `QUI_USER` and `QUI_PASSWORD`,
through qui's own `create-user` on a one-off that publishes nothing, the
password on its standard input. `make up`, `make restart`, `make update` and
the stack step run it before any unit starts.

**Why.** Its setup page makes the one account for whoever opens it first
(`internal/api/handlers/auth.go`, `Setup`), and anything on `media_ingress`
or `media_apps`, or on the Pi, reaches its port without the gateway's
sign-in. `create-user` reads the password from standard input when that is
not a terminal and refuses one under 8 characters. It makes the account only
when there is none, saying which (`cmd/qui/main.go`, `readPassword` and
`RunCreateUserCommand`), so one whose password was changed in qui keeps it.

The script asks `/api/auth/check-setup` first and stops there when the
account exists. Otherwise it stops qui, which closes the page while the
account is made, and the `up` that follows starts it again. `make smoke`
fails while the page is open, as with Homarr's onboarding.

**What a naive change would break.** Leaving the account to the first visit,
as the \*arrs' first sign-in is, hands qui, and through it every torrent and
the use of qBittorrent's key, to whichever neighbour asks first.
`--password` would put the password in the one-off's command line, and a
variable would put it in the one-off's environment.

### qui's configuration file is the repository's (2026-10-27)

`config/static/qui/config.toml`, read-only at `/etc/qui`, through
`serve --config-dir /etc/qui/config.toml`, with its database and themes in
`/config`. Its External Programs allow list names only a path under
`/dev/null`.

**Why.** With the list empty, qui starts any executable its settings name,
by hand or from an automation, in its container, whose image carries curl
and bash for it (`internal/services/externalprograms/service.go`,
`IsPathAllowed`, `distrib/docker/Dockerfile`). With any entry, only one at
or under a listed path, compared after `filepath.Abs` and `EvalSymlinks`,
and nothing can exist under `/dev/null`.

The list comes from the file alone, never the environment
(`internal/config/config.go`, `loadFromEnv`), and qui writes its file only
when it is missing (`writeDefaultConfig`), so a file in `/config` would be
its own, with no list. Read-only, the one write refused is a log setting
saved from its UI (`internal/config/persist.go`), whose level the stack sets
anyway. `validate.sh` reads the file, the mount, the command and the data
directory.

**What a naive change would break.** A file qui writes for itself has no
allow list, so anyone signed in to qui, or holding a key of its, runs a
shell in the container. A writable mount is one its own settings could
rewrite.

### `QUI_SESSION_SECRET` (2026-10-30)

64 hex characters in `.env`, which the `env` step generates, never over a
database that exists. It reaches qui as root's file,
`/etc/selfhost-media/qui_session_secret`, 0440 to `PGID`, which
`host-prep.sh` writes with the `qui` profile on. qui reads it through
`QUI__SESSION_SECRET_FILE`, never an environment.

**Why.** qui takes the key for every credential it stores, qBittorrent's API
key among them, from its session secret by HKDF (`GetEncryptionKey`), and
makes a random one at each start when it is given none (`defaults`), which
only its own file would have kept. Under another secret, the stored key
fails to decrypt and qui says so. The account's password, a hash, still
signs in. `.env` is where the backup carries it, encrypted.

In qui's environment it would be every inspect reader's, the gateway's
Dozzle through the agent among them, and as a variable the stacks required
it would stop every render on an install that lacks it. As a file, read by
`bindOrReadFromFile` (`internal/config/config.go`) and bound with
`create_host_path: false` as gluetun's key is, only qui needs it: the stacks
render without it, `validate.sh` asks for it only with the profile on, and
`qui-account.sh` refuses while the file is missing.

qui runs as `PUID:PGID`, so the file is its group's to read, not root's
alone. The secret is the one it had, so what qui stored before opens after.

**What a naive change would break.** A secret made per start would lose
qBittorrent's key at every restart. One written into the repository's file
would publish it. One in the environment travels with every inspect, and a
required variable halts every render on an install that lacks it.

### qui asks for nothing outside but Authentik, to sign people in (2026-12-01)

`QUI__CHECK_FOR_UPDATES=false`, `QUI__DISABLE_SELF_UPDATE=true` and
`QUI__TRACKER_ICONS_FETCH_ENABLED=false`, and no experimental feature names
`problemReports`. Its Host allowlist is `qbit.${DOMAIN}` and
`VM_MEDIA_HOST`, and it logs at `QUI__LOG_LEVEL=INFO`.

**Why.** Its release check asks api.autobrr.com, a self-update replaces the
binary from GitHub, and each tracker's icon comes from the tracker's own
site, as each peer client's logo comes from raw.githubusercontent.com under
the same switch. None has a way out from its networks, so each would only
fail, every time. With `allowedHosts` set, any other Host is answered 400,
`/health` included, but for loopback's own probes of its health endpoints,
by which the healthcheck passes.

qui adds `localhost`, the loopback addresses and its container's hostname
itself. The gateway's monitor asks by `VM_MEDIA_HOST`. Its default log level
is DEBUG. A Problem report sends a report, logs among it, to
`bin.getqui.com` at a click. Every report route answers 404 unless
`experimentalFeatures`, in its file or as `QUI__EXPERIMENTAL_FEATURES`,
names `problemReports` (`internal/experimental/experimental.go`). Past that,
their only switch is in qui's Settings, stored in its database and on until
someone turns it off (`internal/models/problem_report.go`), so no setting
here holds them off. `validate.sh` fails either place naming them.

**What a naive change would break.** An empty allowlist answers any Host,
which a DNS rebinding needs. A self-update would move the binary off the pin
`make check-tags` watches. `problemReports` among the experimental features
would put Report a problem in qui's UI, switched on.

### qui's instance is `make downloads`'s (2026-12-01)

`qui:` in `config/static/downloads/downloads.yaml` gives its name and
qBittorrent at `http://qbittorrent:8080` by `QBITTORRENT_API_KEY`, with no
WebUI account. Local file access is on, the orphan scan's grace is
1440 minutes and its auto-cleanup is off, which `make smoke` compares. The
converge signs in as `QUI_USER` with `QUI_PASSWORD`, carrying qui's session
itself, and leaves a qui whose password changed as it is, saying so.

**Why.** Each was a step by hand in qui's UI, and each a way to get it
wrong. A WebUI password would be stored in qui's database. Filesystem access
left off would stop the orphan scan. qui's own grace of ten minutes lists an
extract Unpackerr made before its \*arr imports it. qui marks its session
cookie Secure, and the converge reaches it over the VM's own HTTP, where a
cookie jar never sends it back. qui answers a test with `error`, not
`message`, which the converge reports.

**What a naive change would break.** Leaving the instance to qui's UI: a
WebUI account there holds qBittorrent's password, and the next change to the
file never reaches it. Turning auto-cleanup on: what a scan lists is deleted
unconfirmed, an extract waiting for its import among it.

### qui signs in through Authentik (2026-12-01)

The gateway's client `qui` signs people in once `QUI_SSO_CLIENT_SECRET`
holds its secret, the gateway's `QUI_OIDC_CLIENT_SECRET`, which the `env`
step derives from `SSO_SEED` (the section on the sign-in seed).
`QUI__OIDC_ENABLED` and `QUI__OIDC_DISABLE_BUILT_IN_LOGIN` follow the
secret. The issuer is `https://auth.${DOMAIN}/application/o/qui/` and the
return `https://qbit.${DOMAIN}/api/auth/oidc/callback`. Authentik's name is
pinned to the Pi, and the firewall lets qui's fixed `172.30.2.76` on
`media_ingress` reach the Pi's 443 alone, as Homarr's `172.30.2.75`.

**Why.** One Authentik session, second factor and all, opens qui with no
password of its own, as Jellyfin and Homarr do. The client admits
`gateway-admins` alone, those who pass `qbit.${DOMAIN}`'s forward auth, and
qui keeps one account, so nothing else decides who signs in. The password
form only hides (`internal/api/handlers/oidc.go`, `auth.go` at v1.40.0), so
`make downloads` still signs in with the password, and hiding it costs
nothing: every way to qui passes forward auth first, which needs Authentik
anyway.

Without the secret, qui keeps its password alone, so the VM needs nothing
from the gateway to start.

**What a naive change would break.** Turning the sign-in on without the
secret, or the secret without the client ID: qui offers a sign-in that
fails. Giving qui a dynamic address on `media_ingress`: the exception would
fall to whichever container took it.

## Aurral

### Aurral, the household's music app, with the `aurral` profile (2026-12-08)

Aurral 3.5.2 serves `music.${DOMAIN}` on `chain-internal`, built here from
upstream's image pinned by tag and digest. It runs as `PUID` with no
capability on a read-only root, `/tmp` a tmpfs, on `media_direct` at
`172.30.1.97` and `media_apps` at `172.30.3.21`. Of `DATA_ROOT` it sees its
library, `media/aurral/`, Lidarr's root read-only and each download client's
folder for it at the client's own path, and nothing else. Its folder browser
opens `/data` alone, and its Lidarr plugin is the repository's, read-only.
`TRUST_PROXY` names the Pi, so only the Pi may name the client in
`X-Forwarded-For`, and no `AUTH_PROXY_*` setting is given. `validate.sh`
holds each of these.

**Why.** It serves the household's music: discovery, requests and a player,
beside Lidarr, which files what it is asked for. Jellyfin's route is the
model. It faces the household, signs people in itself through Authentik, and
its own apps and Subsonic players arrive with Aurral's credentials, which
forward auth would refuse. `media_direct` gives it the internet its
discovery reads and, from a fixed address, the Pi's 443 for Authentik. What
Lidarr files, Aurral plays and never rewrites. `/config` holds every
integration's key, so the folder browser stays out of it. Unset,
`TRUST_PROXY` trusts every private address
(`backend/middleware/clientAddress.ts` at v3.5.2), and the address it
settles on is the one Aurral's limits count, on sign-in and on every
request, the Subsonic API's included, and its sessions record. Every request
from the Pi, Traefik's and its containers' alike, arrives from `PI_LAN_IP`,
as for Dispatcharr. Proxy sign-in takes the user from a header, and the
gateway sends none Aurral could trust.

**What a naive change would break.** Forward auth on its route: Aurral's
apps and Subsonic players stop. Lidarr's root writable: Aurral's tagging and
cleanup reach Lidarr's files. The folder browser rooted at `/`: it lists
`/config` to whoever may browse. The plugin writable: Aurral could rewrite
the code it runs. `TRUST_PROXY` dropped: a container beside Aurral sends a
new `X-Forwarded-For` with each guess at a password, and the limit never
counts it. `AUTH_PROXY_HEADER` set: whoever sends that header is signed in
as the name in it.

### Aurral's image has no cloudflared (2026-12-08)

images/aurral removes `/usr/local/bin/cloudflared` from upstream's image,
and its build fails if upstream no longer puts it there or another copy is
on `PATH`. `make smoke` fails a running Aurral that holds it.

**Why.** For a listen link with files, a friend's grant or a lounge, Aurral
starts a Cloudflare quick tunnel to its own port
(`backend/services/shareLinks/tunnel.ts` at v3.5.2). That reaches Aurral
from the internet past the gateway, its sign-in and its LAN rule, and no
setting turns it off. Without the program, Aurral marks the tunnel
unavailable and runs on (section 8). The estate's docs/upstream.md holds the
request for a setting.

**What a naive change would break.** Upstream's image: a share link
publishes Aurral to the internet.

### Aurral's Subsonic API limits wrong passwords (2026-12-09)

images/aurral sends the one call of Subsonic's authentication in Aurral's
server through `subsonic-guard.mjs`. After ten wrong passwords, tokens or
API keys from an address in a quarter hour, Subsonic's errors 40, 41 and 44,
the API answers that address 429 until the quarter hour ends. An IPv6 address
counts with the rest of its /56, as at Aurral's own limits. Its build fails
unless `patch-subsonic.mjs` finds the call exactly once, in the function
that answers with those errors, and the patched files parse. `make smoke`
fails a running Aurral without it.

**Why.** Aurral allows ten failed sign-ins a quarter hour at
`/api/auth/login`, but its Subsonic API answers a wrong password with 200
and the error in the body, under no limit but its 5000 requests a quarter
hour from one address (`backend/routes/subsonic.ts`, `backend/app.ts` and
`backend/middleware/rateLimit.ts` at v3.5.2). That was 20,000 guesses an hour from one address inside
`chain-internal`, and CrowdSec cannot see a 200, nor `aurral-subsonic`,
which writes no access log so that no password in a query is kept. A
limit at Traefik sized to a player's bursts of covers would allow nearly
as many. The limit counts failures alone, so a player's own requests
never reach it, and it keys on the address `TRUST_PROXY` settles, which a
forged `X-Forwarded-For` cannot reset. A call refused before its
credential is checked, such as one that names none or two kinds at once, is
no guess and is not counted.
The estate's docs/upstream.md holds the request for this in Aurral.

**What a naive change would break.** Upstream's image: 20,000 guesses an
hour at each account. A patch matched on Aurral's minified names: the next
release renames them and the patch silently misses, where this one's
build fails. A limit on every `/rest` request: a player loading covers is
refused.

### Aurral's onboarding is completed before it serves anyone (2026-12-08)

`scripts/aurral.sh --onboard`, which `make up`, `make restart`, `make
update` and the `stack` step run before any unit starts, reads where
onboarding stands in Aurral's database with the image's own node, in a
container with no network. Where none is done, it starts a one-off Aurral
that publishes no port and completes the onboarding from inside it: the
account `AURRAL_ADMIN_USER`, its password on the one-off's standard input,
the library, Lidarr's root read-only and no sign-in skipped for the local
network. A database whose onboarding is done is left alone. The gateway
refuses `/api/onboarding` at `music.${DOMAIN}` in any case, and its `make
validate` holds the refusal.

**Why.** Until it is done, Aurral's onboarding makes an administrator of
whoever completes it first and links Aurral to an aurral.org account, and
its folder browser answers anyone (`backend/routes/onboarding.ts`,
`backend/middleware/guards.ts` and `backend/routes/filesystem.ts` at
v3.5.2). Done first, it is offered to no one. A password in the one-off's
arguments or environment would show in inspect, and on its standard input it
does not. The gateway's refusal covers a database reset and started outside
these commands.

**What a naive change would break.** Aurral's unit started before the
one-off: the first visitor on the LAN or over WireGuard becomes its
administrator, with every source's key.

### Aurral's sources are the stack's own clients, given by its administrator key (2026-12-08)

`make aurral`, the `aurral` step after `downloads`, and `make smoke` through
`--check` read Aurral's settings by `AURRAL_API_KEY`. They give it
qBittorrent, Prowlarr, SABnzbd with `usenet` on and slskd with `soulseek`
on, each by name on `media_apps`, and its Lidarr plugin with `music` on,
each tested through Aurral. Its downloads go to qBittorrent's and SABnzbd's
category `aurral`, under `/data/torrents/aurral` and
`/data/usenet/complete/aurral`. yt-dlp's source, aurral.org's accounts and
the local network bypass are off.

**Why.** Aurral itself is outside the tunnel, so every download goes through
a client inside it, each already declared here. Its own category keeps its
downloads apart from the \*arrs', which import from theirs. Aurral answers
its administrator with each secret as stored, so the comparison is exact and
a converge with nothing to change changes nothing. yt-dlp would fetch from
YouTube from the house's own address. aurral.org's accounts relay to Aurral
past the gateway. Every request reaches Aurral from the Pi, a local address,
so the bypass would skip the sign-in for everyone.

**What a naive change would break.** yt-dlp on: downloads from the home
address, outside the tunnel. The bypass on: Aurral open to the LAN and every
WireGuard peer without a sign-in.

### Aurral's key for slskd is an administrator's (2026-12-08)

`AURRAL_SLSKD_API_KEY`, in slskd's rendered file with the `aurral` profile,
has the role `administrator` and the CIDR `172.30.3.21/32`. `validate.sh`
holds the holder, the role and the address, and that the key differs from
soularr's.

**Why.** Aurral finds an album slskd fetched under slskd's download folder,
which slskd names in `/api/v0/options` to an administrator alone. Run on
slskd 0.26.2, a readwrite key was refused 403 there, and Aurral's test
reported the folder denied (section 8). The role adds a restart, a Soulseek
login or logout, the shares, telemetry and a listing of the download
folders. slskd's settings stay out of its reach: with `remote_configuration`
and `remote_file_management` off, its YAML and debug views answered 401, and
slskd masks every secret it answers. slskd shares nothing, so its shares
hold nothing.

**What a naive change would break.** readwrite: Aurral fetches albums it
cannot find, and `make aurral` fails. The address widened: any container on
`media_apps` holds an administrator's key. One key for both: neither can be
revoked alone.

### Aurral's API answers its own origin alone (2026-12-08)

`AURRAL_APP_ORIGIN` is `https://music.${DOMAIN}`, which `validate.sh` holds.

**Why.** Aurral lets one origin besides its own call its API from a browser
with credentials, music.aurral.org, its hosted player, unless told otherwise
(`backend/middleware/security.ts` at v3.5.2). A page there, or anything
served as it, would act with a household member's session. Run, a preflight
from music.aurral.org was refused and one from `music.${DOMAIN}` allowed
(section 8).

**What a naive change would break.** The variable unset: aurral.org's player
can act as anyone signed in to Aurral.

### Aurral signs in through Authentik (2026-12-08)

`OIDC_ENABLED` follows `AURRAL_SSO_CLIENT_SECRET`, which the `env` step
derives from `SSO_SEED` as the gateway's `AURRAL_OIDC_CLIENT_SECRET`. The
issuer is `https://auth.${DOMAIN}/application/o/aurral/` and the return
`https://music.${DOMAIN}/sso/callback`, with the scopes `openid profile`.
The groups `jellyfin-users`, `jellyfin-admins` and `gateway-admins` may sign
in, `gateway-admins` administer, and the rest are users. `OIDC_LOGOUT_URL`
is the client's end-session page,
`https://auth.${DOMAIN}/application/o/aurral/end-session/`. The password
form stays. The firewall lets Aurral's fixed `172.30.1.97` on
`media_direct` reach the Pi's 443, as Jellyfin's `172.30.1.96`.

**Why.** One Authentik session, second factor and all, opens Aurral, and the
groups, read again at each sign-in, decide who listens and who administers
(`backend/services/oidcAuth.ts` at v3.5.2). Aurral names an account by
`preferred_username` and needs no address, so no e-mail scope. The password
form keeps `AURRAL_ADMIN_USER` able to sign in while Authentik is down.
Without the secret Aurral keeps that account alone, so the VM needs nothing
from the gateway to start. Aurral hands its front end `OIDC_LOGOUT_URL`
while OpenID is on (`backend/services/oidcAuth.ts` at v3.5.2), and signing
out ends Aurral's session, then opens that page. Authentik says the member
has left Aurral and offers to end the PurpleCoral session as well, so a
shared device need not stay signed in to everything (section 8).

**What a naive change would break.** `OIDC_ADMIN_GROUPS` widened: whoever
joins those groups reads every source's key in Aurral's settings. A dynamic
address on `media_direct`: the firewall's exception falls to whichever
container takes it. `OIDC_LOGOUT_URL` dropped or another client's: signing
out of Aurral leaves Authentik's session unmentioned, and the next sign-in
passes through it unasked. The gateway's `make validate` fails both.

### Aurral's library joins Jellyfin's Music library (2026-12-08)

With the `aurral` profile on, the `jellyfin` step adds `/data/media/aurral`
to the library that holds `/data/media/music`, in any run that finds it in
none, and notes when no library holds Lidarr's root.

**Why.** Jellyfin then plays what Aurral fetched beside what Lidarr filed,
in the household's Jellyfin apps. Jellyfin's play history stays in Jellyfin:
Aurral reads it through the Playback Reporting plugin, and Jellyfin runs no
plugin but its pinned two.

**What a naive change would break.** A separate library for Aurral's folder:
the household browses two music libraries, and an artist both hold appears
in each. Removing the folder from the library by hand: the next
`make reload` adds it back, so turn the `aurral` profile off instead.

## Audiobookshelf

### Audiobookshelf, the household's audiobook and ebook app, with the `audiobooks` profile (2026-12-22)

Audiobookshelf 3.0.1 serves `audiobooks.${DOMAIN}` on `chain-internal`,
built here from upstream's image pinned by tag and digest. It runs as `PUID`
with no capability on a read-only root, `/tmp` and its web client's cache
on tmpfs, on `media_direct` alone at `172.30.1.98`. Of `DATA_ROOT` it sees
Bookshelf's root, `media/books/`, read-only, and nothing else. Its database
is under `CONFIG_ROOT/audiobookshelf/config`, and its covers, details and
own backups under `CONFIG_ROOT/audiobookshelf/metadata`. None of the
variables that widen what it allows is set: `ALLOW_CORS`, `ALLOW_IFRAME`,
`EXP_PROXY_SUPPORT`, `DISABLE_SSRF_REQUEST_FILTER`,
`SSRF_REQUEST_FILTER_WHITELIST`, `JWT_SECRET_KEY` and `USE_X_ACCEL`.
`validate.sh` holds each of these. The profile is on in `.env.example`.

**Why.** Bookshelf files the household's books, and nothing here read or
played them. Audiobookshelf plays audiobooks and opens ebooks. It downloads
books to play offline and keeps each listener's place across the browser and
its phone apps. Jellyfin's route is the model. It faces the household and
signs people in itself through Authentik, and its phone apps arrive with
Audiobookshelf's own tokens, which forward auth would refuse. `media_direct`
gives it the internet for covers and book details and, from a fixed address,
the Pi's 443 for Authentik, whose name AdGuard's rewrite already gives the
Pi, so no `extra_hosts` line pins it. It calls nothing on `media_apps` and
nothing there calls it, so it joins no other network, and Homarr, which
cannot reach it, shows its tile with no status dot while Uptime Kuma on the
Pi watches it. Each of those variables loosens what `server/Server.js` and
`server/auth/` hold by default at v3.0.1: its API answering pages on any
origin with a session, a podcast or cover address reaching the LAN past its
filter of private addresses, its tokens signed with a key in `.env` and the
units rather than its database alone, each file handed to an nginx the
gateway is not or its pages framed. The books stay Bookshelf's, which
Audiobookshelf reads and never writes.

**What a naive change would break.** Forward auth on its route: the phone
apps stop. Bookshelf's root writable: Audiobookshelf can write in the
folders Bookshelf files and renames. `media_apps` joined: a compromised
Audiobookshelf reaches every service there by name. Any of those variables
set: the protection it removes is gone, for every listener.

### Audiobookshelf's image is built for the root of its host (2026-12-22)

images/audiobookshelf runs the release's own
`scripts/rewriteBuildBasePath.mjs` once at build, for an empty
`ROUTER_BASE_PATH`, and removes the copy it keeps of each file it changes.
The build fails unless a second run would write nothing and no file the
rewrite reads still holds the placeholder. `validate.sh` fails a service
that sets `ROUTER_BASE_PATH` to anything but empty, and `make smoke` fails a
running Audiobookshelf whose home leads elsewhere than `/login`.

**Why.** At every start, upstream's image rewrites its web client's build
in place for `ROUTER_BASE_PATH`, by default `/audiobookshelf`, writing in
`/app/client-react` (`scripts/rewriteBuildBasePath.mjs` there at v3.0.1).
On a read-only root that write stops the server. The route is a host of its
own, so the client belongs at its root, and done once at build, the start
writes nothing.

**What a naive change would break.** Upstream's image on a read-only root:
Audiobookshelf does not start. A writable root in its place: a compromised
Audiobookshelf can rewrite the code it serves. `ROUTER_BASE_PATH` set: each
start rewrites the client again, which the read-only root refuses.

### Audiobookshelf's root account is made before it serves anyone (2026-12-22)

`scripts/audiobookshelf.sh --init`, which `make up`, `make restart`, `make
update` and the `stack` step run before any unit starts, reads whether
Audiobookshelf's database holds a root account with the image's own node,
in a container with no network and the database mounted read-only. Where
none does, it starts a one-off Audiobookshelf that publishes no port and
posts `/init` from inside it: `AUDIOBOOKSHELF_ADMIN_USER` with
`AUDIOBOOKSHELF_ADMIN_PASSWORD`, the password on the one-off's standard
input. A database with a root account is left alone. `validate.sh`
requires the password, of 16 characters or more. The gateway refuses
`/init` at `audiobooks.${DOMAIN}` in any case, and its `make validate` and
`make smoke` hold the refusal.

**Why.** While no root account exists, `/init` makes one for whoever asks,
with the password sent, an empty one included, and `/status` tells anyone
where its configuration and metadata are kept (`server/Server.js` at
v3.0.1). Made first, it is offered to no one. A password in the one-off's
arguments or environment would show in inspect, and on its standard input
it does not. The gateway's refusal covers a database reset and started
outside these commands.

**What a naive change would break.** Audiobookshelf's unit started before
the one-off: the first visitor on the LAN or over WireGuard becomes its
root. An empty `AUDIOBOOKSHELF_ADMIN_PASSWORD`: a root account that signs
in with no password.

### Audiobookshelf signs in through Authentik, and its own form stays (2026-12-22)

`make audiobooks`, `make smoke` through `--check` and the `audiobooks` step
after `aurral` give Audiobookshelf Authentik's client `audiobookshelf`
beside its password form. Each endpoint is named, as Audiobookshelf reads no
discovery document. Tokens are signed `RS256`, and nothing launches
Authentik unasked. An account is made at its first sign-in and matched after
that by Authentik's subject alone, never by a name or an address. Its role
comes from the claim `audiobookshelf_role`, which the client gives
`gateway-admins` as `admin` and the media groups as `user`, and an account
given none is turned away. The phone apps return through
`audiobookshelf://oauth`. A changed OpenID setting is applied by turning
OpenID off and on again in the same run. `validate.sh` refuses an
`AUDIOBOOKSHELF_ADMIN_USER` that begins `sso-`.

**Why.** Authentik holds the household's accounts and their second factor,
so a person joins Audiobookshelf by joining a group, not by an account made
in it. Audiobookshelf builds its OpenID client once and keeps it until
OpenID is turned off, so a new secret or endpoint saved while OpenID stays
on is stored and not used until a restart (`server/auth/OidcAuthStrategy.js`
at v3.0.1). Turning it off and on makes it read them at once. It names each
account Authentik makes after `preferred_username`, which the gateway's
profile scope gives as `sso-<username>`, without asking whether the name is
free, and its form finds an account by name in any case
(`server/models/User.js` at v3.0.1). A root account named `sso-` anything
could so share its name with an invitee's, and the form find the invitee's,
which has no password, in the root's place. The form stays as the way in
while Authentik is down and for `AUDIOBOOKSHELF_ADMIN_USER`, the account
`make audiobooks` signs in as.

**What a naive change would break.** Matching by name or address: an
Authentik user is handed an account made here that shares one. The form
turned off: `make audiobooks` and the operator lose their way in while
Authentik is down. A setting saved without the off and on: the new secret is
stored but the old one used, and sign-in fails until Audiobookshelf
restarts. A root account named `sso-` anything: the form may refuse it.

### Audiobookshelf keeps each book's cover and details in its own folder (2026-12-22)

`make audiobooks` holds `storeCoverWithItem` and `storeMetadataWithItem`
off, so a book's cover and details go to `/metadata`, and `make smoke`
fails either turned on. It makes the library Books on `/data/media/books`
and scans it once, unless a library already holds that folder, and
Audiobookshelf's watcher reads what Bookshelf files after that. `backup.sh`
leaves out `metadata/streams`, the segments of what is being played.

**Why.** Bookshelf's root is mounted read-only, so a cover or details
written beside a book would fail. The library is made once rather than
held, as the household may rename it or add others, which are its own. The
segments are made again for each play.

**What a naive change would break.** Either setting on: Audiobookshelf
fails to save a book's cover or details. `metadata/streams` backed up:
each backup carries pieces of whatever was playing.

## Ollama

### Ollama on the card through Vulkan (2026-12-15)

Ollama serves the model Inbox Zero reads mail with on the 1070 Ti
through its Vulkan backend, on Debian's 550 driver. Vulkan's loader opens
that driver by its EGL library, which
`config/static/ollama/nvidia_icd.json` names. The `gpu` step installs it,
`libegl-nvidia0`, beside `nvidia-vulkan-icd`. The model is Qwen3 4B Instruct
2507 at Q4_K_M, pinned in `scripts/ollama.sh` by its manifest's digest, with
16384 tokens of context.

**Why.** Ollama's CUDA build for Linux is CUDA 12.8, and it sets aside a
card below compute capability 7.0 while the driver is older than 570
(`discover/cuda_compat.go` at v0.40.26), with no setting to keep it. Its own
docs say cards of compute capability 5.0 to 6.2 need driver 570 or newer.
The 1070 Ti is 6.1, and trixie, its backports and sid carry 550.163.01
alone. NVIDIA's own repository for Debian 13 starts at 590, which drives no
Pascal card, and the 580 in its repository for Debian 12 is signed by a key
whose self-signature is SHA-1, which trixie's apt refuses from 2026-02-01.
Vulkan needs none of that: the image's Vulkan runner keeps the card CUDA set
aside, and the toolkit's spec gives a container the driver's libraries once
Debian's packages hold them (`internal/discover/graphics.go` at v1.20.3).

The spec also gives the driver's own ICD file, which names its GLX library.
That one needs `libXext`, which Ollama's image lacks, so the loader drops
it, and with `libXext` there it still refuses the loader without GLVND's
`libEGL` and the driver's EGL library beside it. NVIDIA's README for
550.163.01 names that EGL library, `libEGL_nvidia.so.0`, as the ICD where
X11's client libraries are absent. In Ollama's image it loads by itself and
goes straight to looking for the card.

The model is the largest that leaves the card to Jellyfin as well. With
16384 tokens of context it took 5.1 GiB, measured on Ollama 0.40.22, and
Jellyfin's transcodes take the rest of the 8. Inbox Zero calls its model
with tools, and this build calls them without the thinking the hybrid Qwen3
builds spend before each answer. Qwen3.5 4B adds vision and thinking Inbox
Zero does not use, in 3.3 GB, and Gemma 4's small models take 4.6 to 6.6 GB
before any context. The context is four times Ollama's own on a card under
23 GiB (`server/routes.go` at v0.40.26), which a long mail with Inbox Zero's
rules and tools outgrows.

**What a naive change would break.** CUDA asked for by a setting or a newer
image: the 550 driver keeps the card from it all the same. The ICD file or
`libegl-nvidia0` dropped: the loader finds no driver it can open, and Ollama
answers on the CPU, its log saying no more than that. NVIDIA's 580 from its
Debian 12 repository: apt refuses its key. A larger model or context: the
model no longer fits beside Jellyfin's transcodes, Ollama splits it onto the
CPU, and the container's 2 GiB stops it there. The pin's digest dropped: a
tag republished upstream changes the model that reads the mail with no
change here.

### Ollama's read-only root with the card (2026-12-25)

With the card, `compose.gpu-nvidia.yaml` mounts a tmpfs on four folders of
`media-ollama`, and its root stays read-only:
`/usr/lib/x86_64-linux-gnu/nvidia/current`, `/etc`, `/run` and `/dev/dri`.
Each is root's at 0755, and `/dev/dri` admits devices. `make validate` holds
any service given the card on a read-only root to the same four.

**Why.** The card's spec has crun run hooks of NVIDIA's toolkit as it makes
a container. They write into its root the links to the driver's libraries,
the linker's configuration and cache, a file under `/run` and the links to
the card's nodes by path. Before 1.26, crun makes a read-only root read-only
first and runs them after (`libcrun_set_mounts` in `src/libcrun/linux.c`),
and trixie carries 1.21. A hook then fails, and the unit with it, before
Ollama starts. Each tmpfs is mounted ahead of both and stays writable to
root alone, so the hooks can write and Ollama's account cannot. One hides
the image's `/etc`, and the server needs nothing from it: it opens no
connection out, and a pull runs in a second container without the card.

crun has no setting for the order, nor the toolkit one for where its hooks
write. runc runs them first, and would be a second runtime kept for this
unit alone. A writable root starts as well, and no longer holds the rest of
the image as it was pulled.

**What a naive change would break.** One of the four dropped, or `read_only`
set on Jellyfin, Tdarr or Dispatcharr, which have the card on a writable
root: a hook fails and the unit never starts. `dev` dropped from
`/dev/dri`'s: nothing can open the card's nodes there. The toolkit's pin
moved without `../tests/media-vm.sh`, which runs its hooks on each of these
roots: a hook that writes in a fifth folder stops the unit. The four can go
once Debian carries crun 1.31. It runs the hooks first, and has the fix of
CVE-2026-115521, by which an image could leave its read-only root writable.

### Ollama answers the personal VM alone, and reaches nothing (2026-12-15)

`media-ollama` is on `media_ingress` alone, with `OLLAMA_NO_CLOUD` set. A
pull runs a second server, `media-ollama-pull`, on `media_direct` over the
same directory, for the pull alone. The gateway routes `ollama.${DOMAIN}` to
it on `chain-personal-vm`, which admits `VM_PERSONAL_HOST` alone, with no
forward authentication.

**Why.** Every mail Inbox Zero reads passes through the model. On
`media_ingress` the server that holds it has no route out of the VM, and
with `OLLAMA_NO_CLOUD` it sends nothing to ollama.com's hosted models, its
search or its recommendations (`envconfig/config.go` at v0.40.26). Only a
pull needs the internet, and the second server is up for that pull alone.
Inbox Zero's client sends no session, so forward authentication would refuse
it, and Ollama has no login of its own: the personal VM's address is the
credential, as the Proxmox host's is for the quiet hours' question. Through
the gateway, this VM still answers the Pi alone.

**What a naive change would break.** `media-ollama` on `media_direct`: the
server holding each mail reaches the internet. `chain-internal` or another
`lan-only` chain on the route: every LAN device and peer can read the
model's answers and spend the card. The port opened to the personal VM
itself: this VM answers a second host, and the forward chain's one way in,
from the Pi, no longer holds.

### Ollama's pull is asked for again as it stalls, and ends (2026-12-25)

`media-ollama-pull` runs `config/static/ollama/pull.sh`, which asks its
server for the model through the API and says each half minute how many MB
have come. Once something came and then nothing for 20 seconds, it closes the
request and makes it again. So it does where a request fails after some of the
model came. Five minutes with nothing new end the pull with the reason, as do
two hours in all, which is 2.5 GB at 3 Mbit/s. Ctrl-C ends it within
seconds. What came is kept and the next pull goes on from there, unless
`media-ollama` started in between, which clears parts an hour old.

**Why.** The setup's timers and first archive wait for this step, and most
runs are followed from the Pi, a line at a time. `ollama pull` draws a bar for
a terminal, and Ollama 0.40.26 never gives up on a part that stalls
(`downloadChunk` in `server/download.go`). After 30 seconds it drops all that
part brought since it was asked for and asks for it again. So a registry that
stalls each time held the setup for ever, and a connection lost for half a
minute cost the pull all it had. A request for the pull that is closed is the
one end at which the server keeps what came, and closing it is what its log
advises for a part that goes on stalling.

A container's first process is sent each signal, and a shell there takes
none while it waits for a command, so the shell itself reads the answer.

**What a naive change would break.** `ollama pull` in the script's place:
Ctrl-C ends nothing, and a stall loses the pull. The wait of 20 seconds
raised past Ollama's 30: each stall costs what came, as Ollama acts first.
`OLLAMA_NOPRUNE` dropped from the pull: a server clears parts an hour old as
it starts, so a pull tried again the next day starts over. The look at the
part files dropped: a kill or a power cut as Ollama writes one leaves it
empty, and each pull of the model then fails with "EOF" while that file is
there.
