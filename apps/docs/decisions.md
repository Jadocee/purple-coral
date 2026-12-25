# 5. Decisions already made: do not silently revert

Each section is a decision in force on the apps VM: what it is, why it
stands and what a naive change would break. The estate's own decisions are
in [../../docs/decisions.md](../../docs/decisions.md), the gateway's in [its
docs/decisions.md](../../gateway/docs/decisions.md), and the media VM's,
which several here follow, in [its
docs/decisions.md](../../media/docs/decisions.md).

A change to behaviour a section describes updates that section in the same
commit. A decision that is reversed is replaced, with the reason, so the
page holds only what is in force. Section numbers are AGENTS.md's: section 5
is this page, section 7 docs/gaps.md and section 8 docs/records.md.

## The VM

### A VM, not an LXC container or the Proxmox host (2026-10-09)

**Why.** The VM's kernel owns its nftables tables and its containers, so
neither can touch the hypervisor or another guest, and "an ordinary LAN host
that answers the Pi" is literally true. The media VM stands on the same
reasoning.

**What a naive change would break.** Containers in an LXC share the host's
kernel and nftables. On the host itself, a firewall mistake reaches every
guest.

### Proxmox's firewall around the VM (2026-10-09)

`make proxmox-firewall` prints the VM's Proxmox firewall from `.env`, and
the operator writes it to `/etc/pve/firewall/<vmid>.fw` by hand. In, it
admits SSH and ping from the Pi and `ADMIN_SUBNET`. Out, it admits the Pi's
443 and 3128, `DNS_SERVERS`' 53 and the public IPv4 internet as listed
ranges. It allows no IPv6, no DHCP and no address or MAC but the VM's own.
Both policies drop, and each direction ends in a drop of its own.

**Why.** Root on the VM can rewrite table inet apps and the account's
namespace. Proxmox enforces this firewall at the VM's network device, out of
the VM's reach. The file and its renderer are the media VM's, with the same
grants for every VM, so the gateway's view of each is one:
`proxmox_firewall` here prints media's output but for one comment. Nothing
here signs in to Authentik, so the Pi's 443 stays as the control `smoke.sh`
opens beside its canary on the Pi's 80. 3128 is the Squid the VM may fetch
packages through.

The media VM's docs/decisions.md records why the internet is listed rather
than granted as "everything but home", and why each direction closes with a
drop. `validate.sh` walks the printed file over about 2,000 flows. No
Proxmox code has run on it here (section 7, item 17).

**What a naive change would break.** A drop of the private ranges ahead of
an accept-all hands the LAN back the moment Proxmox skips the drop.
`policy_out: ACCEPT` passes IPv6 link-local to every device in the house.
Another grant to the Pi opens that service to a root VM. A value typed on
the host rather than printed from `.env` drifts unseen.

### The VM's network device carries VLAN tag 1 (2026-10-09)

**Why.** On the gateway's VLAN-aware `vmbr0`, a device with no tag is a
trunk for VLANs 2 to 4094 as well, so root on the VM could open a
sub-interface on the DMZ's VLAN, past both Proxmox's firewall and the Pi.
The media VM's and the gateway's docs/decisions.md have the derivation.

**What a naive change would break.** Clearing the tag hands a compromised VM
the DMZ's VLAN, and nothing on the VM sees it.

### 2 GiB of memory ballooning to 1 GiB, or 3 GiB to 2 GiB with `convert`, and 2 GiB more of each with `omada` (2026-12-09)

The sizes fit the host as it is: a desktop with a Ryzen 5 2600 and 16 GB of
memory, holding every guest and Proxmox itself.

**Why.** The three LAN VMs ask for 14 GiB, 15 with `convert`, and Proxmox
wants about 2 GiB more, with the DMZ's VMs still to come: more than 16 GB
holds. The media VM's 6 GiB is pinned by its card, so the guests that can
give memory back do. This VM idles in about 225 MiB, so a 1 GiB floor costs
it nothing. With `convert` the floor rises to 2 GiB, because ConvertX's 512
MiB `/tmp` is a tmpfs and a running LibreOffice is memory the balloon cannot
take back. The Omada controller's Java and MongoDB idle at about 1.5 GiB
on their own (docs/records.md), and MongoDB's cache grows with its
database, so `omada` adds 2 GiB to both the size and the floor. The
gateway's docs/08-proxmox.md, section 10, has the whole budget.

**What a naive change would break.** A 1 GiB floor with `convert` on lets
the balloon squeeze a conversion into the OOM killer when the host is
busiest. No balloon at all leaves the host short as soon as the DMZ's VMs
run.

## Access and the firewall

### Every route on the gateway's `chain-household`, each with a forward-auth application of its own (2026-10-09)

No application is bound to a group. The Omada controller's route is the
exception, on `chain-admin` (below).

**Why.** The utilities are the whole household's, and most have no sign-in
of their own, so forward authentication is the lock between them and every
appliance on the LAN. `chain-internal` has none and `chain-admin` refuses
the household outside `ADMIN_SUBNET`. `chain-authenticated`'s rate limit
answers part of a single-page app's first load with 429 (the gateway's
docs/decisions.md). `forward_single` is per host, so each route has a
provider of its own, whose slug is its host's first label.

**What a naive change would break.** Binding them to a group leaves out
every member `make invite` adds. On `chain-internal`, a television reaches a
search engine and a paste service that ask nobody.

### The Pi alone reaches the published ports (2026-11-27)

The input chain admits `PI_LAN_IP` to `VM_APPS_HOST` on the ports the stacks
publish, and nothing else reaches them. The ports are `APPS_PORTS`, which
`lib.sh`'s `published_ports` reads from the stack model, so a port published
later is admitted at the next `make reload` and refused until then. The Pi
also stands for every WireGuard peer, which wg-easy masquerades to
`PI_LAN_IP`. The Omada controller's ports are the one exception: its
devices, `OMADA_DEVICES`, reach them as well (below).

**Why.** Rootless, each published port is the account's own listener on
`VM_APPS_HOST`, which relays it into the container, so the VM's input chain
is where the source is checked. Admitting the Pi alone is what makes the
gateway's forward authentication a gate rather than a detour. It matters
more here than on the media VM, since most of these apps have no sign-in of
their own. Reading the ports from the stack leaves no list to keep in step
by hand (section 3, items 2 and 6).

**What a naive change would break.** Admitting the LAN to a port opens that
app around Authentik. A port list typed into the template drifts from the
stacks, and the drift is either a port refused or one left open after its
service has gone.

### Two networks, two egress classes, no internal network (2026-10-09)

**Why.** Each container gets the least that works. SearXNG and
changedetection.io fetch from the web, and the Omada controller its
devices' firmware. Nothing else here starts a connection: the static tools
run in the browser, and PrivateBin and ConvertX are handed what they work
on. No service calls another, so no network gives one a name to call.
`validate.sh` keeps `apps_direct` to its three (`EGRESS`), the controller a
decision of its own (below), and a fourth would be another.

**What a naive change would break.** One network gives every container the
egress of the most demanding. An internal network hands every service a
neighbour to reach by name.

### No fixed addresses, and the lower half of each subnet kept from Podman's own (2026-10-09)

**Why.** Nothing here signs in to Authentik or has another exception keyed
on its address. Each network's dynamic range keeps Podman's assignments in
the upper half all the same, so an exception added later, keyed on a fixed
address, can never fall to a container Podman addressed itself.
`validate.sh` ties any fixed address to the firewall both ways, as media's
does.

### No container reaches another (2026-11-27)

Four drops in the forward chain of table inet apps_netns, inside the
account's namespace and ahead of netavark's, stop traffic within
`apps-direct`, within `apps-ingress` and each way between them. No published
port answers a container either.

**Why.** A compromised SearXNG has no business with changedetection.io's
port, nor BentoPDF with PrivateBin's. Podman has no option against it on one
network, and netavark drops nothing between networks (the estate's
docs/podman.md), so the drops are the lock. Every unit with a network
applies them as its container starts, since the namespace and its rules go
with the last container. A container asking for `VM_APPS_HOST:8084` meets
the namespace's own copy of that address, which pasta gives it, where
nothing listens, and the VM's output chain refuses the account every private
address besides.

In a scratch namespace with the rendered table, removing the four lines made
exactly the four matching probes fail.

**What a naive change would break.** Removing the drops "because the
networks are separate" opens every container to every other. An accept above
the drops leaves them nothing to see, which `validate.sh` fails.

### `br_netfilter` loaded and `net.bridge.bridge-nf-call-iptables` at 1 (2026-10-09)

`host-prep.sh` loads the module at every boot
(`/etc/modules-load.d/apps.conf`) and sets the sysctl
(`/etc/sysctl.d/90-apps.conf`).

**Why.** A packet between two containers on one bridge is switched, not
routed, and meets the forward hook, and the namespace's drops with it, only
through `br_netfilter` with that sysctl at 1 in the account's namespace,
where `smoke.sh` reads it. `systemd-sysctl` runs after
`systemd-modules-load`, so a boot has the module before the setting.

**What a naive change would break.** At 0, the drops within a bridge see
nothing, and every check above still reads the configuration as right.
`smoke.sh` fails it.

### Egress is the web alone (2026-10-09)

The account the stack runs as reaches TCP 80 and 443 and UDP 443 at
addresses outside the private set, and DNS at `DNS_SERVERS` alone. This is
narrower than the media VM's "anything public".

**Why.** SearXNG's image proxy fetches whatever image URL a result names,
following redirects, with no check of a private address (`webapp.py`), and
it fetched from its own loopback when tried. changedetection.io fetches
whatever a member asks it to watch. It refuses a private or reserved address
before it connects, at the address the watch names and at each redirect
(`is_fetch_url_allowed` in `validate_url.py`), unless
`ALLOW_IANA_RESTRICTED_ADDRESSES` is true. From 0.71.2 it also refuses one
in the answer of the lookup each connection makes, for a watch and for every
notification (`restricted_address_guard.py`). Until then it looked the name
up again to connect, and of its notifications it checked only those through
its own `get://`, `post://` and like handlers: apprise's own services,
`json://` among them, were delivered to the container's loopback.

So the firewall's private set is what holds after SearXNG's redirects and,
for changedetection.io, against a parser difference or a release that
checks less.
Nothing here speaks anything but HTTP, HTTPS and HTTP/3, so a compromised
container cannot send mail, open SSH or tunnel out on another port.
SearXNG's engines that use HTTP/3 fall back to TCP.

**What a naive change would break.** Widening it to every port lets a
compromised container out on anything. Dropping the private set turns the
image proxy into a way to the router, the NAS and Proxmox. A watch on
another port, or on an address at home, fails: by design, as
docs/03-services.md says.

### The router's WAN address is not resolved into the firewall (2026-11-30)

**Why.** It changes, and a rule on it would sit on a stale address between a
change and the next render. What refuses the VM at the router is the
router's own admin interface answering `ADMIN_SUBNET` alone (the gateway's
docs/05-router.md, section 11), whatever address it is asked at.

**What a naive change would break.** A rule on a resolved address stops
protecting the router once the address moves, and refuses whoever holds the
old one.

### Bridges accepted by name, and the account's own sockets held to the web (2026-11-27)

The namespace's table accepts the declared networks' bridges by name and
drops any other bridge both ways, Podman's own `podman0` among them. What
the account starts outside the declared networks, an ad hoc `podman run` or
a build's steps, leaves through pasta as the account's own sockets, which
the VM's output chain holds to DNS at `DNS_SERVERS` and the web: never an
address at home, and no container.

**Why.** The networks are declared, with their bridge names pinned, so a
default network or a hand-made one sends and receives nothing. A
troubleshooting container is run by hand, and a build step runs whatever a
package's install script says. Neither has business with the router, the
NAS, Proxmox or a published port here past the gateway's sign-in. Rootless,
both are the account's sockets, so the output chain's hold on the account by
its UID covers them. Root's Podman runs nothing here, and the forward chain
routes nothing, so its `podman0` has no way out. `validate.sh` walks both
(section 3, item 5).

**What a naive change would break.** A `br-*` wildcard trusts whatever the
engine creates next. Exempting the account's own sockets from the output
chain hands any ad hoc container or build step the house and every published
port here, around forward authentication. A build that fetches from a port
other than the web's fails, by design.

### The kernel keeps IPv6, and the three nginx images keep their own `listen [::]:8080` (2026-10-09)

**Why.** BentoPDF's, IT-Tools' and PrivateBin's nginx stop at start when a
listen cannot open, and their switches for dropping that line rewrite files
at start, which a read-only root refuses. A copy of upstream's nginx
configuration in git would drift at every image move. So the kernel keeps
IPv6 and `host-prep.sh` refuses one without it. Proxmox's firewall accepts
no IPv6 either way. SearXNG and changedetection.io bind `0.0.0.0`
(`GRANIAN_HOST`, `LISTEN_HOST`), since granian's default `::` stops at start
without IPv6.

**What a naive change would break.** Booting with `ipv6.disable=1` stops
three of the seven at start. A copied nginx configuration falls behind its
image.

### The input chain accepts ICMPv6 echo replies on `LAN_IF` ahead of `ct state invalid drop` (2026-10-09)

**Why.** `smoke.sh` proves that Proxmox passes no IPv6 by pinging `ff02::1`.
Each host answers from its own address, which matches no connection
conntrack keeps for a ping sent to a group, and conntrack starts none for an
echo reply (`nf_conntrack_proto_icmpv6.c`), so every answer reads as
invalid. Dropped there, before any accept, the check could never fail. The
kernel discards an echo reply no ping asked for, so the line opens nothing.
Its IPv4 analogue, run in a scratch namespace, showed the same: before the
invalid drop, broadcast echo replies reached the socket, and after it none
did. The media VM's input chain has the same line.

**What a naive change would break.** Folding it into the chain's ICMPv6 set,
which comes after the invalid drop, or deleting it as an unsolicited accept,
leaves the IPv6 check passing whatever Proxmox does.

### `validate.sh` walks both tables as the kernel evaluates them (2026-10-09)

It walks table inet apps and table inet apps_netns over tens of thousands of
flows with the test `.env`, and holds each flow to the model section 3
records. A rule it cannot read fails.

**Why.** An early run showed an accept of all of `LAN_IF` in the input
chain, and SSH accepted from the whole LAN, each passing `make validate`.
That `nft` parses a file says nothing of what it does, `smoke.sh` cannot see
the input chain from the VM, and `firewall.sh` checks only the Pi's accept.

The walk takes the listing `nft` gives of the table loaded in a scratch
namespace. Every chain on a hook sees each new connection, and the first
verdict in each decides, else its policy. A drop in any is final, and `jump`
and `goto` are followed. The VM itself takes SSH from the Pi and
`ADMIN_SUBNET` on `LAN_IF`, and nothing else but the ICMP types the input
chain lists. From the LAN, the one way in is the Pi, to a published port on
`VM_APPS_HOST`, and nothing is routed at all. Out, the account the stack
runs as reaches `DNS_SERVERS`' 53 and the web, by its UID, while every other
account passes. In the namespace, each declared network goes where
`smoke.sh`'s `EGRESS` classes it, read from its `declare -A` line, and no
container reaches another. A stand-in undeclared bridge reaches nothing, and
nothing reaches it.

Every address and port the table names is tried at its edges and either
side, and an address inside a bridge's subnet as a container there as well,
since a service given that address is the one a rule keyed on it lets
through. A named set is read as what it holds. The flows are TCP and UDP at
those ports and every ICMP and ICMPv6 type `nft` has a name for. GRE, ESP,
AH, SCTP and any other protocol the table names are tried as well, without
ports. A `th` port, which in another protocol's header is something else, is
read only in a rule that keeps to TCP and UDP. The home ranges and the ICMP
types the input chain may take are fixed in the walk, not read from the
table, so a range taken out of `@private` fails, and so does a type added to
the table until it is added to the walk.

Each file is held to its own table: loaded in a scratch namespace beside a
stand-in for netavark's, it fails if the ruleset then holds another table,
or the stand-in is not as it was, as `flush ruleset` would leave it. A
match, statement or hook it does not model, such as a mark, a raw payload, a
verdict map or a rate-limited verdict, fails by name, as does a network with
no `EGRESS` class. Forwarded IPv6 is not walked: no network here has it, and
Proxmox drops it. Where `nft` cannot list the table, it is a note.

**What a naive change would break.** A grep for the rules expected passes a
rule added above them, or one widened beside them. A walk that passed over
what it cannot read would let a `meta mark` accept through unseen. Reading
the home ranges from `@private` passes a set with one taken out. Listing the
one table passes a second in the file, and walking TCP and UDP alone passes
an accept of ICMP or GRE.

## The containers

### Every service read-only, with no capability, as a numeric account (2026-10-09)

SearXNG runs as `977:977` and the three static tools as `101:101`.
PrivateBin, ConvertX, changedetection.io and the Omada controller run as
`PUID:PGID`.

**Why.** SearXNG's image runs as root with the engine's default
capabilities, and its entrypoint drops neither. The static tools are already
101 in their images, pinned so that a later image that starts as root does
not. Run as `PUID`, every tree in `CONFIG_ROOT` has one owner, which
`host-prep.sh` creates and `restore.sh` gives back with one `chown`. Each
service has run at its pin as the stack runs it, writing its data as
2000:2000 with `CapEff` and `CapBnd` zero and `touch /` refused. ConvertX
converts as 2000 with LibreOffice, ImageMagick, pandoc, calibre, Inkscape
and ffmpeg alike, with `PUID` unset so that its entrypoint skips `usermod`
and `gosu`.

**What a naive change would break.** Giving ConvertX `PUID` back runs its
entrypoint's `usermod` as no root, on a read-only root, and it stops
(`validate.sh` fails it, `ABSENT`). Running PrivateBin as `65534:82`, its
image's account, splits `CONFIG_ROOT` between two owners, and the restore's
`chown` locks PrivateBin out of its pastes.

### `host-prep.sh` walks `CONFIG_ROOT` by file descriptor, never through a link (2026-12-19)

Each folder `apps_dirs` names is opened beneath the one before with
`O_NOFOLLOW`, made where it is missing and given `PUID:PGID` at 750. A link
or a file in a folder's place stops the step with nothing changed through
it. `CONFIG_ROOT` itself is made by path, in a folder root owns, `/srv/apps`
as `.env.example` has it.

**Why.** The stack's account owns `CONFIG_ROOT`, so a process running as it,
a container that escaped among them, can replace any folder there with a
link. Root's `install -d` by path followed it: a link put at `privatebin` as
`PUID` handed the root-owned folder it named to `PUID` at 750 on the next
run (docs/records.md, under the trees). A link at a bind's source gives a
container nothing more, as the account's own Podman makes each mount with
the account's rights. On the media VM Podman runs as root and makes each
mount with root's rights, which is why its `CONFIG_ROOT` is root's above
each app's folder (media/'s docs/decisions.md).

**What a naive change would break.** Going back to `install -d` or `chown`
by path, or guarding either with a test that a swap between the test and the
change outruns, makes that account the owner of any directory on the VM at
the next `make reload`.

### Root reads and writes in an app's folder by file descriptor, never through a link (2026-12-19)

Where a script running as root reads a file in an app's folder or makes one
there, it opens `CONFIG_ROOT` and then each folder beneath the one before
with `O_NOFOLLOW`, and the file with `O_NOFOLLOW` too. The env step reads
changedetection.io's datastore this way, and only if it is then a regular
file of no more than 64 MiB: anything else there reads as no password set in
its Settings, and one is generated. `restore.sh` puts each snapshot back
this way, under a name that must not exist, with `O_EXCL`, and makes any
folder `config.tar` lacks as `cp` made it. A link, a file in a folder's
place or a file already where a snapshot goes stops the restore, naming the
path, with nothing put back through it.

The read goes through `../tools/nofollow.py`, which the gateway's scripts
share (the estate's docs/decisions.md, Root opens a container's files
without following a link).

**Why.** The stack's account owns `CONFIG_ROOT` and all in it, so a process
running as it, a container that escaped among them, can put a link or a FIFO
where root reads or writes, and root, by path, follows it. The env step read
whatever file a link at the datastore named, and a FIFO there held it, and
`make reload` with it, until it was killed (docs/records.md, under root's
reads and writes in the apps' folders). `cp -a` refuses to copy a folder
over a link but writes through one at a file's name, so the restore was safe
only while an archive held nothing where a snapshot goes, as `backup.sh`
ensures. Placing each by descriptor does not rest on that. media/'s
docs/decisions.md has the whole case, with the keys its env step adopts and
Dispatcharr's secret.

**What a naive change would break.** Reading the datastore by path again, or
guarding the path with a test first, lets that account have root copy a host
file's hash into `.env` or hold `make reload` on a FIFO. Placing a snapshot
by path, as `cp` does, or without `O_EXCL`, writes it through a link put at
its name into the host file the link names.

### A PID limit of 2048 for every service (2026-11-16)

The limit counts processes and threads together, from each stack file's
`x-hardening`, and `validate.sh` fails a service without a limit from 1 to
2048.

**Why.** Podman's own 2048 is a setting a host may change (`pids_limit`,
containers.conf(5)), so without the stacks' own a fork bomb or a thread leak
in one container could take every process the VM can start. ConvertX is
where one is likeliest: it hands each upload to the converter its type
names, so a hostile file meets LibreOffice, ImageMagick or FFmpeg. ConvertX
and SearXNG each ran 8 tasks at rest, and the most seen anywhere in the
estate was FlareSolverr's 128 while it loaded a page. `apps-health.timer`
names any container past `HEALTH_PIDS_PCT`, 75 per cent, of its limit.
Memory limits stay unset: no service's peak is measured on the VM, and a
conversion is where a limit under it would kill one.

**What a naive change would break.** Removing a limit hands one container
the VM's whole process table. Lowering one under a service's peak fails its
forks and threads, a conversion's first. Raise one only with its peak
measured on the VM, recorded here.

### `PUID` 2000, a service account, by default (2026-10-09)

**Why.** As on the media VM, 1000 is usually the admin's own login.
`host-prep.sh` creates `apps` with no login and no home.

**What a naive change would break.** Using the admin's ID makes a container
compromise write as the admin.

### Images from Docker Hub where the publisher pushes the same digests there, GHCR where it publishes nowhere else (2026-10-09)

**Why.** SearXNG, BentoPDF, IT-Tools, PrivateBin and ConvertX publish
identical digests on both, and Docker Hub's was the copy the test
environment could pull and run, so the image pinned is the image tested. The
cost is media's reason for the other choice: Docker Hub limits anonymous
pulls per address, and every VM in the house shares one, so an update that
meets the limit fails its pull until it lifts. With the same digest, moving
a pin to its GHCR name changes which registry must be up and nothing else.
`make check-tags` reads either.

**What a naive change would break.** Moving to a third party's copy, or to a
tag whose digest differs between the two, is a different image from the one
run here.

### The account's Podman settings are the estate's own file (2026-11-27)

`host-prep.sh` writes `containers.conf` in the account's home whole, and
only when it differs.

**Why.** The account is the estate's, made for the stack, so its settings
hold nothing of the operator's to keep: the resolvers, `ping_group_range`
and the unprivileged port floor in each container, with the journal for logs,
no event in it for each health check run (the estate's docs/decisions.md)
and netavark's nftables driver. A registry mirror, which an operator keeps
under Docker Hub's per-address limit, sits in `registries.conf.d`, which
nothing here writes. Written only when it differs, the file restarts nothing
on a run that changes nothing.

**What a naive change would break.** Writing the estate's keys into a file
the operator edits loses one side's settings at the next run. Rewriting the
file on every run restarts every unit at every `up`.

### No `config-render` service (2026-10-09)

`render.sh` runs on the host only, and requires `RENDER_SRC` and
`RENDER_OUT`.

**Why.** Nothing here mounts a rendered file into a container. The templates
are the firewall's, rendered by `firewall.sh` and `validate.sh` through
`render_trees`.

## The choice of services

### IT-Tools, CyberChef, PrivateBin, ConvertX and changedetection.io beside SearXNG and BentoPDF (2026-10-10)

Each does a job none of the others does.

**Why.** **IT-Tools** holds the everyday converters, generators and
formatters in one static site, run in the browser, holding nothing and
reaching nothing. **CyberChef** is GCHQ's workbench for encodings, hashes
and data formats, static as well and from its publisher's own image: nothing
leaves the browser but an operation the member runs, such as HTTP request.
**PrivateBin** shares text between members without a third party, encrypted
in the browser, so the VM holds only ciphertext and losing it loses only
pastes.

**ConvertX** does what BentoPDF cannot, converting audio, video, ebooks and
other formats on the server, at a 5.59 GB image and the VM's third GiB of
memory, so it is optional. **changedetection.io** watches a page for
changes, the one job here besides search that needs the web, so it is
optional too. It is the second of `EGRESS`'s two.

**What a naive change would break.** A service added for a job one of these
already does doubles the surface and the pins to follow. One that fetches
from the web is a third member of `apps_direct`, a decision of its own (the
networks section above).

### Sixteen candidates considered and left out (2026-10-10)

**Stirling-PDF** runs BentoPDF's tools again on the server instead of in the
browser, with Java, LibreOffice and OCR in a 1.1 GB compressed image that
starts as root. **Omni-Tools** overlaps IT-Tools, and only its `latest`
moves, so there is nothing current to pin. **VERT** has no version tags at
all, and by default sends video conversions to vert.sh's server
(`PUB_VERTD_URL`), where ConvertX does that work in the house.

**LibreTranslate** downloads its models at first start and wants gigabytes
of memory for them. **Excalidraw** publishes only `latest` and runs as root
on an old nginx. It shares and collaborates through excalidraw.com's
servers. **draw.io** is a 1.35 GB Tomcat image whose README says a read-only
root is not supported, with a release almost daily. **Mazanoke** compresses
images, which IT-Tools and BentoPDF partly cover, and its image runs as root
and edits its configuration at start.

**ntfy** is not needed: alerts go to an ntfy outside the house (`ALERT_URL`)
so that they arrive when the house is down, and one on this VM would reach a
phone only over WireGuard. **Karakeep** overlaps linkding on personal/, and
needs Chromium and Meilisearch beside it, crawling the web. **Glance** is a
third dashboard beside the gateway's Homepage and the media VM's Homarr.

**PairDrop**'s transfers go device to device over WebRTC, and a WireGuard
peer reaches nothing at home directly (the gateway's docs/decisions.md), so
from away its transfers would need a relay, or its fallback through its own
server. **FreshRSS** and **Miniflux**, and **Wallabag** and **Readeck**,
would each be a third service fetching from the web, and their phone apps
and extensions call an API that forward authentication answers with
Authentik's sign-in, while linkding on personal/ already keeps the couple's
bookmarks. **Open WebUI with Ollama** would need a GPU this VM does not
have, the host's card being the media VM's, and a model of any use on the
CPU wants more memory than this VM's 2 or 3 GiB.

**What a naive change would break.** Adding one without a decision of its
own brings a second tool for a job already done, work moved from the browser
to the server, a third service with the web's reach, or a client that cannot
pass forward authentication.

### Browsers fetch from third parties for the features that need them (2026-11-30)

**Why.** The member's browser, never the VM, fetches what IT-Tools needs for
its address lookups, models and currency rates when the feature is used, as
it does SearXNG's maps, players and Commons audio. The files a member works
on never leave the browser. Serving each from here would mean mirroring
large models, a tile server and a rate feed. AdGuard can block any of the
hosts, at the cost of its feature.

**What a naive change would break.** Blocking the hosts by default breaks
features without a word in the page.

## SearXNG

### SearXNG from Docker Hub, at a dated build moved often (2026-10-09)

The image is `docker.io/searxng/searxng`, rebuilt here (the next section).

**Why.** SearXNG has no stable branch: every merge is a tag,
`YYYY.M.D-<commit>`, and engines break as search sites change their markup,
so the pin goes stale faster than the others. `check-tags.sh` orders such a
tag by its date (below). A move reads each commit since the pin, and checks
that every key `settings.yml` sets keeps its name and its default.

The container runs granian, not uWSGI. Its caches are SQLite files in
`/tmp`, OpenStreetMap's labels among them at about 8 MB of the 64 MB `/tmp`
the stack gives it, and every preference is in the browser's cookie, so it
keeps no state. The image proxy answers at `/image` and its fetch carries
`outgoing.request_timeout`. The setting and its lock keep the name
`image_proxy`, and nothing here or in the gateway names the path.

Its CA bundle, the image's `SSL_CERT_FILE`, holds only the roots trusted for
TLS. A site whose chain ends at a root Mozilla trusts for e-mail alone fails
in SearXNG as it does in Firefox, the engine reported with "SSL error:
certificate validation has failed".

**What a naive change would break.** Pinning `latest`. Moving the pin
unread, when a merge can change defaults or paths: one turned several image
engines off, one turned the DOI rewrite on and one moved the image proxy.

### SearXNG rebuilt here without jsDelivr (2026-11-03)

`images/searxng` builds `apps-searxng` over upstream's image, its tracker
remover's rules asked of GitHub, where ClearURLs publishes them, then of
ClearURLs' own two hosts.

**Why.** The tracker remover loads ClearURLs' rules from the first of three
addresses that answers, jsDelivr's copy first (`CLEAR_LIST_URL` in
`searx/data/tracker_patterns.py`), so every start of SearXNG asked jsDelivr.
The image is upstream's with that address made GitHub's for the same file,
`ClearURLs/Rules` on its `gh-pages` branch, so three sources remain. The
module's compiled copy is made again: upstream compiles it as an unchecked
hash, which Python runs whatever the source says, so the old list would have
stayed. No step fetches anything. The build fails if the list no longer
names jsDelivr once, or if any file but the three icon engines', which
`settings.yml` removes, still names it.

**What a naive change would break.** Pulling upstream's image again has
SearXNG ask jsDelivr at each start. Editing the source without its compiled
copy changes nothing. `validate.sh` holds the tag to the Dockerfile's and
`pull_policy` to never.

### SearXNG's limiter off with no Valkey, and `public_instance` false (2026-10-09)

**Why.** The limiter keeps bots from getting a public instance's address
CAPTCHA'd. Only household members holding an Authentik session reach this
one, and the gateway publishes nothing to the internet. On, it needs a
Valkey of its own and answers anything but a browser with 429, the gateway's
health checks on `/` and scripts included. With no trusted proxy configured,
it also counts the whole household as one client, the Pi (`limiter.py` and
`botdetection/`, seen with Valkey: plain `curl` got 429, and so did the
sixteenth search in 20 seconds from one client). `/healthz` is exempt, which
is why every health check asks it. `validate.sh` fails `limiter` or
`public_instance` not `false`, and `smoke.sh` fails the limiter on.

**What a naive change would break.** Turning it on "for safety" breaks every
client but a browser and makes the household one bucket. Leaving it on
without Valkey logs that it requires one and limits nothing.

### SearXNG searches by GET, with the image proxy on, both locked in `preferences.lock` (2026-10-09)

**Why.** A forward-auth session that has lapsed sends the browser through
Authentik and back to the URL it asked for. With GET the query is in that
URL and survives, and with POST the body is lost and the first search after
every lapse lands on the front page (reasoned from the forward-auth design,
not run end to end). The image proxy fetches thumbnails as SearXNG, signed
with the secret, so no member's browser shows an image host its address or
takes its cookies. Locked, no browser's Preferences may change either. The
cost of GET is that the query is in the URL, which the gateway's `searxng`
router therefore keeps out of its access log.

**What a naive change would break.** POST loses searches behind forward
authentication. With the proxy off, every browser fetches every thumbnail
from the image hosts. Unlocked, one browser's choice undoes either for
itself.

### SearXNG's settings merged over upstream's (2026-10-09)

`use_default_settings` is on, with the onion engines `ahmia` and `torch` and
the icon engines `devicons`, `lucide` and `selfhst icons` removed.
Autocomplete and the favicon resolver are off, and results are HTML only.
The page title holds no query, and safe search is 0 with no DOI resolver by
default.

**Why.** Merged, the file holds only what differs, so an upstream default
changes with the pin unless this file spells it out, which it does for
everything the rest of the repository relies on. The onion engines answer
only through Tor and failed to load at every start. The three icon engines
take their data from jsDelivr, which nothing here reaches, and removed, no
browser can turn them on in Preferences, which `validate.sh` holds.
Autocomplete would send each query as it is typed to a third party, and a
browser's own address-bar suggestions fail behind forward authentication
anyway (Firefox fetches them without cookies). The favicon resolver would
learn every result's domain. Safe search is each browser's to change in
Preferences unless added to the lock.

A resolver chosen in `default_doi_resolver`, or in a browser's Preferences,
turns the Open Access DOI rewrite on, and upstream's default is oadoi.org,
so every paper among the results would link through oadoi.org, which would
learn each one a member opens. With `""` a paper links to its own site, and
a member may choose a resolver for their own browser.

**What a naive change would break.** Removing `use_default_settings` makes
this file the whole configuration, with no engine in it, which `validate.sh`
fails. Autocomplete on sends partial queries out. Removing
`default_doi_resolver` sends every click on a paper through oadoi.org.

### SearXNG's contact for Wikimedia, and for Wikimedia alone (2026-11-13)

`SEARXNG_CONTACT_URL` in `.env` is required, as a `mailto:` or `https://`
address. `outgoing.useragent_suffix` is a single space.

**Why.** The Wikipedia, Wikidata and OpenStreetMap engines refuse to load
without `general.contact_url`, as Wikimedia's User-Agent policy asks for a
way to reach whoever runs a client (`searx/engines/wikipedia.py`,
`wikidata.py` and `openstreetmap.py`). Left at that, SearXNG also puts the
contact in the User-Agent of every engine that names itself, Marginalia,
BASE, Unsplash and others, since `searxng_useragent` takes the suffix first
and the contact after (`searx/utils.py`). A suffix of one space, stripped,
gives those engines SearXNG's name and version alone. Wikipedia and Wikidata
pass the contact themselves, and OpenStreetMap's own requests carry the
usual browser User-Agent.

`validate.sh` fails an empty or malformed `SEARXNG_CONTACT_URL`, and any
suffix but the space. Run with a contact, every engine loaded, with
Wikipedia's and Wikidata's User-Agent naming it and the others' not. Without
one, the three engines refused to load.

**What a naive change would break.** Wikimedia, and nobody else, learns an
address of the household's. An empty value costs Wikipedia, Wikidata and
maps at the next start, which `make validate` refuses first. Another suffix
would send that text to every engine that names itself.

### SearXNG's key from `.env` alone (`SEARXNG_SECRET`), and none in `settings.yml` (2026-10-09)

**Why.** Unset, SearXNG refuses to start on upstream's published
`ultrasecretkey`, outside debug mode only (`webapp.py`). The key signs the
image proxy's links and nothing stored, so a new one breaks only the
thumbnails of a page already open. `validate.sh` fails a `secret_key`
anywhere in the file and any secret's value in git. `smoke.sh` compares the
key SearXNG signs with to `.env`'s by HMAC over a fresh nonce, never
printing either.

**What a naive change would break.** A key in git is a key in every clone. A
container not recreated since `.env` changed keeps its old key, which
`smoke.sh` names.

### No VPN for SearXNG (2026-10-09)

**Why.** The engines see the home's address, and SearXNG removes the rest:
cookies, accounts, the browser's fingerprint and every thumbnail host's
contact with a browser (a map, a video or a track a member opens loads from
its own site, as docs/03-services.md says). Three ways to hide the address
were weighed and not taken.

**gluetun** beside SearXNG, as in the media VM's namespace, would need a
second VPN key, since the media VM's gluetun is on another host, and a proxy
there would break that VM's "answers the Pi alone". VPN exit addresses are
also CAPTCHA'd and rate-limited by Google, Bing, DuckDuckGo and Brave, which
suspend an engine for an hour, seven days or fifteen
(`search.suspended_times`), degrading every result for the household.

**The Pi's Squid** has the same home address, so no privacy is gained. HTTPS
through it is CONNECT only, so nothing is cached. It loads the Pi, and its
job is a package cache with every home destination denied. An allowlist for
some eighty engines and any image host cannot be kept. **Tor**
(`using_tor_proxy`) has the worst CAPTCHA rates of the three, for the two
onion engines' sake. An optional gluetun profile remains open to an operator
who values the address over the results.

**What a naive change would break.** Routing it through a VPN without the
operator's choice trades result quality for a privacy the household did not
ask for. Routing it through Squid gains nothing and burdens the Pi.

## The other services

### BentoPDF's self-hosted build (2026-10-09)

The base image is `docker.io/bentopdfteam/bentopdf-simple`, rebuilt here
(the next section).

**Why.** The self-hosted build has every PDF tool and none of bentopdf.com's
own pages, as upstream advises. `bentopdfteam` is the Docker Hub account
upstream publishes to, and `bentopdf/bentopdf-simple` there is marked
deprecated and stopped at 1.x. Every PDF is processed in the browser, so the
VM serves files and nothing more. Its `PORT`, `DISABLE_IPV6` and
`ROBOTS_NOINDEX` rewrite files at start, which the read-only root refuses,
so each stays at its default. Its signature and timestamp tools use
upstream's CORS proxy, which serves bentopdf.com alone, so here they use
none.

**What a naive change would break.** The deprecated repository's `latest` is
a 1.x release. The full build serves bentopdf.com's marketing pages.

### BentoPDF rebuilt here without jsDelivr (2026-11-03)

`images/bentopdf` builds `apps-bentopdf` over upstream's image, and no tool
loads from jsDelivr.

**Why.** Its engines' addresses are fixed when the image is built
(`VITE_WASM_*`, `VITE_TESSERACT_*` and `VITE_EMBEDPDF_FONTS_URL` in
`src/js`), and a browser's own setting reaches only that browser. So the
build fetches npm's tarball of each package a tool loads, each checked
against a sha256 pinned in the Dockerfile. They are PyMuPDF, Ghostscript,
CoherentPDF, tesseract.js and its core, Tesseract's English data and
EmbedPDF's PDFium with its seven Noto font packs. It unpacks each at
`/npm/<package>@<version>/`, the path jsDelivr serves it at, so one rewrite
of the origin to `ORIGIN`, `https://pdf.${DOMAIN}`, moves every address: the
site's, those inside tesseract.js's worker and the service worker's. They
are absolute, since Tesseract's worker is a blob that resolves nothing
relative. PyMuPDF's Pyodide loads from its own `assets/`, so its jsDelivr
default goes unused.

Its Noto fonts, which its OCR writes a text layer in and its editors draw
text with, come from the image too: 27 files at the two commits of
googlefonts' `noto-cjk` and `noto-fonts` its font loader names on
`rawcdn.githack.com`, fetched from GitHub's raw host against a sha256 each
and served at `/gh/` on the same paths. Its PDF editor's stylesheet imports
Open Sans from Google mid-sheet, where every browser ignores an `@import`,
so the dead import goes. The tools' Content-Security-Policy then admits no
host but the site's own, the bare `https:` upstream lets images load from
gone with the rest. They ask for the cross-origin isolation LibreOffice's
Office conversions need with `Cross-Origin-Embedder-Policy: require-corp`,
which Safari honours. Upstream's `credentialless` is a value Safari ignores,
and with nothing loaded from another host the two admit the same. The
service worker's cache takes a name of its own, so a
browser that kept upstream's files under the same names drops them as the
new worker starts.

No step reaches the network, and the stack never pulls the image
(`pull_policy: never`). `setup.sh`'s stack step and `make build` build it,
in seconds when nothing changed. The build fails if any file but
documentation still names jsDelivr, if a package goes unasked for, if a font
the loader names is missing, if the service worker is not the shape the
rewrite was written for, or if the tools' policy is not `require-corp` with
images from the site alone. `validate.sh` holds the tag to the release the
Dockerfile builds from, its packages to npm's registry with a sha256 each
and `ORIGIN` to the route. OCR reads English alone, its one language served,
and another fails rather than asking elsewhere.

**What a naive change would break.** Upstream's image alone sends every
browser to jsDelivr for its engines, and a pin moved without the packages
its release names fails the build. Upstream's `credentialless` put back
leaves Safari without isolation, and its Office conversions with it.

### The maintained IT-Tools fork (2026-10-09)

The image is `docker.io/sharevb/it-tools`, rebuilt here (the next section).

**Why.** `corentinth/it-tools` last released in 2024 and runs as root on
port 80. Only its `nightly` moves. The fork merges nearly all of the
original's tools and many more, runs as 101 on 8080 and ships its Plausible
tracking off. `NGINX_ENTRYPOINT_WORKER_PROCESSES_AUTOTUNE` is emptied, as
its entrypoint would otherwise try to rewrite `nginx.conf` on a read-only
root at every start. The runtimes of its translator, background remover, OCR
and GIF-to-MP4 tools ship in the image, while their models still come from
Hugging Face. The offline mode, which would hide every tool that needs the
internet, is not set.

No tool sends a browser to jsDelivr: the fork reads `tools-settings.json`
and `tools-filter.json` at its root as each browser opens it, and the stack
mounts both from `config/static/it-tools`, read-only. The currency
converter's `url` names the same dataset's Cloudflare copy,
`https://latest.currency-api.pages.dev/`, its README's fallback. OCR's
`lang-url` names a path on this VM, where only the image's English and
Simplified Chinese are, so another language fails. Neither file is in the
service worker's cache, and `validate.sh` holds the mounts and what both
say.

**What a naive change would break.** The original runs as root on an
unmaintained nginx. Without the two files, its currency rates and OCR
languages send the browser to jsDelivr.

### IT-Tools rebuilt here without jsDelivr (2026-11-03)

`images/it-tools` builds `apps-it-tools` over upstream's image, with My IP's
country data served by IT-Tools itself.

**Why.** My IP finds a country for an address from data its `iplookup.js`
asks `cdn.jsdelivr.net` for (`TOP_URL`). The image carries that data,
`@iplookup/country-extra` (MIT, about 8 MB), from npm's registry against its
sha256, beside the page, and the module's address for it becomes one beside
itself. The service worker keeps each script it has run, by address, for 30
days (`app-chunks` in `sw.js`), so that cache takes a name of its own, or a
browser that ran My IP before would run upstream's `iplookup.js` again. The
data is a dated snapshot, and a newer one is a new tarball and sha256. The
build fails if either file is not the shape it was written for, or if any
file names jsDelivr outside the tools' descriptions, Data Faker's portrait
addresses written out as text and the defaults that the settings and the
image's own copies override.

**What a naive change would break.** Pulling upstream's image again sends
every browser that opens My IP to jsDelivr. `validate.sh` holds the tag to
the Dockerfile's, `pull_policy` to never and each `ADD` to npm's registry
with a sha256.

### IT-Tools' Short URL expander hidden (2026-11-05)

`config/static/it-tools/tools-filter.json` hides it with
`excludeToolsFilterRegex`, `^/short-urls-expander$`.

**Why.** The expander sends each URL it is given, for its headers and
redirects, through a public CORS Anywhere instance, `cors.outils-libre.org`,
a stranger's server (`defaultUrl` in its assets). No other tool's code names
a proxy. Hidden, it is gone from the list, and its address answers the
site's 404. With upstream's empty filter, its page opens with that proxy
filled in.

**What a naive change would break.** `validate.sh` fails the file unmounted,
a filter that leaves the expander shown and one that hides My IP, the
currency converter or OCR.

### CyberChef from GHCR (2026-10-09)

The image is `ghcr.io/gchq/cyberchef`.

**Why.** GCHQ publishes the image on GHCR alone, and Docker Hub carries
third parties' rebuilds. It is nginx-unprivileged's `stable-alpine` with the
site added.

**What a naive change would break.** A third party's rebuild trusts one more
publisher.

### PrivateBin's settings (2026-10-10)

PrivateBin (`paste`) reads `conf.php` from `config/static`: the limit
between pastes is kept per `X-Forwarded-For`, and identicons are off. A new
comment is refused unless its encryption seals in its document's and
parent's IDs, and pastes are files in `CONFIG_ROOT/privatebin`.

**Why.** Every request arrives from the Pi, so by the connection's address
the whole household would share one ten-second limit. Traefik on the Pi
deletes any `X-Forwarded-For` a client sends, since no entry point of the
gateway's trusts forwarded headers, and writes the address it saw. So the
header cannot be forged from a browser, and nothing but the Pi reaches this
port. Identicons are derived from that address and a salt kept in the data
directory, which every backup holds. `discussionrequireauthenticatedids`
refuses a comment sealed for another document, and every page PrivateBin
serves seals both IDs, while comments made before it was set still show.

PrivateBin passes over a configuration it cannot read without a word and
runs on its defaults (`lib/Configuration.php`), so `validate.sh` fails the
file unreadable by others and `smoke.sh` fails it unread. Pastes are
encrypted in the browser, with the key in the link's fragment, which no
browser sends.

**What a naive change would break.** Without the header, one member's paste
holds every other member off for ten seconds. With identicons, a backup and
its salt give the members' addresses back. A file mode of 0600 silently
undoes both.

### ConvertX without root, registration or overlapping LibreOffice runs (2026-10-10)

ConvertX (`convert`) runs as `PUID`, with `HOME=/tmp` and `UserInstallation`
pointing LibreOffice's profile into `/tmp`. `JWT_SECRET` comes from `.env`.
`ACCOUNT_REGISTRATION`, `UNAUTHENTICATED_USER_SHARING` and `HTTP_ALLOWED` are
false, and `ALLOW_UNAUTHENTICATED` is true (its own section, below). Uploads
and results are deleted after a day. It converts one file of a job at a time
(`MAX_CONVERT_PROCESS` 1), and every LibreOffice conversion runs through
`config/static/convertx/soffice`, one at a time.

**Why.** No account of `PUID`'s number exists in the image, and LibreOffice
exits 77, "User installation could not be completed", for an account it
cannot look up unless told where its profile goes. Unset, `JWT_SECRET` is
made anew at every start, giving every browser a new identity. ConvertX
reads each flag as false unless it is the string `true`
(`src/helpers/env.ts`). Registration is pinned off, though it stays open for
the first account whatever it says (the next section), and plain HTTP would
strip the cookie's Secure flag.

Every LibreOffice run shares the one profile `UserInstallation` names, and a
second `soffice` started while one runs exits 1 without a word, failing its
file: at `MAX_CONVERT_PROCESS` 2, six documents in one job gave three PDFs.
At 1, a job converts its files in turn, peaking at 113 MiB against 182 at 2,
where the default, 0, starts them all at once. Each job keeps its own count,
though, so two members' jobs, or one member's quick ones, still overlap. So
`config/static/convertx/soffice`, mounted read-only at
`/usr/local/bin/soffice` ahead of the image's own on its `PATH`, runs:

```sh
exec flock /tmp/libreoffice.lock timeout --kill-after=1m 15m /usr/bin/soffice "$@"
```

Each conversion then waits for the one before it, across jobs as well.
ConvertX runs `soffice` by name, from `src/converters/libreoffice.ts` alone,
and gives it no time limit, so one that never ended would hold every later
document for good. GNU timeout ends it after 15 minutes, its children with
it, and kills it a minute later if it is still running.

`validate.sh` fails the wrapper unreadable or unexecutable by other
accounts, without its lock or its time limit, or not mounted read-only at
`/usr/local/bin/soffice` (`CONFIG_FILES`). `smoke.sh` fails a container
whose `soffice` is not the wrapper, or that has no `flock` or no
`/usr/bin/soffice` for it to run.

**What a naive change would break.** Giving `PUID` back stops the entrypoint
(`ABSENT`). No `UserInstallation` stops every LibreOffice conversion.
Registration on lets anyone past the gateway's sign-in make an account. With
the wrapper unmounted, not executable or not first on `PATH`, as a pin moved
unread may leave it, documents converted together fail one of each pair, and
without its time limit one conversion that never ends holds every later one.
An image with no `/usr/bin/soffice` fails every one.

### ConvertX's account and changedetection.io's password come from `.env` (2026-12-04)

ConvertX's one account is `CONVERTX_EMAIL`'s, with `CONVERTX_PASSWORD`,
made by `scripts/convertx-account.sh` the moment ConvertX serves: `make up`,
`make update`, `make restart` and the stack step run it.
changedetection.io's password is `CHANGEDETECTION_PASSWORD`, which reaches
it only as its hash, `CHANGEDETECTION_SALTED_PASS`, in `SALTED_PASS`. The
env step sets each that is empty: `household@<DOMAIN>` and a generated
password for ConvertX, and for changedetection.io a generated password, or
the hash of one already set in its Settings, kept as it is. That hash is
read from the datastore by descriptor (the section on root's reads and
writes in an app's folder).

**Why.** Each app gave the run of it to its first visitor. ConvertX makes
its first account at `/setup` whatever `ACCOUNT_REGISTRATION` says, for
whoever opens it first, and refuses every one after (`src/pages/user.tsx`
at v0.20.0). changedetection.io asks for no password until one is set, and
until then any member the gateway lets in can change every watch and read
the notification URLs, which often carry a credential. Behind forward
authentication only the household reaches either page, but left to be set
by hand, each went to whichever member happened on it first.

ConvertX has no command that makes an account, and makes its database as
it starts, so the script asks it as a first visitor would. `/` sends an
anonymous visitor to `/setup` while ConvertX holds no account and to
`/login` once it does (`src/pages/root.tsx`), and a `POST` of the address
and password to `/register` makes the account and signs it in. The stack
waits for ConvertX's health check before the script runs, so the window
left is seconds, behind the gateway's sign-in, and a member who took it
then holds the account, which the script names. An account made before
keeps its own password: the script leaves it alone, and `smoke.sh` signs in
with `.env`'s pair and says when ConvertX refuses it. The password is only
the first, so generating one where `.env` holds none loses nothing.

`SALTED_PASS` is the form changedetection.io's Settings store: base64 of a
32-byte salt and PBKDF2-SHA256 of the password, 100,000 rounds
(`SaltyPasswordField` in `forms.py`). Its sign-in checks `SALTED_PASS`
ahead of the datastore's, and each session carries a fingerprint of the
hash it checks (`flask_app.py` at 0.71.1). So a hash made once and kept
signs nobody out at a restart, one adopted from the datastore signs nobody
out at all, and the env step makes a new salt only when the password no
longer matches. With `SALTED_PASS` set, Settings neither changes nor
removes the password, so `.env` holds the one in force.

Both requests go straight to the published port, past any proxy the
operator's environment names, as `smoke.sh`'s do: a proxy such as the Pi's
Squid set for apt would otherwise answer in the app's place.

**What a naive change would break.** Leaving ConvertX's account to a first
visit gives it to whoever opens ConvertX first. Generating the hash afresh
at each run signs everyone out of changedetection.io at every reload. A
password set in its Settings while `SALTED_PASS` is set changes nothing. A
request that honours the operator's proxy fails, or is answered by the
proxy.

### ConvertX asks no sign-in of its own (2026-12-11)

`ALLOW_UNAUTHENTICATED` is true and `UNAUTHENTICATED_USER_SHARING` false.
Each browser the gateway lets in is given an identity of its own at its
first visit: a random number from 2^24 up, in a cookie signed with
`JWT_SECRET` and kept for a day. Its jobs, uploads and results are its own.
The account `scripts/convertx-account.sh` makes stays, so that nobody takes
`/setup`, and nobody needs it. The gateway's `validate.sh` fails ConvertX's
route on any chain without forward authentication.

**Why.** Every member signed in twice, once to Authentik and once to an
account the household shared, and then saw every other member's files of
the day. ConvertX checks the signed identity on each request: a download,
results page or archive of another identity's job sends the visitor back
to its own (`src/pages/download.tsx` and `src/pages/results.tsx` at
v0.20.0), and an identity cannot be made without the key. ConvertX deletes
every file after a day, so an identity that lasts a day loses nothing. Its
port answers the Pi alone, and the Pi's route asks Authentik first, so no
account here kept anyone out whom the gateway let in.

changedetection.io keeps its password. It has one user and trusts no
header, so without it every member the gateway lets in would read each
notification URL and the credential it often carries.

**What a naive change would break.** `UNAUTHENTICATED_USER_SHARING` on
gives every browser the identity 0, and each reaches every other's files.
`ALLOW_UNAUTHENTICATED` off puts the second sign-in back. ConvertX's route
on a chain without forward authentication converts for every device on the
LAN. `smoke.sh` fails the first two, and the gateway's `validate.sh` the
third.

### changedetection.io fetches plainly, with no browser beside it (2026-10-10)

changedetection.io (`watch`) runs on `apps_direct` as `PUID`, with
`DISABLE_VERSION_CHECK`, `HIDE_REFERER`, `ALLOW_FILE_URI=false`,
`ALLOW_IANA_RESTRICTED_ADDRESSES=false`, `LOGGER_LEVEL=INFO` and
`DISABLE_MCP`.

**Why.** It fetches the pages it watches, so it needs the web. Without the
version check, it posts its version, its install's identifier and how many
pages it watches to changedetection.io once a day (`flask_app.py`).
`file://` would read the container's own files, and a watch on a private
address is refused by the app as well as the firewall. Its default log level
is DEBUG. With `DISABLE_MCP`, which `validate.sh` holds, neither its MCP
server for AI assistants at `/mcp/v1` nor that server's OAuth routes are
registered at all. A Playwright browser for JavaScript pages would be a
Chromium with the web's reach beside it, so pages are fetched plainly
instead.

A sign-in holds only while the password it was made under is set: each
session carries the password's fingerprint, so a change of password ends
every session. `KEEP_OLD_SESSIONS` is not set. Its live updates over
Socket.IO check the sign-in at each event as its pages do. Notifications
wait in a queue under `notifications/` in the datastore, each file holding
its notification whole, its URL included, which every backup therefore
holds. Its `/` redirects to `/login?redirect=/`, relative, once a password
is set, so a health check that follows it stays on the VM.

**What a naive change would break.** A browser sidecar adds Chromium on the
egress network. The version check reports the household's watch count out.

### changedetection.io rebuilt here: certificates checked, no default watches, no jsDelivr (2026-11-03)

`images/changedetection` builds `apps-changedetection` over upstream's
image, whose stop it bounds as well (the next section).

**Why.** Upstream's requests fetcher, the only one here, passes
`verify=False` on each request and each redirect it follows
(`content_fetchers/requests.py`), so whatever answered for a watched site's
name was recorded and notified as that site. The image built here checks the
certificate against the image's own CA bundle, and a page that fails says
why. A fresh datastore no longer starts watching two pages of upstream's
choosing, as `include_default_watches` now starts false. The diff page,
which can save a diff as a picture, took html2canvas and piexifjs from
jsDelivr (`blueprint/ui/templates/diff.html`). The image serves both (MIT)
from `static/js`, fetched from npm's registry against a sha256 each.
piexifjs ships no minified copy, which jsDelivr makes on request, so its
`piexif.js` is served.

**What a naive change would break.** Pulling upstream's image again records
a page from whoever answers for its name, starts upstream's two watches on a
fresh datastore and sends every browser that opens a diff to jsDelivr.
`validate.sh` holds the tag to the Dockerfile's, `pull_policy` to never and
each `ADD` to npm's registry with a sha256.

### changedetection.io ends five seconds after SIGTERM at the latest (2026-12-05)

`images/changedetection` adds a timer to the handler upstream runs on
SIGTERM.

**Why.** The handler stops the workers and calls `sys.exit()`, after which
Python waits for every thread still running. A check's fetch runs on one,
for up to 45 seconds a try with six retries (`sigshutdown_handler` in
`changedetectionio/__init__.py` and `content_fetchers/requests.py` at
0.71.1). So a stop or restart during a check waited out Podman's ten
seconds, and Podman then killed it (docs/records.md). The timer, a daemon
thread the handler starts, ends the process with status 0 five seconds after
the signal if it has not ended by then, and logs that it did. A stop with no
check running ends within about a second, as before. A check's result is
dropped either way, as the workers that would record it have stopped, and
the check runs again when next due. A change made in its pages is written as
it is made, each file replaced whole (`store/file_saving_datastore.py`), and
one made during a check was kept.

**What a naive change would break.** Pulling upstream's image again makes
every stop during a check wait for Podman's kill, exit 137. A longer
`stop_grace_period` only waits longer, as a fetch with its retries can run
for minutes. A timer of ten seconds or more is never reached before the
kill.

### The Omada controller behind a profile, for administrators alone, its devices admitted to its own ports (2026-12-09)

The Omada controller (`omada`) runs mbentley's image of TP-Link's
controller, the only maintained one, rootless (`ROOTLESS`), read-only, with
no capability and its `/tmp` mounted `noexec`. It is on `apps_direct`, for
its devices' firmware from TP-Link, and publishes 8043, 8044, 29810/udp and
29811 to 29817 at the same numbers inside and out. The input chain and
Proxmox's firewall admit `OMADA_DEVICES` to those ports alone, and the Pi to
8043. Its route is on the gateway's `chain-admin-sameorigin`, `chain-admin`
framed by its own origin for its report export (the gateway's
docs/decisions.md, The Omada controller is framed by its own origin), its
application bound to `gateway-admins`. `backup.sh` leaves its live MongoDB
out and archives the controller's own backups. While there are none it
archives the rest, then fails. Setup's first run of it passes with a note.

**Why.** The gateway decided the controller (its docs/decisions.md, An
Omada controller for the access point and the switch). This VM holds the
household's utilities, and the controller is one more, with no data of the
household's. Its devices are told the ports it listens on and dial those, so
each is published at its own number. A broadcast never reaches the
account's relay, so devices find it by address, which keeps discovery out of
the firewall. Its interface configures every SSID and VLAN in the house, so
it is the administrators' alone, like the gateway's other admin tools.
Rootless, its entrypoint execs Java as the starting account with no `gosu`
(entrypoint.sh at 6.4.0.53), so no capability is needed. Netty falls back
from its native transport on a `noexec` `/tmp`. With `SHOW_SERVER_LOGS`
false no `tail` runs beside Java to hold a stop. MongoDB closed within 10
seconds of every stop in the tests, and the controller's own scheduler then
held some until Podman killed it at the grace period, which the closed
database survived (docs/records.md). MongoDB's files are written while it
runs, and a copy taken then may not open, so the controller's own backups,
made by MongoDB itself, are what is archived. It makes none until someone has
finished its wizard and turned them on, a day after the install at best, so
that failure comes once the other apps' archive is written, and never from
the install itself.

**What a naive change would break.** `chain-household` would hand every
member the house's Wi-Fi and VLANs. A device port open to the LAN lets any
host speak TP-Link's adoption protocol to it. Host networking would put the
controller's every port, its database's included, on the LAN. Its database
in the archive gives a restore that may not open. Failing before the archive
is written leaves the pastes, the watches and ConvertX's accounts in none
until the controller has backed itself up. Without
`SHOW_SERVER_LOGS` false a `tail` holds each stop until it is killed. A
grace period of seconds could kill MongoDB before a larger database closes.

## The install and backups

### Two secrets, generated freely when empty (2026-10-09)

`SEARXNG_SECRET` and `CONVERTX_JWT_SECRET` are 64 lowercase hex characters
each.

**Why.** Neither is bound to anything stored: a new SearXNG key breaks the
thumbnails of a page already open, and a new ConvertX key gives every
browser a new identity, the day's files out of its reach. So `setup.sh`'s
`env` step generates either whenever it is empty, without the check media/
makes for a secret an app's state was created with. `validate.sh` fails
another form, and the two being equal. A secret added later that is bound to
state must stop instead, as media's `step_env` does.

**What a naive change would break.** Copying one secret into both makes a
key read out of SearXNG sign ConvertX's identities, so whoever read it could
reach any browser's files.

### `make purge` and `make reinstall`, as the gateway's (2026-12-01)

Both run `../tools/reinstall.sh`: `purge` removes what the install made, and
`reinstall` installs it again.

**Why.** Everything the install made comes back from `.env` and the
checkout: the stack's units and environment, its networks and volumes,
`CONFIG_ROOT`'s apps as on a first install and the schedule. So all of it
goes, after a backup the run drills, and only what the checkout cannot make
again, or makes again at a cost, stays: `.env`, the backups, the keys beside
the stack's environment, the packages, the service account with its images
and the firewall, which keeps SSH reachable. A run stopped part way is
recorded, and the next goes on only from the archive the first took. It has
not run on this VM's stack. The personal VM's, by the same code and rootless
as this one is, has (the personal VM's docs/records.md).

**What a naive change would break.** Removing the account, the images or the
firewall is slow, and SSH could go with the firewall. A reinstall that
backed up again after a failed one would archive what that one left.

### Backups on the VM's data disk, and an off-box copy optional (2026-11-07)

`BACKUP_DEST` sits on the data disk from the host's second HDD, or beside
`CONFIG_ROOT` on a VM made without one, and `BACKUP_AGE_RECIPIENT` and
`BACKUP_OFFBOX_REMOTE` are both optional on this VM. The host also keeps a
weekly dump of the VM's OS disk, off the SSD (the gateway's
docs/08-proxmox.md, section 12).

**Why.** On the data disk the nightly archives undo a mistake made in an app
and outlive the SSD (the estate's docs/decisions.md, The rootless VMs' bulk
on a data disk from the HDD). Only the off-box copy outlives the host. What
is at stake here is small: pastes, the list of watched pages and ConvertX's
account with a day's files. So both are the operator's to set, and an empty
remote is a note in `validate.sh` and `schedule.sh`, and in `host-prep.sh`
where the archives share `CONFIG_ROOT`'s disk, never a failure.
`backup-push.sh` refuses to send anything off the VM without a recipient, so
`validate.sh` fails a remote set without one. The dump goes to storage off
the SSD, never `local`, which is on it, and makes a lost SSD a restore rather
than a rebuild, the newest archive on the data disk then bringing back the
nights since.

**What a naive change would break.** Making either required fails installs
that chose to keep nothing off the VM. A remote without a recipient installs
no push while the operator believes there is a copy. A dump on `local` dies
with the SSD it copies.

### Each archive records what it must hold, and the drill holds it to that (2026-10-09)

An archive holds `MANIFEST`, `config.tar`, `sqlite/`, `static/`, `PROFILES`,
`OWNERS` and either `env.age` or `env.names`.

**Why.** With no optional profile on, an archive holds no database at all,
so media's rule, at least one database, would fail a whole archive. Instead
`PROFILES` records `COMPOSE_PROFILES` as it was, the drill requires every
database `APPS_DATABASES` in `scripts/lib.sh` ties to a profile recorded
there (today ConvertX's `mydb.sqlite`), and `backup.sh` fails when such a
profile is on and its database was not snapshotted. `OWNERS` records the
account and each top-level tree's owner, and the drill fails a tree some
other account owned, since the restore gives every tree to `PUID:PGID`. It
also fails any file `config.tar` records as another's, naming it, so no
owner is changed without a word. `static/` is `config/static` as it ran, an
uncommitted edit included. `MANIFEST` stays plain `sha256sum` output.

**What a naive change would break.** Media's at-least-one-database rule
fails every archive with the profiles off. Without `PROFILES`, an archive
missing ConvertX's database passes. Without `OWNERS`, a restore can lock an
app out of a tree that was never `PUID`'s.

### ConvertX's uploads and results stay on the VM's disk, outside every archive (2026-10-09)

**Why.** They are working files, the bulk of the tree, videos among them,
and ConvertX deletes each with its job after a day. Each original stays with
whoever uploaded it, and ConvertX makes both directories again as a job
needs them. A restore lists the last day's jobs with nothing left to
download. A disk of their own would be a second virtual disk for files that
live a day.

**What a naive change would break.** Archiving them copies every file
converted that day, videos included, into every nightly archive on the one
disk.

### An unfinished restore is recorded, and `backup.sh` refuses while it stands (2026-10-09)

The record is `/var/lib/selfhost-apps/restore-unfinished`, as on the gateway
and the other VMs.

**Why.** `restore.sh` writes it before it moves `CONFIG_ROOT` aside, and
removes it once the unpacked tree is whole and owned, before `host-prep.sh`
runs. A half-restored tree archived as the newest is what the drill would
pass and the off-box copy keep.

**What a naive change would break.** Without it, the night after a failed
restore archives the half-restored tree as the newest.

### A restore writes no `config/static` file over the checkout (2026-10-09)

A file that differs from the archive's is left in place, with the archive's
copy beside it as `<file>.bak`.

**Why.** The settings are git's, and the archive has what ran when it was
made. `.gitignore` already ignores `*.bak`.

**What a naive change would break.** Writing over a tracked file makes a
restore a silent edit of the repository.

### One lock for the backup, the drill and the restore (2026-10-09)

`/run/selfhost-apps/backup.lock` is held by `backup.sh`, the drill and
`restore.sh`, with the sweep of what a killed run left. A backup waits up to
an hour and a drill half an hour, while a restore refuses.

**Why.** It is media/'s, whose docs/decisions.md has the reasoning: a run
ended by SIGKILL leaves its `.staging-*`, `apps-*.tar.gz.partial` or
`.unpack-*` for good, and only a run holding the lock may remove another's.

### The backup copies plain files live (2026-10-09)

It takes tar's exit 1 as a copy, snapshots SQLite through its online backup
API and walks the tree by descriptor, as the media VM's does.

**Why.** PrivateBin writes each paste once, and changedetection.io replaces
its JSON by renaming a whole new file over it (`save_json_atomic`), so
neither is read half-written.

### The off-box copy is its own script and unit, `backup-push.sh`, ported from the gateway's (2026-10-09)

It uses a named rclone remote only, and `copyto`, never `sync`. Each archive
is age-encrypted to `BACKUP_AGE_RECIPIENT` and its size checked on the
remote, and a marker `<archive>.pushed` is written beside it. The push has
its own lock, and probes each run that the key cannot delete. It sends every
archive newer than the newest pushed, oldest first, or the newest alone when
none has been.

**Why.** A push inside `backup.sh` would make a failed upload a failed
backup, run inside its cleanup and stop the prune. `sync` makes the remote
mirror the VM, so a wrong VM deletes every copy, and since root on a
compromised VM reads the same `rclone.conf`, what keeps the copies is a key
that cannot delete. The probe asks the remote under a new name each run,
since a fixed name passed for good on a versioned stand-in. An inline
connection string would put the key in rclone's command line and the
journal.

The marker sits beside its archive, so the prune removes both. Its own lock
means a long upload never holds a backup or a drill. `After=` orders the
push behind the backup only while both are queued at once: after a night the
VM was off, each timer catches up after a random delay of its own
(`RandomizedDelaySec=` applies to a catch-up too, `systemd.timer(5)`), and
the push may run before the day's backup. A push that sent the newest alone
would then pass that archive over for good, as it would one whose upload
failed. Oldest first, an upload that fails stops the run with no marker
written, so the newest marked archive is always where the next run starts.
With none marked, the first push after the remote is set up sends one
archive, not `BACKUP_KEEP`.

**What a naive change would break.** A push with `sync`, or a key that can
delete, makes the copy as mortal as the VM. Pushing the newest alone loses a
night's archive whenever the push catches up first or fails.

### The schedule: 02:40 backup, 03:30 push, Sunday 05:10 drill, 06:00 smoke (2026-10-09)

Each timer has up to 20 minutes' delay and `Persistent=true`. The off-box
copy is read back at 10:40 on the 1st and the 15th of each month.

**Why.** The times are set apart from the media VM's 03:15, Sunday 04:40 and
05:30, as every VM's disk is on the host's one SSD. The backup and the drill
`Wants=` the account's session, `user@PUID.service`, which neither uses
here. The smoke test, which asks the account's Podman, `Requires=` it. Each
is ordered after it. The push needs the network, not the session. Each
unit's job is bounded fifteen minutes past its own timeout, as media's are.

Each time is `TZ`'s, so where `TZ` keeps daylight saving, as Sydney does,
02:40 never comes on the night the clocks go forward. The timer then runs
`backup.sh --nightly` again at 03:40, which does nothing when tonight's
archive is there and is that night's backup otherwise.

**What a naive change would break.** The media VM's sections on `Wants=` and
the job bound say why.

## Checks and alerts

### `alert.sh` holds a failed push until its second night (2026-10-09)

It is media's script, holding a failed push as the gateway's does.

**Why.** Bounded by the home's upstream, one failed night is most often a
blip, and two in a row a copy off the VM that stopped. The next night's push
sends every archive since the last pushed, so a held night loses nothing.

**What a naive change would break.** Clear the count anywhere but on the
push's success, which its `ExecStartPost=` does, and a stopped copy never
alerts.

### `check-tags.sh` orders a dated tag by its date (2026-10-09)

**Why.** SearXNG tags every merge as `2026.9.23-3cd69d30e`, and IT-Tools
releases as `2026.9.27`. Read as media's script reads any pin, SearXNG's was
wrong twice over: Docker Hub's list was filtered by the longest run of
letters in the tag, from the commit, and the commit's letters matched no
other tag, so it named an older build when a newer existed. A dated pin's
list is asked for unfiltered, and a later day's tag is newer. Another tag of
the pin's own day is not counted, and a year's turn is never marked `!`.

**What a naive change would break.** Media's shape rule reports a SearXNG
pin current for ever, or names the wrong tag.

### `check-tags.sh` takes `--json` and `--min-age DAYS`, for the admin dashboard on the Pi (2026-10-23)

**Why.** A timer on the Pi runs each repository's own script as
`check-tags.sh --json --min-age 3`, from a directory beside the gateway's,
and merges the documents to show which pins have an update at least three
days old. With no option the script prints and exits as before, and
`--min-age 0` the same.

`--min-age` counts a newer release only once it was published that many days
ago: on Docker Hub the tag's last push, `tag_last_pushed` or else
`last_updated`, from the tag list the script reads already, and on GHCR the
`org.opencontainers.image.created` annotation of the index or the image,
else the image config's `created`. The newer releases are dated newest
first, ten lookups at most for a pin, and the first old enough is the
update. A pin whose newer releases are all younger is waiting, marked `~`
and not counted, and one whose release cannot be dated is unverified, never
an update. A hold is `held` while it covers the newest release, and a
release past it is an update or waiting.

`--json` prints one document, `repo`, `checked`, `min_age_days` and a `pins`
entry for each line the text prints, in its order, each with `status`
`update`, `waiting`, `current`, `held`, `rebuilt` or `unverified`, the
release it names, that release's date and a note. It exits 0 whatever it
reports, and 2 for a usage error, like any other run. A re-pushed tag is
dated by its last push, so a release rebuilt later reads as younger than it
is.

**What a naive change would break.** Anything else on stdout with `--json`,
or exit 1 for a pin behind, breaks the Pi's merge. An undated release taken
for an old one shows an update the dashboard was asked to wait on. A change
to the text without an option changes `make check-tags`, which the operator
reads.

### `smoke.sh` reads the stack from the model `tools/quadlet.py` resolves (2026-10-09)

It holds each declared network to an egress class (`EGRESS` in `smoke.sh`,
by the network's name less `apps_`), probes with `--cap-drop ALL`, pairs
every "must not" with a control opened from the VM itself, and fails while
no backup is younger than 26 hours. `setup.sh` makes the first archive,
so the first `make smoke` after an install finds one.

**Why.** Names, ports, health paths and state mounts are what the stack
files say, as the gateway's monitors read them. `APPS_NETWORKS` keeps its
six columns, which `host-prep.sh` reads, so the class lives in `smoke.sh`,
and a declared network with none fails. A probe joins the stack's bridges,
so it holds no more than its containers.

A refusal counts only from a probe whose own `nc` was seen to connect, as
BusyBox's `nc` answers an option it does not know as it answers a refused
connection, and only once the VM itself has opened the same target: a Pi, a
resolver or 1.1.1.1's 53 that is down, or refused upstream, would otherwise
pass every canary. A backup that stopped running alerts nothing, so this is
where it shows. `validate.sh` reads `EGRESS` from its `declare -A` line,
which therefore stays one line, and walks the rendered firewall against the
same classes.

**What a naive change would break.** Probing a hard-coded list misses a
service renamed or added. A refusal without its control passes a probe that
never ran.

### Exceptions live in `validate.sh`'s tables (2026-10-09)

The tables are `EGRESS`, `CAP_ADD`, `WRITABLE`, `AS_ROOT`, `PINS`, `ABSENT`
and `CONFIG_FILES`.

**Why.** Nothing else reads them, so they sit beside the checks that hold
the stack to them. A change to one is a decision, and gets a section here.

**What a naive change would break.** An exception made by loosening a check
silently covers every service.

### `tools/quadlet.py` reads the stacks, their `include:` entries and each one's `env_file` among them (2026-11-27)

**Why.** `compose.yaml` is made of `include:` entries, each with its
`env_file`, and `tools/quadlet.py` reads them as Compose did, refusing a key
it does not render.

**What a naive change would break.** A reader that skips `include:` sees a
stack with no services, and one that passes over a key it does not know runs
a service without it.
