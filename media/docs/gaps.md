# 7. Known gaps

The gaps still open on the media VM. Each keeps its number, so a reference
such as "section 7, item 17" reads here. A gap that closes is removed, and
its fix is described where it now lives. A new gap takes the next number,
62.

### 5. No GPU has run here

The test environment has no GPU, and QEMU without KVM passes no device
through. What ran in its place (docs/records.md):

- `gateway/scripts/proxmox-host.sh --gpu` against a sysfs of stand-in
  devices: the files it writes, its refusals and its `--check`.
- `gateway/scripts/proxmox-vm.sh --gpu` against a stand-in Proxmox: its
  refusals, `hostpci0` as Proxmox takes it, and a first boot that blacklists
  `nouveau` and rebuilds the initramfs, booted under QEMU.
- The `gpu` step on Debian 13 with a stand-in PCI bus: Debian's 550 driver
  installed and its module built by DKMS for trixie's kernel, the toolkit
  installed at its pin and `firmware-intel-graphics` installed, with
  `modprobe`, `nvidia-smi` and `nvidia-cdi-refresh` stood in for.
- `jellyfin-transcode.sh` with a stand-in for the card, an `nvidia-smi` and a
  wrapper around jellyfin-ffmpeg that answers NVENC and CUDA calls, refusing
  the codecs it is told to as NVDEC and NVENC refuse them. The samples it
  decodes were made by the real FFmpeg for all twelve names, and the
  tone-mapping filter's options were checked against it.
- `scripts/ollama.sh` against Ollama's pinned image on the CPU.
- `media-ollama`'s unit on the spec the toolkit writes for Debian's real
  driver packages, with NVML's answers and the card's nodes stood in for. The
  toolkit's hooks ran for real on its read-only root, it turned healthy, and
  its Vulkan opened NVIDIA's driver, which looked for the card and found
  none.

The operator's installs, on 2026-12-24 and the day after, held the card on
`vfio-pci` after the host's restart, started the VM with it, loaded NVIDIA's
module there and wrote its spec, from which Jellyfin started
(docs/records.md). Not seen: the card's own answers to `make transcode`, and
Ollama's Vulkan runner finding the card and answering on it. Each is first
seen in the VM, by `make transcode` and `make ollama`.

### 7. Intro Skipper's detection has not run on real episodes

The test library held none. Its install, its load, its scheduled tasks and
every converge path ran, and it found the intros of generated episodes, a
melody shared at one offset among sounds of their own (docs/records.md). Not
run: real episodes, with their credits, recaps and previews.

### 18. Sign-in has not run through the Pi itself

It ran in the sandbox: Jellyfin under its unit, behind the gateway's rendered
routes and middlewares on its Traefik, against the pinned Authentik with the
gateway's blueprints (docs/records.md). That run differed from the house in
five ways:

- a test CA in place of Let's Encrypt's wildcard
- a link between two boxes standing for the LAN
- CrowdSec's plugin a stand-in
- neither this VM's firewall nor Proxmox's in the path
- Seerr not running behind its route.

WireGuard was not in it.

### 27. Proxmox's firewall has not run on a Proxmox host

Proxmox's packages and documentation were out of the test environment's
reach when it ran, so pve-firewall 6.0.6 and pve-common 9.2.3 ran from their
GitHub mirrors with the cluster and VM modules stubbed: its parser, its
iptables compiler and its simulator (docs/records.md). pve-firewall 6.0.7's
changes were read and not run. They touch the ARP filter's handling of
aliases, `!` entries and containers' addresses in an `ipfilter-net<N>` set,
and refuse an interface on a rule of direction forward. The file
docs/01-proxmox.md section 6 prints holds one address in that set and no
such rule.

Not run: the compiled rules loaded around a running VM, which `make smoke`
on the VM proves, and Proxmox's nftables backend, `proxmox-firewall`, which
a host may run instead and which reads the same file through its own parser.

### 31. `smoke.sh`'s ping of `ff02::1` has not run with table inet media loaded

Its runs on a kernel with IPv6 had no table inet media in the VM's
namespace. The line that accepts ICMPv6 echo replies on `LAN_IF` ahead of
the input chain's drop of invalid packets (docs/decisions.md) was proven by
its IPv4 analogue alone, since the test kernel has no IPv6
(docs/records.md). Until a run on the VM, or on a kernel with IPv6 and this
table loaded, its pass is read, not run.

### 38. The media VM's 6 GiB is reckoned, not measured

No run here has held the whole stack's memory. The core and the default
profiles are expected to idle well under 6 GiB, with Jellyfin transcoding on
the card (docs/decisions.md). `free -m` and `podman stats --no-stream` on
the VM after a week of use say whether that holds. If not, a profile goes,
or the host gets the 32 GB docs/01-proxmox.md section 1 sets out.

### 39. The banner has been seen in Chromium alone, and not through the gateway

Chromium drew it at 390, 844, 1280, 1920 and 2560 pixels wide, straight from
Homarr's port with sessions written into its database (docs/records.md).
Firefox and Safari were not run. Homarr's canvas rests on `zoom`, which both
support. Inside it the banner measures itself as Homarr's inset of each card
does, in pixels times the inverse scale and in percentages of the width. It
leaves out viewport units, which Chromium zooms there and another browser
might not. Through the gateway the image is one more request under forward
auth, carrying neither `ApiKey` nor `Authorization`, which the gateway's
refusal router turns away at `mediahub.${DOMAIN}`. That has not run.

### 44. qui has not run behind the real outpost

qui's published image runs with the stack's flags, and its own sign-in ran
end to end through the gateway's pinned Authentik with the stack's settings
and the test host's issuer address. The gateway's failover to qBittorrent's
page ran too (docs/records.md). Behind the gateway, a stand-in answered as
Authentik's outpost. Not run:

- qui behind the real outpost, whose forward auth has run before Sonarr's
  route with a stand-in in Sonarr's place (docs/records.md)
- its sign-in through the gateway's TLS in a real browser, under Let's
  Encrypt's certificate
- qui reaching Authentik through this VM's firewall exception
- hardlink cross-seeding
- its automations and backups against real torrents.

### 46. Lidarr's and Sonarr's runtimes are behind

Lidarr 3.1.6's bundled ASP.NET Core runtime carries CVE-2026-70188 and
CVE-2026-88092 (docs/records.md). Sonarr 4.0.20 runs on .NET 6.0.13, out of
support. Each moves with its next release, behind `chain-admin` and its own
Forms sign-in until then.

### 48. The stack has not run whole, on Podman or on the VM

On 2026-12-25 the gateway's `make setup` took the install on the VM as far
as its stack step. The `vpn` step passed against Mullvad's own API, the
`storage` step on the library HDD and the `gpu` step on the card. All but
three of the stack's 24 units then came up healthy, gluetun and the services
in its namespace among them. Jellystat, its database and Ollama did not,
which has been mended since and not yet seen there.

Each piece the move to Podman rests on ran in a Debian 13 test host, and
five of the stack's services ran there with the stack's own capability flags
(docs/records.md). On 2026-12-14 the whole install ran in a sandbox box,
every unit outside gluetun's namespace healthy. Not run:

- the steps after `stack`, on the VM
- heal's repair of a member stranded otherwise
- the GPU's part (item 5).

`make setup` then `make smoke` on the VM is the proof of each.

Under Podman's AppArmor profile alone, as the host step now leaves them, ten
of the services have run, in a guest with Debian's kernel and two of them on
their units (docs/records.md, AppArmor under Debian's kernel). The same two
commands are the proof of the rest.

### 49. The download side has not run on this VM

Its converge ran on the pinned images in one network namespace standing for
gluetun's, with the internet through a test host's proxy rather than the
tunnel (docs/records.md). Not run:

- a private tracker
- an indexer through FlareSolverr, whose browser had no way out
- the indexers through Mullvad's addresses, which a site may treat otherwise
  than the test host's
- an album searched through the estate's definition, or a book through
  Bookshelf's own search
- a download completing, being imported and reaching Jellyfin
- Decluttarr acting on a download
- a torrent whose excluded file qBittorrent skipped
- a subtitle Bazarr fetched
- Profilarr's daily sync firing on its own.

`make setup`, then `make smoke`, on the VM is the proof of each.

### 50. Soulseek has not been reached

slskd ran on its pin and rendered file, and soularr against Lidarr, but the
test environment's network refused the connection to Soulseek's server
(docs/records.md). slskd's sign-in, a search and a download have not run,
nor has soularr's whole path from a wanted album to Lidarr's import.
`make setup`, an artist in Lidarr, then `make smoke` on the VM is the proof.

### 51. SABnzbd has met a stand-in provider and indexer alone

Both spoke the protocols, and a grab reached SABnzbd, but no article was
downloaded, unpacked or imported by an \*arr (docs/records.md). Homarr's
SABnzbd integration has not run.

### 52. slskd takes no incoming connection from a peer

The tunnel forwards it no port, and gluetun's one forwarded port, where a
provider gives one, is qBittorrent's. slskd reaches peers that accept
connections, and through Soulseek's server those that ask. A peer behind a
firewall of its own is out of reach both ways.

### 55. Bookshelf's and Janitorr's images are behind

Bookshelf softcover-v0.4.21.182 runs on Alpine 3.21, which Trivy reports out
of support, with curl, libxml2, libxslt and ImageSharp behind. Janitorr
v1.8.0's Tomcat 10.1.44 and Spring 6.2.10 carry flaws of authentication
bypass and code execution, read by Trivy 0.76.2 on 2026-12-06 (the gateway's
docs/records.md, the estate audited). Each is the newest release of its app.
Bookshelf sits behind `chain-admin`. Janitorr publishes no port and has no
route, so only the containers on its networks reach it. Each closes with a
release on current packages, which Renovate moves in.

### 56. Aurral has met no real download

Aurral ran on its pin against each client on its pin, and each test passed
through Aurral (docs/records.md). Its sign-in through Authentik's client
`aurral` ran on the test host. No album has reached its library through a
client, and no Soulseek login has been made (item 50). Its discovery has
not read the internet's music data. Each is first seen on the VM, where
`make smoke` runs Aurral's tests daily.

### 59. Ollama answers on Vulkan, not CUDA

Ollama sets aside CUDA on the 1070 Ti below driver 570, and Debian carries
550 (docs/decisions.md, Ollama on the card through Vulkan). Vulkan's speed
on Pascal against CUDA's has not been measured here, and its answers on the
card not seen (item 5). It closes when trixie or its backports carry driver
570 or newer and Ollama's CUDA runner keeps the card: `nvidia-smi` then
names 570 or newer, and Ollama's log names CUDA.

### 61. Audiobookshelf has met no Authentik

Audiobookshelf ran on its pin with its account, library and settings as
`make audiobooks` gives them, and its Authentik button led to Authentik's
authorize address with its client's return (docs/records.md). No sign-in
has completed through Authentik, in the browser or the phone apps, and no
book Bookshelf filed has reached it. Each is first seen on the VM, where
`make smoke` runs its checks daily.
